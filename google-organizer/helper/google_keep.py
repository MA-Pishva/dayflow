"""Google Keep API client for notes listing, creation, and deletion."""

import json
import re
import ssl
from typing import Any, Callable
import urllib.error
import urllib.parse
import urllib.request

from auth import AuthError, AuthRequiredError, GoogleOAuthManager
from validators import ValidationError, redact_secrets

KEEP_API_BASE = "https://keep.googleapis.com/v1"
MAX_PAGES = 25
_NOTE_NAME_RE = re.compile(r"^notes/([A-Za-z0-9_-]{1,256})$")
_CONTROL_CHARS_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
MAX_TITLE_LENGTH = 1000
MAX_TEXT_LENGTH = 20000


class KeepApiError(RuntimeError):
    """Structured error raised when a Google Keep API call fails."""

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
        return "keep_access_required"
    if status_code == 404:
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
    request_headers = {"Accept": "application/json", **headers}
    if encoded_body is not None:
        request_headers["Content-Type"] = "application/json; charset=utf-8"
    request = urllib.request.Request(url, data=encoded_body, headers=request_headers, method=method)
    context = ssl.create_default_context()

    try:
        with urllib.request.urlopen(request, timeout=timeout, context=context) as response:
            raw = response.read().decode("utf-8", errors="replace")
            parsed = json.loads(raw) if raw.strip() else {}
            response_headers = {key.lower(): value for key, value in response.headers.items()}
            return int(response.status), parsed if isinstance(parsed, dict) else {}, response_headers
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", errors="replace")
        try:
            parsed = json.loads(raw) if raw.strip() else {}
        except json.JSONDecodeError:
            parsed = {}
        response_headers = {key.lower(): value for key, value in exc.headers.items()} if exc.headers else {}
        return int(exc.code), parsed if isinstance(parsed, dict) else {}, response_headers
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise KeepApiError(f"Network error contacting Google Keep: {exc}", kind="network") from exc


def _validated_note_name(raw_value: Any) -> str:
    if not isinstance(raw_value, str):
        raise ValidationError("Google Keep note ID must be a string.")
    value = raw_value.strip()
    if not value.startswith("notes/"):
        value = f"notes/{value}"
    if not _NOTE_NAME_RE.fullmatch(value):
        raise ValidationError("Invalid Google Keep note ID.")
    return value


def _validate_note_text(value: Any, label: str, maximum: int, required: bool) -> str:
    if not isinstance(value, str):
        raise ValidationError(f"Google Keep {label} must be a string.")
    cleaned = value.strip()
    if required and not cleaned:
        raise ValidationError(f"Google Keep {label} is required.")
    if len(cleaned) > maximum or _CONTROL_CHARS_RE.search(cleaned):
        raise ValidationError(f"Google Keep {label} is invalid or too long.")
    return cleaned


class GoogleKeepClient:
    """Client for Google Keep API v1 note operations supported by its public API."""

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
        url = f"{KEEP_API_BASE}{path}"
        if query:
            url = f"{url}?{urllib.parse.urlencode(query)}"

        try:
            token = self._oauth.get_valid_access_token()
        except AuthRequiredError as exc:
            raise KeepApiError(str(exc), kind="auth_required") from exc
        except AuthError as exc:
            raise KeepApiError(str(exc), kind="auth_error") from exc

        status, data, headers = self._http(method, url, {"Authorization": f"Bearer {token}"}, body, 15.0)
        if status == 401:
            try:
                token = self._oauth.get_valid_access_token(force_refresh=True)
            except AuthRequiredError as exc:
                raise KeepApiError(str(exc), kind="auth_required", status_code=401) from exc
            except AuthError as exc:
                raise KeepApiError(str(exc), kind="auth_error", status_code=401) from exc
            status, data, headers = self._http(method, url, {"Authorization": f"Bearer {token}"}, body, 15.0)

        if status in (200, 201, 204):
            return data

        retry_after: int | None = None
        if "retry-after" in headers:
            try:
                retry_after = max(1, int(headers["retry-after"]))
            except ValueError:
                retry_after = None

        kind = _classify_http_status(status)
        if kind == "keep_access_required":
            message = (
                "Google Keep API access was denied. This API requires a Google Workspace account "
                "with Keep API access enabled by its administrator."
            )
        else:
            error = data.get("error") if isinstance(data.get("error"), dict) else {}
            api_message = error.get("message") if isinstance(error.get("message"), str) else f"Google Keep API HTTP {status}"
            message = redact_secrets(api_message, [token])
        raise KeepApiError(message, kind=kind, status_code=status, retry_after=retry_after)

    @staticmethod
    def _normalize_note(raw: Any) -> dict[str, Any] | None:
        if not isinstance(raw, dict):
            return None
        name = raw.get("name")
        if not isinstance(name, str) or not _NOTE_NAME_RE.fullmatch(name) or raw.get("trashed") is True:
            return None

        title = raw.get("title") if isinstance(raw.get("title"), str) else ""
        body = raw.get("body") if isinstance(raw.get("body"), dict) else {}
        text_section = body.get("text") if isinstance(body.get("text"), dict) else {}
        text_value = text_section.get("text")
        content = text_value if isinstance(text_value, str) else ""
        list_section = body.get("list") if isinstance(body.get("list"), dict) else {}
        list_items = list_section.get("listItems")
        if not content and isinstance(list_items, list):
            lines: list[str] = []
            for item in list_items:
                if not isinstance(item, dict):
                    continue
                item_text_section = item.get("text") if isinstance(item.get("text"), dict) else {}
                item_text = item_text_section.get("text")
                if isinstance(item_text, str):
                    marker = "[x]" if item.get("checked") is True else "[ ]"
                    lines.append(f"{marker} {item_text}")
            content = "\n".join(lines)

        return {
            "id": name.removeprefix("notes/"),
            "name": name,
            "title": title,
            "content": content,
            "updated": str(raw.get("updateTime") or ""),
        }

    def list_notes(self) -> list[dict[str, Any]]:
        """List all non-trashed notes, following Keep API pagination."""
        notes: list[dict[str, Any]] = []
        page_token = ""
        for _ in range(MAX_PAGES):
            query = {"pageSize": "100"}
            if page_token:
                query["pageToken"] = page_token
            data = self._request("GET", "/notes", query=query)
            items = data.get("notes")
            if isinstance(items, list):
                for item in items:
                    note = self._normalize_note(item)
                    if note is not None:
                        notes.append(note)
            next_token = data.get("nextPageToken")
            if not isinstance(next_token, str) or not next_token:
                return notes
            page_token = next_token
        raise KeepApiError(
            f"Google Keep returned more than {MAX_PAGES} pages of notes.",
            kind="pagination_limit",
        )

    def create_note(self, title: Any, content: Any) -> dict[str, Any]:
        """Create a text note; the public API currently has no note-content update method."""
        cleaned_title = _validate_note_text(title, "title", MAX_TITLE_LENGTH, required=True)
        cleaned_content = _validate_note_text(content, "content", MAX_TEXT_LENGTH, required=False)
        raw = self._request(
            "POST",
            "/notes",
            body={"title": cleaned_title, "body": {"text": {"text": cleaned_content}}},
        )
        note = self._normalize_note(raw)
        if note is None:
            raise KeepApiError("Google Keep returned an invalid created note.", kind="server")
        return note

    def delete_note(self, note_id: Any) -> dict[str, Any]:
        """Delete a note by ID or full resource name."""
        name = _validated_note_name(note_id)
        encoded_name = urllib.parse.quote(name, safe="/")
        self._request("DELETE", f"/{encoded_name}")
        return {"deleted": True, "note_id": name.removeprefix("notes/")}
