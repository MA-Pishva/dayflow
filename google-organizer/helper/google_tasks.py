"""Google Tasks API v1 client with tasklists CRUD, subtasks, clear completed, and safe list moves."""

import json
import ssl
from typing import Any, Callable
import urllib.error
import urllib.parse
import urllib.request

from auth import GoogleOAuthManager
from time_utils import parse_task_due_date
from validators import (
    ValidationError,
    redact_secrets,
    validate_task_id,
    validate_task_input,
    validate_tasklist_id,
    validate_tasklist_title,
)

TASKS_API_BASE = "https://tasks.googleapis.com/tasks/v1"
MAX_PAGES = 25


class TasksApiError(RuntimeError):
    """Structured error raised when a Google Tasks API v1 call fails."""

    def __init__(
        self,
        message: str,
        kind: str = "server",
        status_code: int = 0,
        retry_after: int | None = None,
    ) -> None:
        super().__init__(message)
        self.kind = kind
        self.status_code = status_code
        self.retry_after = retry_after


def _classify_http_status(status_code: int) -> str:
    if status_code == 401:
        return "auth_required"
    if status_code == 403:
        return "forbidden"
    if status_code in (404, 410):
        return "not_found"
    if status_code == 429:
        return "rate_limit"
    if status_code in (400, 422):
        return "validation"
    return "server"


def _default_http_json(
    method: str,
    url: str,
    headers: dict[str, str],
    body: dict[str, Any] | None = None,
    timeout: float = 15.0,
) -> tuple[int, dict[str, Any], dict[str, str]]:
    """Execute an HTTPS JSON request with strict TLS certificate verification."""
    encoded_body = json.dumps(body, separators=(",", ":")).encode("utf-8") if body is not None else None
    req_headers = {"Accept": "application/json", **headers}
    if encoded_body is not None:
        req_headers["Content-Type"] = "application/json; charset=utf-8"

    req = urllib.request.Request(url, data=encoded_body, headers=req_headers, method=method)
    ctx = ssl.create_default_context()
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
            parsed = json.loads(raw) if raw.strip() else {}
            return int(resp.status), parsed if isinstance(parsed, dict) else {}, resp_headers
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", errors="replace")
        resp_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
        try:
            parsed = json.loads(raw) if raw.strip() else {}
        except json.JSONDecodeError:
            parsed = {}
        return int(exc.code), parsed if isinstance(parsed, dict) else {}, resp_headers
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise TasksApiError(f"Network error contacting Google Tasks: {exc}", kind="network") from exc


class GoogleTasksClient:
    """Client for Google Tasks API v1 tasklists and tasks endpoints."""

    def __init__(
        self,
        oauth: GoogleOAuthManager,
        http_json: Callable[..., tuple[int, dict[str, Any], dict[str, str]]] = _default_http_json,
    ) -> None:
        self._oauth = oauth
        self._http = http_json

    def _request(
        self,
        method: str,
        path: str,
        query: dict[str, str] | None = None,
        body: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        url = f"{TASKS_API_BASE}{path}"
        if query:
            url = f"{url}?{urllib.parse.urlencode(query)}"

        token = self._oauth.get_valid_access_token()
        status, data, headers = self._http(method, url, {"Authorization": f"Bearer {token}"}, body, 15.0)

        if status == 401:
            token = self._oauth.get_valid_access_token(force_refresh=True)
            status, data, headers = self._http(method, url, {"Authorization": f"Bearer {token}"}, body, 15.0)

        if status in (200, 201, 204):
            return data

        err_obj = data.get("error") if isinstance(data.get("error"), dict) else {}
        api_msg = err_obj.get("message") if isinstance(err_obj.get("message"), str) else f"Google Tasks API HTTP {status}"
        safe_msg = redact_secrets(api_msg, [token])
        retry_after: int | None = None
        if "retry-after" in headers:
            try:
                retry_after = max(1, int(headers["retry-after"]))
            except ValueError:
                retry_after = None
        raise TasksApiError(
            safe_msg,
            kind=_classify_http_status(status),
            status_code=status,
            retry_after=retry_after,
        )

    def list_tasklists(self) -> list[dict[str, Any]]:
        """Retrieve all Google Tasks lists for the authenticated user."""
        tasklists: list[dict[str, Any]] = []
        page_token: str | None = None

        for _ in range(MAX_PAGES):
            query: dict[str, str] = {"maxResults": "100"}
            if page_token:
                query["pageToken"] = page_token
            data = self._request("GET", "/users/@me/lists", query=query)
            items = data.get("items")
            if isinstance(items, list):
                for item in items:
                    if not isinstance(item, dict) or not isinstance(item.get("id"), str):
                        continue
                    tasklists.append({
                        "id": item["id"],
                        "title": str(item.get("title") or "Untitled list"),
                        "updated": str(item.get("updated") or ""),
                    })
            next_token = data.get("nextPageToken")
            if isinstance(next_token, str) and next_token:
                page_token = next_token
            else:
                break
        return tasklists

    def create_tasklist(self, title: str) -> dict[str, Any]:
        """Create a new Google Tasks list."""
        cleaned = validate_tasklist_title(title)
        raw = self._request("POST", "/users/@me/lists", body={"title": cleaned})
        lid = raw.get("id")
        if not isinstance(lid, str) or not lid:
            raise TasksApiError("Google Tasks returned an invalid created list.", kind="server")
        return {
            "id": lid,
            "title": str(raw.get("title") or cleaned),
            "updated": str(raw.get("updated") or ""),
        }

    def update_tasklist(self, tasklist_id: str, title: str) -> dict[str, Any]:
        """Rename an existing Google Tasks list."""
        lid = validate_tasklist_id(tasklist_id)
        cleaned = validate_tasklist_title(title)
        encoded_lid = urllib.parse.quote(lid, safe="")
        raw = self._request("PATCH", f"/users/@me/lists/{encoded_lid}", body={"id": lid, "title": cleaned})
        return {
            "id": str(raw.get("id") or lid),
            "title": str(raw.get("title") or cleaned),
            "updated": str(raw.get("updated") or ""),
        }

    def delete_tasklist(self, tasklist_id: str) -> dict[str, Any]:
        """Delete a non-default Google Tasks list."""
        lid = validate_tasklist_id(tasklist_id)
        if lid == "@default":
            raise ValidationError("Cannot delete the primary default task list.")
        encoded_lid = urllib.parse.quote(lid, safe="")
        self._request("DELETE", f"/users/@me/lists/{encoded_lid}")
        return {"deleted": True, "tasklist_id": lid}

    def clear_completed(self, tasklist_id: str) -> dict[str, Any]:
        """Clear all completed tasks from the specified task list."""
        lid = validate_tasklist_id(tasklist_id)
        encoded_lid = urllib.parse.quote(lid, safe="")
        self._request("POST", f"/lists/{encoded_lid}/clear")
        return {"cleared": True, "tasklist_id": lid}

    def _normalize_task(
        self,
        raw: dict[str, Any],
        tasklist_id: str,
        tasklist_title: str,
    ) -> dict[str, Any] | None:
        task_id = raw.get("id")
        if not isinstance(task_id, str) or not task_id:
            return None
        if raw.get("deleted") is True:
            return None

        status = str(raw.get("status") or "needsAction")
        due_date = parse_task_due_date(raw.get("due"))
        parent_id = raw.get("parent") if isinstance(raw.get("parent"), str) else ""

        links: list[dict[str, str]] = []
        if isinstance(raw.get("links"), list):
            for lk in raw["links"]:
                if isinstance(lk, dict) and isinstance(lk.get("link"), str) and lk["link"].strip().startswith("https://"):
                    links.append({
                        "type": str(lk.get("type") or "link"),
                        "description": str(lk.get("description") or "Source link"),
                        "url": lk["link"].strip(),
                    })

        return {
            "id": task_id,
            "tasklist_id": tasklist_id,
            "tasklist_title": tasklist_title,
            "title": str(raw.get("title") or "(Untitled task)"),
            "notes": str(raw.get("notes") or ""),
            "status": status,
            "completed": status == "completed",
            "completed_at": str(raw.get("completed") or ""),
            "due_date": due_date,
            "parent": parent_id,
            "links": links,
            "position": str(raw.get("position") or ""),
            "updated": str(raw.get("updated") or ""),
            "etag": str(raw.get("etag") or ""),
        }

    def list_tasks(self, tasklist_id: str, tasklist_title: str = "") -> list[dict[str, Any]]:
        """Retrieve all active and completed tasks (including subtasks) in a task list."""
        tasks, _ = self.list_tasks_delta(tasklist_id=tasklist_id, updated_min="", tasklist_title=tasklist_title)
        return tasks

    def list_tasks_delta(
        self,
        tasklist_id: str,
        updated_min: str = "",
        tasklist_title: str = "",
    ) -> tuple[list[dict[str, Any]], list[str]]:
        """Fetch either all tasks or tasks updated since updated_min, returning (upserted, deleted_ids)."""
        lid = validate_tasklist_id(tasklist_id)
        encoded_lid = urllib.parse.quote(lid, safe="")
        upserted: list[dict[str, Any]] = []
        deleted_ids: list[str] = []
        page_token: str | None = None

        for _ in range(MAX_PAGES):
            query: dict[str, str] = {
                "maxResults": "100",
                "showCompleted": "true",
                "showHidden": "true",
                "showDeleted": "true" if updated_min else "false",
            }
            if updated_min:
                query["updatedMin"] = updated_min
            if page_token:
                query["pageToken"] = page_token
            data = self._request("GET", f"/lists/{encoded_lid}/tasks", query=query)
            items = data.get("items")
            if isinstance(items, list):
                for item in items:
                    if not isinstance(item, dict):
                        continue
                    tid = item.get("id")
                    if item.get("deleted") is True:
                        if isinstance(tid, str) and tid:
                            deleted_ids.append(tid)
                        continue
                    norm = self._normalize_task(item, lid, tasklist_title or lid)
                    if norm is not None:
                        upserted.append(norm)
            next_token = data.get("nextPageToken")
            if isinstance(next_token, str) and next_token:
                page_token = next_token
            else:
                break

        upserted.sort(key=lambda t: (t["position"], t["title"].lower()))
        return upserted, deleted_ids

    def sync_all(self, tasklist_id: str = "") -> dict[str, Any]:
        """Fetch all task lists and tasks across all lists (or a single list)."""
        tasklists = self.list_tasklists()
        title_map = {tl["id"]: tl["title"] for tl in tasklists}

        if tasklist_id.strip():
            target_ids = [validate_tasklist_id(tasklist_id)]
        else:
            target_ids = [tl["id"] for tl in tasklists]

        merged_tasks: list[dict[str, Any]] = []
        for lid in target_ids:
            merged_tasks.extend(self.list_tasks(lid, tasklist_title=title_map.get(lid, lid)))

        return {
            "tasklists": tasklists,
            "tasks": merged_tasks,
        }

    def get_task(self, tasklist_id: str, task_id: str) -> dict[str, Any]:
        """Fetch a single task by tasklist ID and task ID."""
        lid = validate_tasklist_id(tasklist_id)
        tid = validate_task_id(task_id)
        encoded_lid = urllib.parse.quote(lid, safe="")
        encoded_tid = urllib.parse.quote(tid, safe="")
        raw = self._request("GET", f"/lists/{encoded_lid}/tasks/{encoded_tid}")
        norm = self._normalize_task(raw, lid, lid)
        if norm is None:
            raise TasksApiError("Task is deleted or malformed.", kind="not_found", status_code=404)
        return norm

    def create_task(self, tasklist_id: str, task_data: dict[str, Any]) -> dict[str, Any]:
        """Create a top-level task or 1-level subtask in Google Tasks."""
        lid = validate_tasklist_id(tasklist_id)
        body = validate_task_input(task_data)
        parent_id = body.pop("parent", "")
        query: dict[str, str] = {}
        if parent_id:
            parent_task = self.get_task(lid, parent_id)
            if parent_task.get("parent"):
                raise ValidationError("Google Tasks supports only one level of subtasks.")
            query["parent"] = parent_id

        encoded_lid = urllib.parse.quote(lid, safe="")
        raw = self._request("POST", f"/lists/{encoded_lid}/tasks", query=query or None, body=body)
        norm = self._normalize_task(raw, lid, lid)
        if norm is None:
            raise TasksApiError("Google Tasks returned an invalid created task.", kind="server")
        return norm

    def update_task(self, tasklist_id: str, task_id: str, task_data: dict[str, Any]) -> dict[str, Any]:
        """Patch an existing task title, notes, due date, or completion status."""
        lid = validate_tasklist_id(tasklist_id)
        tid = validate_task_id(task_id)
        body = validate_task_input(task_data)
        body.pop("parent", None)
        encoded_lid = urllib.parse.quote(lid, safe="")
        encoded_tid = urllib.parse.quote(tid, safe="")
        raw = self._request("PATCH", f"/lists/{encoded_lid}/tasks/{encoded_tid}", body=body)
        norm = self._normalize_task(raw, lid, lid)
        if norm is None:
            raise TasksApiError("Google Tasks returned an invalid updated task.", kind="server")
        return norm

    def set_completed(self, tasklist_id: str, task_id: str, completed: bool) -> dict[str, Any]:
        """Toggle a task between completed and needsAction."""
        lid = validate_tasklist_id(tasklist_id)
        tid = validate_task_id(task_id)
        encoded_lid = urllib.parse.quote(lid, safe="")
        encoded_tid = urllib.parse.quote(tid, safe="")
        body: dict[str, Any] = {
            "status": "completed" if completed else "needsAction",
        }
        if not completed:
            body["completed"] = None
        raw = self._request("PATCH", f"/lists/{encoded_lid}/tasks/{encoded_tid}", body=body)
        norm = self._normalize_task(raw, lid, lid)
        if norm is None:
            raise TasksApiError("Google Tasks returned an invalid task state.", kind="server")
        return norm

    def move_task(
        self,
        source_list_id: str,
        target_list_id: str,
        task_id: str,
        parent_id: str = "",
    ) -> dict[str, Any]:
        """Move a task within a list (re-parent) or safely across two different task lists."""
        src_lid = validate_tasklist_id(source_list_id)
        dst_lid = validate_tasklist_id(target_list_id)
        tid = validate_task_id(task_id)

        if src_lid == dst_lid:
            encoded_lid = urllib.parse.quote(src_lid, safe="")
            encoded_tid = urllib.parse.quote(tid, safe="")
            query: dict[str, str] = {}
            if parent_id.strip():
                pid = validate_task_id(parent_id, "Parent Task ID")
                query["parent"] = pid
            raw = self._request("POST", f"/lists/{encoded_lid}/tasks/{encoded_tid}/move", query=query or None)
            norm = self._normalize_task(raw, src_lid, src_lid)
            if norm is None:
                raise TasksApiError("Google Tasks move returned an invalid task.", kind="server")
            return norm

        existing = self.get_task(src_lid, tid)
        created = self.create_task(
            dst_lid,
            {
                "title": existing["title"],
                "notes": existing["notes"],
                "due_date": existing["due_date"],
                "status": existing["status"],
                "parent": parent_id.strip(),
            },
        )
        self.delete_task(src_lid, tid)
        return created

    def delete_task(self, tasklist_id: str, task_id: str) -> dict[str, Any]:
        """Delete a task from Google Tasks."""
        lid = validate_tasklist_id(tasklist_id)
        tid = validate_task_id(task_id)
        encoded_lid = urllib.parse.quote(lid, safe="")
        encoded_tid = urllib.parse.quote(tid, safe="")
        self._request("DELETE", f"/lists/{encoded_lid}/tasks/{encoded_tid}")
        return {"deleted": True, "tasklist_id": lid, "task_id": tid}
