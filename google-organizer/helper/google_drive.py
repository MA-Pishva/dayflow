"""Google Drive API v3 read-only file search client for Calendar event attachments."""

import json
import ssl
from typing import Any, Callable
import urllib.error
import urllib.parse
import urllib.request

from auth import GoogleOAuthManager
from validators import redact_secrets

DRIVE_API_BASE = "https://www.googleapis.com/drive/v3"


class DriveApiError(RuntimeError):
    """Structured error raised when a Google Drive API v3 call fails."""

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
        raise DriveApiError(f"Network error contacting Google Drive: {exc}", kind="network") from exc


def _escape_drive_query_literal(value: str) -> str:
    bs = chr(92)
    sq = chr(39)
    return value.replace(bs, bs + bs).replace(sq, bs + sq)


class GoogleDriveClient:
    """Client for Google Drive API v3 file search."""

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
        url = f"{DRIVE_API_BASE}{path}"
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
        api_msg = err_obj.get("message") if isinstance(err_obj.get("message"), str) else f"Google Drive API HTTP {status}"
        if status == 403:
            api_msg = "Google Drive access denied. Enable Google Drive API in Google Cloud Console and re-sign in via Account & OAuth."
        safe_msg = redact_secrets(api_msg, [token])
        retry_after: int | None = None
        if "retry-after" in headers:
            try:
                retry_after = max(1, int(headers["retry-after"]))
            except ValueError:
                retry_after = None
        raise DriveApiError(
            safe_msg,
            kind=_classify_http_status(status),
            status_code=status,
            retry_after=retry_after,
        )

    def search_files(self, query_text: str = "", page_size: int = 15) -> list[dict[str, str]]:
        """Search non-trashed Google Drive files by name (or list most recently modified)."""
        limit = max(1, min(50, int(page_size)))
        cleaned = query_text.strip()[:200] if isinstance(query_text, str) else ""
        if cleaned:
            escaped = _escape_drive_query_literal(cleaned)
            q_expr = f"trashed = false and name contains \x27{escaped}\x27"
        else:
            q_expr = "trashed = false"

        query = {
            "pageSize": str(limit),
            "q": q_expr,
            "orderBy": "modifiedTime desc",
            "fields": "files(id,name,mimeType,webViewLink,iconLink,modifiedTime)",
        }
        data = self._request("GET", "/files", query=query)
        raw_files = data.get("files")
        if not isinstance(raw_files, list):
            return []

        results: list[dict[str, str]] = []
        for item in raw_files:
            if not isinstance(item, dict):
                continue
            fid = item.get("id")
            if not isinstance(fid, str) or not fid.strip():
                continue
            clean_id = fid.strip()
            title = str(item.get("name") or clean_id)
            mime = str(item.get("mimeType") or "")
            raw_link = item.get("webViewLink")
            file_url = (
                raw_link.strip()
                if isinstance(raw_link, str) and raw_link.strip().startswith("https://")
                else f"https://drive.google.com/open?id={urllib.parse.quote(clean_id, safe="")}"
            )
            results.append({
                "file_id": clean_id,
                "title": title,
                "mime_type": mime,
                "file_url": file_url,
                "modified_time": str(item.get("modifiedTime") or ""),
            })
        return results
