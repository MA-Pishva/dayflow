"""Google Calendar API v3 client with Drive attachments, Meet conferencing, attendees, and sync."""

from datetime import datetime, time, timedelta, timezone
import json
import ssl
from typing import Any, Callable
import urllib.error
import urllib.parse
import urllib.request
from zoneinfo import ZoneInfo

from auth import GoogleOAuthManager
from time_utils import (
    build_google_event_times,
    local_timezone_name,
    normalize_event_window,
    parse_iso_date,
    parse_rfc3339,
    validate_timezone,
)
from validators import (
    ValidationError,
    redact_secrets,
    validate_calendar_id,
    validate_email_address,
    validate_event_input,
)

CALENDAR_API_BASE = "https://www.googleapis.com/calendar/v3"
MAX_PAGES = 25

DEFAULT_EVENT_COLORS: list[dict[str, str]] = [
    {"id": "1", "name": "Lavender", "background": "#7986cb", "foreground": "#1d1d1d"},
    {"id": "2", "name": "Sage", "background": "#33b679", "foreground": "#1d1d1d"},
    {"id": "3", "name": "Grape", "background": "#8e24aa", "foreground": "#ffffff"},
    {"id": "4", "name": "Flamingo", "background": "#e67c73", "foreground": "#1d1d1d"},
    {"id": "5", "name": "Banana", "background": "#f6bf26", "foreground": "#1d1d1d"},
    {"id": "6", "name": "Tangerine", "background": "#f4511e", "foreground": "#1d1d1d"},
    {"id": "7", "name": "Peacock", "background": "#039be5", "foreground": "#1d1d1d"},
    {"id": "8", "name": "Graphite", "background": "#616161", "foreground": "#ffffff"},
    {"id": "9", "name": "Blueberry", "background": "#3f51b5", "foreground": "#ffffff"},
    {"id": "10", "name": "Basil", "background": "#0b8043", "foreground": "#ffffff"},
    {"id": "11", "name": "Tomato", "background": "#d50000", "foreground": "#ffffff"},
]

_COLOR_NAMES = {c["id"]: c["name"] for c in DEFAULT_EVENT_COLORS}
_COLOR_HEX = {c["id"]: c["background"] for c in DEFAULT_EVENT_COLORS}


class CalendarApiError(RuntimeError):
    """Structured error raised when a Google Calendar API v3 call fails."""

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
        raise CalendarApiError(f"Network error contacting Google Calendar: {exc}", kind="network") from exc


def _validate_resource_id(raw_id: Any, label: str) -> str:
    if not isinstance(raw_id, str) or not raw_id.strip():
        raise ValidationError(f"{label} is required.")
    cleaned = raw_id.strip()
    if "/" in cleaned or ".." in cleaned or len(cleaned) > 256:
        raise ValidationError(f"Invalid {label}.")
    return cleaned


def _extract_meet_link(raw: dict[str, Any]) -> str:
    direct = raw.get("hangoutLink")
    if isinstance(direct, str) and direct.strip():
        return direct.strip()
    conf = raw.get("conferenceData")
    if isinstance(conf, dict):
        entries = conf.get("entryPoints")
        if isinstance(entries, list):
            for ep in entries:
                if isinstance(ep, dict) and ep.get("entryPointType") == "video":
                    uri = ep.get("uri")
                    if isinstance(uri, str) and uri.strip():
                        return uri.strip()
    return ""


class GoogleCalendarClient:
    """Client for Google Calendar API v3 calendarList, colors, freeBusy, and events endpoints."""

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
        url = f"{CALENDAR_API_BASE}{path}"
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
        api_msg = err_obj.get("message") if isinstance(err_obj.get("message"), str) else f"Google Calendar API HTTP {status}"
        safe_msg = redact_secrets(api_msg, [token])
        retry_after: int | None = None
        if "retry-after" in headers:
            try:
                retry_after = max(1, int(headers["retry-after"]))
            except ValueError:
                retry_after = None
        raise CalendarApiError(
            safe_msg,
            kind=_classify_http_status(status),
            status_code=status,
            retry_after=retry_after,
        )

    def get_colors(self) -> list[dict[str, str]]:
        """Fetch Google Calendar event color definitions (falling back to standard 11 colors)."""
        data = self._request("GET", "/colors")
        raw_events = data.get("event")
        if not isinstance(raw_events, dict) or not raw_events:
            return [dict(c) for c in DEFAULT_EVENT_COLORS]

        palette: list[dict[str, str]] = []
        for cid in sorted(raw_events.keys(), key=lambda k: int(k) if str(k).isdigit() else 99):
            entry = raw_events.get(cid)
            if not isinstance(entry, dict):
                continue
            bg = str(entry.get("background") or _COLOR_HEX.get(str(cid), ""))
            fg = str(entry.get("foreground") or "#1d1d1d")
            palette.append({
                "id": str(cid),
                "name": _COLOR_NAMES.get(str(cid), f"Color {cid}"),
                "background": bg,
                "foreground": fg,
            })
        return palette or [dict(c) for c in DEFAULT_EVENT_COLORS]

    def list_calendars(self) -> list[dict[str, Any]]:
        """Retrieve all calendars in the authenticated user calendarList."""
        calendars: list[dict[str, Any]] = []
        page_token: str | None = None

        for _ in range(MAX_PAGES):
            query: dict[str, str] = {"maxResults": "250"}
            if page_token:
                query["pageToken"] = page_token
            data = self._request("GET", "/users/me/calendarList", query=query)
            items = data.get("items")
            if isinstance(items, list):
                for item in items:
                    if not isinstance(item, dict) or not isinstance(item.get("id"), str):
                        continue
                    calendars.append({
                        "id": item["id"],
                        "summary": str(item.get("summaryOverride") or item.get("summary") or item["id"]),
                        "primary": bool(item.get("primary", False)),
                        "access_role": str(item.get("accessRole") or "reader"),
                        "background_color": str(item.get("backgroundColor") or ""),
                        "time_zone": str(item.get("timeZone") or ""),
                        "selected": item.get("selected", True) is not False,
                    })
            next_token = data.get("nextPageToken")
            if isinstance(next_token, str) and next_token:
                page_token = next_token
            else:
                break

        calendars.sort(key=lambda c: (not c["primary"], c["summary"].lower()))
        return calendars

    def _normalize_event(
        self,
        raw: dict[str, Any],
        calendar_id: str,
        calendar_summary: str,
        display_tz: str,
    ) -> dict[str, Any] | None:
        event_id = raw.get("id")
        if not isinstance(event_id, str) or not event_id:
            return None
        if raw.get("status") == "cancelled":
            return None
        start_obj = raw.get("start")
        end_obj = raw.get("end")
        if not isinstance(start_obj, dict) or not isinstance(end_obj, dict):
            return None

        win = normalize_event_window(start_obj, end_obj, display_tz=display_tz)
        recurrence = raw.get("recurrence") if isinstance(raw.get("recurrence"), list) else []
        recurring_event_id = raw.get("recurringEventId") if isinstance(raw.get("recurringEventId"), str) else ""
        color_id = str(raw.get("colorId") or "")
        event_type = str(raw.get("eventType") or "default")
        hangout_link = _extract_meet_link(raw)

        raw_rem = raw.get("reminders") if isinstance(raw.get("reminders"), dict) else {}
        use_default_rem = raw_rem.get("useDefault", True) is not False
        overrides: list[dict[str, Any]] = []
        if not use_default_rem and isinstance(raw_rem.get("overrides"), list):
            for ov in raw_rem["overrides"]:
                if isinstance(ov, dict) and isinstance(ov.get("minutes"), int):
                    overrides.append({
                        "method": str(ov.get("method") or "popup"),
                        "minutes": int(ov["minutes"]),
                    })

        attendees: list[dict[str, Any]] = []
        if isinstance(raw.get("attendees"), list):
            for att in raw["attendees"]:
                if isinstance(att, dict) and isinstance(att.get("email"), str) and att["email"].strip():
                    attendees.append({
                        "email": att["email"].strip(),
                        "display_name": str(att.get("displayName") or ""),
                        "response_status": str(att.get("responseStatus") or "needsAction"),
                        "optional": bool(att.get("optional", False)),
                        "organizer": bool(att.get("organizer", False)),
                        "self": bool(att.get("self", False)),
                    })

        attachments: list[dict[str, str]] = []
        if isinstance(raw.get("attachments"), list):
            for att in raw["attachments"]:
                if isinstance(att, dict) and isinstance(att.get("fileUrl"), str) and att["fileUrl"].strip():
                    attachments.append({
                        "file_id": str(att.get("fileId") or ""),
                        "file_url": att["fileUrl"].strip(),
                        "title": str(att.get("title") or "Attachment"),
                        "mime_type": str(att.get("mimeType") or ""),
                    })

        return {
            "id": event_id,
            "calendar_id": calendar_id,
            "calendar_summary": calendar_summary,
            "summary": str(raw.get("summary") or "(No title)"),
            "description": str(raw.get("description") or ""),
            "location": str(raw.get("location") or ""),
            "status": str(raw.get("status") or "confirmed"),
            "event_type": event_type,
            "color_id": color_id,
            "color_hex": _COLOR_HEX.get(color_id, ""),
            "hangout_link": hangout_link,
            "has_meet": bool(hangout_link),
            "attendees": attendees,
            "attachments": attachments,
            "reminders_use_default": use_default_rem,
            "reminders": overrides,
            "updated": str(raw.get("updated") or ""),
            "etag": str(raw.get("etag") or ""),
            "html_link": str(raw.get("htmlLink") or ""),
            "recurring_event_id": recurring_event_id,
            "is_recurring": bool(recurrence or recurring_event_id),
            "recurrence": [r for r in recurrence if isinstance(r, str)],
            **win,
        }

    def list_events(
        self,
        calendar_id: str,
        time_min: str,
        time_max: str,
        calendar_summary: str = "",
        display_tz: str | None = None,
        search_query: str = "",
    ) -> list[dict[str, Any]]:
        """List and normalize events in [time_min, time_max) with recurring instances expanded."""
        events, _, _ = self.list_events_delta(
            calendar_id=calendar_id,
            time_min=time_min,
            time_max=time_max,
            sync_token="",
            calendar_summary=calendar_summary,
            display_tz=display_tz,
            search_query=search_query,
        )
        return events

    def list_events_delta(
        self,
        calendar_id: str,
        time_min: str = "",
        time_max: str = "",
        sync_token: str = "",
        calendar_summary: str = "",
        display_tz: str | None = None,
        search_query: str = "",
    ) -> tuple[list[dict[str, Any]], list[str], str]:
        """Fetch either a windowed event list or incremental syncToken delta, returning (upserted, cancelled_ids, next_sync_token)."""
        cid = validate_calendar_id(calendar_id)
        tz_name = validate_timezone(display_tz or local_timezone_name())
        encoded_cid = urllib.parse.quote(cid, safe="")

        upserted: list[dict[str, Any]] = []
        cancelled_ids: list[str] = []
        page_token: str | None = None
        next_sync_token = ""

        for _ in range(MAX_PAGES):
            query: dict[str, str] = {
                "singleEvents": "true",
                "maxResults": "2500",
            }
            if sync_token:
                query["syncToken"] = sync_token
            else:
                query["orderBy"] = "startTime"
                if time_min:
                    query["timeMin"] = time_min
                if time_max:
                    query["timeMax"] = time_max
                if search_query.strip():
                    query["q"] = search_query.strip()
            if page_token:
                query["pageToken"] = page_token

            data = self._request("GET", f"/calendars/{encoded_cid}/events", query=query)
            items = data.get("items")
            if isinstance(items, list):
                for item in items:
                    if not isinstance(item, dict):
                        continue
                    ev_id = item.get("id")
                    if item.get("status") == "cancelled":
                        if isinstance(ev_id, str) and ev_id:
                            cancelled_ids.append(ev_id)
                        continue
                    norm = self._normalize_event(item, cid, calendar_summary or cid, tz_name)
                    if norm is not None:
                        upserted.append(norm)

            if isinstance(data.get("nextSyncToken"), str) and data["nextSyncToken"]:
                next_sync_token = data["nextSyncToken"]

            next_token = data.get("nextPageToken")
            if isinstance(next_token, str) and next_token:
                page_token = next_token
            else:
                break

        return upserted, cancelled_ids, next_sync_token

    def query_free_busy(
        self,
        start_date_str: str,
        end_date_str: str,
        start_time_str: str = "09:00",
        end_time_str: str = "10:00",
        is_all_day: bool = False,
        emails: list[str] | None = None,
        display_tz: str | None = None,
    ) -> dict[str, Any]:
        """Query POST /calendar/v3/freeBusy for primary calendar and invited guest emails."""
        tz_name = validate_timezone(display_tz or local_timezone_name())
        zone = ZoneInfo(tz_name)

        if is_all_day:
            s_date = parse_iso_date(start_date_str)
            e_date = parse_iso_date(end_date_str)
            if e_date <= s_date:
                e_date = s_date + timedelta(days=1)
            time_min = datetime.combine(s_date, time.min, tzinfo=zone).isoformat(timespec="seconds")
            time_max = datetime.combine(e_date, time.min, tzinfo=zone).isoformat(timespec="seconds")
        else:
            start_obj, end_obj = build_google_event_times(
                is_all_day=False,
                start_date_str=start_date_str,
                end_date_str=end_date_str,
                start_time_str=start_time_str,
                end_time_str=end_time_str,
                tz_name=tz_name,
            )
            time_min = start_obj["dateTime"]
            time_max = end_obj["dateTime"]

        target_ids: list[str] = ["primary"]
        seen: set[str] = {"primary"}
        for raw_email in emails or []:
            if isinstance(raw_email, str) and raw_email.strip():
                valid_email = validate_email_address(raw_email)
                if valid_email.lower() not in seen:
                    seen.add(valid_email.lower())
                    target_ids.append(valid_email)

        payload = {
            "timeMin": time_min,
            "timeMax": time_max,
            "timeZone": tz_name,
            "items": [{"id": item_id} for item_id in target_ids],
        }
        data = self._request("POST", "/freeBusy", body=payload)
        raw_cals = data.get("calendars") if isinstance(data.get("calendars"), dict) else {}

        schedules: list[dict[str, Any]] = []
        for item_id in target_ids:
            info = raw_cals.get(item_id) if isinstance(raw_cals.get(item_id), dict) else {}
            errors = info.get("errors") if isinstance(info.get("errors"), list) else []
            busy_raw = info.get("busy") if isinstance(info.get("busy"), list) else []
            slots: list[dict[str, str]] = []
            for slot in busy_raw:
                if not isinstance(slot, dict):
                    continue
                s_raw = slot.get("start")
                e_raw = slot.get("end")
                if isinstance(s_raw, str) and isinstance(e_raw, str):
                    s_dt = parse_rfc3339(s_raw).astimezone(zone)
                    e_dt = parse_rfc3339(e_raw).astimezone(zone)
                    slots.append({
                        "start_date": s_dt.date().isoformat(),
                        "start_time": s_dt.strftime("%H:%M"),
                        "end_time": e_dt.strftime("%H:%M"),
                    })
            schedules.append({
                "id": item_id,
                "label": "My calendar" if item_id == "primary" else item_id,
                "inaccessible": len(errors) > 0,
                "busy_count": len(slots),
                "busy": slots,
            })

        return {
            "time_zone": tz_name,
            "time_min": time_min,
            "time_max": time_max,
            "schedules": schedules,
        }

    def search_events(
        self,
        query_text: str,
        calendar_id: str = "",
        display_tz: str | None = None,
    ) -> list[dict[str, Any]]:
        """Search Google Calendar events by keyword across selected calendars."""
        cleaned_q = query_text.strip()
        if not cleaned_q:
            return []
        tz_name = validate_timezone(display_tz or local_timezone_name())
        now_utc = datetime.now(timezone.utc)
        time_min = (now_utc - timedelta(days=365)).isoformat(timespec="seconds")
        time_max = (now_utc + timedelta(days=365)).isoformat(timespec="seconds")

        calendars = self.list_calendars()
        cal_map = {c["id"]: c["summary"] for c in calendars}
        if calendar_id.strip():
            target_ids = [validate_calendar_id(calendar_id)]
        else:
            target_ids = [c["id"] for c in calendars if c.get("selected", True)]
            if not target_ids and calendars:
                target_ids = [calendars[0]["id"]]

        results: list[dict[str, Any]] = []
        for cid in target_ids:
            results.extend(
                self.list_events(
                    calendar_id=cid,
                    time_min=time_min,
                    time_max=time_max,
                    calendar_summary=cal_map.get(cid, cid),
                    display_tz=tz_name,
                    search_query=cleaned_q,
                )
            )
        results.sort(key=lambda ev: (ev["sort_key"], ev["summary"].lower()))
        return results

    def sync_window(
        self,
        time_min: str | None = None,
        time_max: str | None = None,
        calendar_id: str = "",
        display_tz: str | None = None,
    ) -> dict[str, Any]:
        """Fetch calendars and merged chronological events across a time window."""
        tz_name = validate_timezone(display_tz or local_timezone_name())
        now_utc = datetime.now(timezone.utc)
        resolved_min = time_min or (now_utc - timedelta(days=35)).isoformat(timespec="seconds")
        resolved_max = time_max or (now_utc + timedelta(days=95)).isoformat(timespec="seconds")

        calendars = self.list_calendars()
        cal_map = {c["id"]: c["summary"] for c in calendars}

        if calendar_id.strip():
            target_ids = [validate_calendar_id(calendar_id)]
        else:
            target_ids = [c["id"] for c in calendars if c.get("selected", True)]
            if not target_ids and calendars:
                target_ids = [calendars[0]["id"]]

        merged_events: list[dict[str, Any]] = []
        for cid in target_ids:
            summary = cal_map.get(cid, cid)
            merged_events.extend(
                self.list_events(
                    calendar_id=cid,
                    time_min=resolved_min,
                    time_max=resolved_max,
                    calendar_summary=summary,
                    display_tz=tz_name,
                )
            )

        merged_events.sort(key=lambda ev: (ev["sort_key"], ev["summary"].lower()))
        return {
            "time_zone": tz_name,
            "time_min": resolved_min,
            "time_max": resolved_max,
            "calendars": calendars,
            "events": merged_events,
        }

    def get_event(self, calendar_id: str, event_id: str, display_tz: str | None = None) -> dict[str, Any]:
        """Fetch a single event (including master recurring event metadata)."""
        cid = validate_calendar_id(calendar_id)
        eid = _validate_resource_id(event_id, "Event ID")
        tz_name = validate_timezone(display_tz or local_timezone_name())
        encoded_cid = urllib.parse.quote(cid, safe="")
        encoded_eid = urllib.parse.quote(eid, safe="")
        raw = self._request("GET", f"/calendars/{encoded_cid}/events/{encoded_eid}")
        norm = self._normalize_event(raw, cid, cid, tz_name)
        if norm is None:
            raise CalendarApiError("Event is cancelled or malformed.", kind="not_found", status_code=404)
        return norm

    def create_event(self, calendar_id: str, event_data: dict[str, Any], display_tz: str | None = None) -> dict[str, Any]:
        """Validate and insert a new event or birthday into Google Calendar."""
        cid = validate_calendar_id(calendar_id)
        tz_name = validate_timezone(display_tz or local_timezone_name())
        body = validate_event_input(event_data, default_tz=tz_name)
        if body.get("eventType") == "birthday":
            cid = "primary"
        encoded_cid = urllib.parse.quote(cid, safe="")
        raw = self._request(
            "POST",
            f"/calendars/{encoded_cid}/events",
            query={"conferenceDataVersion": "1", "supportsAttachments": "true"},
            body=body,
        )
        norm = self._normalize_event(raw, cid, cid, tz_name)
        if norm is None:
            raise CalendarApiError("Google Calendar returned an invalid created event.", kind="server")
        return norm

    def update_event(
        self,
        calendar_id: str,
        event_id: str,
        event_data: dict[str, Any],
        display_tz: str | None = None,
    ) -> dict[str, Any]:
        """Validate and patch an existing event in Google Calendar."""
        cid = validate_calendar_id(calendar_id)
        eid = _validate_resource_id(event_id, "Event ID")
        tz_name = validate_timezone(display_tz or local_timezone_name())
        body = validate_event_input(event_data, default_tz=tz_name)
        encoded_cid = urllib.parse.quote(cid, safe="")
        encoded_eid = urllib.parse.quote(eid, safe="")
        raw = self._request(
            "PATCH",
            f"/calendars/{encoded_cid}/events/{encoded_eid}",
            query={"conferenceDataVersion": "1", "supportsAttachments": "true"},
            body=body,
        )
        norm = self._normalize_event(raw, cid, cid, tz_name)
        if norm is None:
            raise CalendarApiError("Google Calendar returned an invalid updated event.", kind="server")
        return norm

    def delete_event(self, calendar_id: str, event_id: str) -> dict[str, Any]:
        """Delete an event from Google Calendar."""
        cid = validate_calendar_id(calendar_id)
        eid = _validate_resource_id(event_id, "Event ID")
        encoded_cid = urllib.parse.quote(cid, safe="")
        encoded_eid = urllib.parse.quote(eid, safe="")
        self._request("DELETE", f"/calendars/{encoded_cid}/events/{encoded_eid}")
        return {"deleted": True, "calendar_id": cid, "event_id": eid}
