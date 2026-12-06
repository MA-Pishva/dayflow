"""Strict input validation, OAuth payload checks, Calendar/Tasks schemas, and secret redaction."""

from datetime import timedelta
import hmac
import re
import secrets
from typing import Any, Iterable

from time_utils import TimeFormatError, build_google_event_times, format_task_due_rfc3339, parse_iso_date

_CLIENT_ID_RE = re.compile(r"^[A-Za-z0-9._-]{10,256}$")
_CALENDAR_ID_RE = re.compile(r"^[A-Za-z0-9._@+#=-]{1,320}$")
_TASK_ID_RE = re.compile(r"^[A-Za-z0-9._:=-]{1,256}$")
_EMAIL_RE = re.compile(r"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$")
_RRULE_SAFE_RE = re.compile(r"^RRULE:[A-Z0-9;=,_-]{4,240}$")
_CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]")
_VALID_COLOR_IDS = frozenset({str(i) for i in range(1, 12)})

_RECURRENCE_PRESETS = {
    "NONE": [],
    "DAILY": ["RRULE:FREQ=DAILY"],
    "WEEKLY": ["RRULE:FREQ=WEEKLY"],
    "MONTHLY": ["RRULE:FREQ=MONTHLY"],
    "YEARLY": ["RRULE:FREQ=YEARLY"],
}


class ValidationError(ValueError):
    """Raised when user input or an external API payload fails validation."""


def validate_client_id(raw_value: Any) -> str:
    """Validate and normalize a Google OAuth 2.0 Client ID."""
    if not isinstance(raw_value, str):
        raise ValidationError("OAuth Client ID must be a string.")
    value = raw_value.strip()
    if not value:
        raise ValidationError("OAuth Client ID is required.")
    if not _CLIENT_ID_RE.match(value):
        raise ValidationError("OAuth Client ID contains invalid characters or length.")
    return value


def validate_client_secret(raw_value: Any) -> str:
    """Validate an optional Google OAuth 2.0 Client Secret."""
    if raw_value is None:
        return ""
    if not isinstance(raw_value, str):
        raise ValidationError("OAuth Client Secret must be a string.")
    value = raw_value.strip()
    if not value:
        return ""
    if len(value) < 8 or len(value) > 256 or _CONTROL_CHARS_RE.search(value) or any(ch.isspace() for ch in value):
        raise ValidationError("OAuth Client Secret format is invalid.")
    return value


def verify_oauth_state(expected_state: str, received_state: Any) -> None:
    """Constant-time CSRF state verification for OAuth loopback callbacks."""
    if not isinstance(expected_state, str) or len(expected_state) < 16:
        raise ValidationError("Internal OAuth state is invalid.")
    if not isinstance(received_state, str) or not received_state:
        raise ValidationError("Missing OAuth state parameter in callback.")
    if not hmac.compare_digest(expected_state.encode("utf-8"), received_state.encode("utf-8")):
        raise ValidationError("OAuth state mismatch; possible CSRF attempt blocked.")


def validate_token_payload(payload: Any) -> dict[str, Any]:
    """Validate an OAuth 2.0 token response dictionary from Google."""
    if not isinstance(payload, dict):
        raise ValidationError("Token response must be a JSON object.")
    access_token = payload.get("access_token")
    if not isinstance(access_token, str) or not access_token.strip():
        raise ValidationError("Token response missing valid access_token.")
    expires_in = payload.get("expires_in", 3600)
    if not isinstance(expires_in, int) or isinstance(expires_in, bool) or expires_in <= 0:
        raise ValidationError("Token response has invalid expires_in.")
    token_type = payload.get("token_type", "Bearer")
    if not isinstance(token_type, str) or token_type.lower() != "bearer":
        raise ValidationError("Unsupported OAuth token_type.")
    refresh_token = payload.get("refresh_token")
    if refresh_token is not None and (not isinstance(refresh_token, str) or not refresh_token.strip()):
        raise ValidationError("Token response contains empty refresh_token.")
    return {
        "access_token": access_token.strip(),
        "expires_in": expires_in,
        "token_type": "Bearer",
        "refresh_token": refresh_token.strip() if isinstance(refresh_token, str) else None,
        "scope": payload.get("scope", "") if isinstance(payload.get("scope"), str) else "",
    }


def validate_calendar_id(raw_value: Any) -> str:
    """Validate a Google Calendar ID (primary, group email, or #holiday/#contacts ID)."""
    if not isinstance(raw_value, str):
        raise ValidationError("Calendar ID must be a string.")
    value = raw_value.strip()
    if not value or ".." in value or not _CALENDAR_ID_RE.match(value):
        raise ValidationError("Invalid Google Calendar ID.")
    return value


def validate_email_address(raw_value: Any) -> str:
    """Validate and normalize a guest email address."""
    if not isinstance(raw_value, str):
        raise ValidationError("Guest email must be a string.")
    cleaned = raw_value.strip()
    if not cleaned or len(cleaned) > 254 or ".." in cleaned or not _EMAIL_RE.match(cleaned):
        raise ValidationError(f"Invalid guest email address: {raw_value}")
    return cleaned


def validate_attendees(raw_value: Any) -> list[dict[str, Any]]:
    """Validate and deduplicate an optional list of event attendees."""
    if raw_value is None or raw_value == "":
        return []
    if not isinstance(raw_value, list):
        raise ValidationError("Attendees must be a list.")
    if len(raw_value) > 100:
        raise ValidationError("Google Calendar events support up to 100 guests in this editor.")

    seen: set[str] = set()
    cleaned_list: list[dict[str, Any]] = []
    for entry in raw_value:
        if isinstance(entry, str):
            email = validate_email_address(entry)
            optional = False
            display_name = ""
        elif isinstance(entry, dict):
            email = validate_email_address(entry.get("email", ""))
            optional = bool(entry.get("optional", False))
            raw_name = entry.get("displayName") or entry.get("display_name") or ""
            display_name = str(raw_name).strip()[:200] if isinstance(raw_name, str) else ""
        else:
            raise ValidationError("Each attendee must be an email string or object.")

        lower_key = email.lower()
        if lower_key in seen:
            continue
        seen.add(lower_key)
        item: dict[str, Any] = {"email": email, "optional": optional}
        if display_name:
            item["displayName"] = display_name
        cleaned_list.append(item)
    return cleaned_list


def validate_attachments(raw_value: Any) -> list[dict[str, str]]:
    """Validate and deduplicate optional Google Drive attachments on a Calendar event."""
    if raw_value is None or raw_value == "":
        return []
    if not isinstance(raw_value, list):
        raise ValidationError("Attachments must be a list.")
    if len(raw_value) > 25:
        raise ValidationError("Google Calendar events support up to 25 attachments.")

    seen_urls: set[str] = set()
    cleaned: list[dict[str, str]] = []
    for entry in raw_value:
        if not isinstance(entry, dict):
            raise ValidationError("Each attachment must be an object.")
        raw_url = entry.get("file_url") or entry.get("fileUrl") or ""
        if not isinstance(raw_url, str):
            raise ValidationError("Attachment file URL must be a string.")
        file_url = raw_url.strip()
        if not file_url.startswith("https://") or len(file_url) > 2048 or _CONTROL_CHARS_RE.search(file_url) or any(ch.isspace() for ch in file_url):
            raise ValidationError("Attachment file URL must be a valid HTTPS Google Drive link.")
        if file_url in seen_urls:
            continue
        seen_urls.add(file_url)

        raw_title = entry.get("title", "Drive attachment")
        title = str(raw_title).strip()[:500] if isinstance(raw_title, str) and raw_title.strip() else "Drive attachment"
        att_obj: dict[str, str] = {"fileUrl": file_url, "title": title}
        raw_mime = entry.get("mime_type") or entry.get("mimeType") or ""
        if isinstance(raw_mime, str) and raw_mime.strip():
            att_obj["mimeType"] = raw_mime.strip()[:200]
        cleaned.append(att_obj)
    return cleaned


def validate_color_id(raw_value: Any) -> str:
    """Validate an optional Google Calendar event colorId (1..11 or empty for default)."""
    if raw_value is None:
        return ""
    if isinstance(raw_value, int) and not isinstance(raw_value, bool):
        raw_value = str(raw_value)
    if not isinstance(raw_value, str):
        raise ValidationError("Color ID must be a string.")
    cleaned = raw_value.strip()
    if not cleaned or cleaned == "0" or cleaned.lower() == "default":
        return ""
    if cleaned not in _VALID_COLOR_IDS:
        raise ValidationError("Color ID must be between 1 and 11.")
    return cleaned


def validate_reminders(raw_value: Any) -> dict[str, Any] | None:
    """Validate optional custom notification overrides (up to 5 popup/email reminders)."""
    if raw_value is None or raw_value == "" or raw_value == "default":
        return None
    if isinstance(raw_value, dict):
        if raw_value.get("useDefault") is True:
            return {"useDefault": True}
        raw_list = raw_value.get("overrides", [])
    elif isinstance(raw_value, list):
        raw_list = raw_value
    else:
        raise ValidationError("Reminders must be a list of notification rules.")

    if not isinstance(raw_list, list):
        raise ValidationError("Reminder overrides must be a list.")
    if not raw_list:
        return {"useDefault": True}
    if len(raw_list) > 5:
        raise ValidationError("Google Calendar supports up to 5 notifications per event.")

    overrides: list[dict[str, Any]] = []
    for item in raw_list:
        if not isinstance(item, dict):
            raise ValidationError("Each notification rule must be an object.")
        method = str(item.get("method", "popup")).strip().lower()
        if method not in ("popup", "email"):
            raise ValidationError("Notification method must be popup or email.")
        raw_minutes = item.get("minutes", 30)
        if isinstance(raw_minutes, bool) or not isinstance(raw_minutes, (int, float, str)):
            raise ValidationError("Notification minutes must be a number.")
        try:
            minutes = int(raw_minutes)
        except ValueError as exc:
            raise ValidationError("Notification minutes must be an integer.") from exc
        if minutes < 0 or minutes > 40320:
            raise ValidationError("Notification lead time must be between 0 and 40320 minutes (4 weeks).")
        overrides.append({"method": method, "minutes": minutes})
    return {"useDefault": False, "overrides": overrides}


def validate_rrule(raw_value: Any) -> list[str]:
    """Validate an optional recurrence preset or RFC 5545 RRULE string."""
    if raw_value is None:
        return []
    if isinstance(raw_value, list):
        if not raw_value:
            return []
        if len(raw_value) != 1 or not isinstance(raw_value[0], str):
            raise ValidationError("Only a single RRULE string is supported.")
        raw_value = raw_value[0]
    if not isinstance(raw_value, str):
        raise ValidationError("Recurrence rule must be a string.")

    cleaned = raw_value.strip().upper()
    if not cleaned:
        return []
    if cleaned in _RECURRENCE_PRESETS:
        return list(_RECURRENCE_PRESETS[cleaned])
    if cleaned.startswith("FREQ="):
        cleaned = "RRULE:" + cleaned
    if not _RRULE_SAFE_RE.match(cleaned) or "FREQ=" not in cleaned:
        raise ValidationError("Recurrence rule must be a valid RFC 5545 RRULE (e.g. RRULE:FREQ=WEEKLY).")
    return [cleaned]


def validate_event_input(data: Any, default_tz: str = "UTC") -> dict[str, Any]:
    """Validate user event or birthday fields and build a Google Calendar API v3 payload."""
    if not isinstance(data, dict):
        raise ValidationError("Event payload must be a JSON object.")

    raw_type = str(data.get("event_type", "default")).strip().lower()
    if raw_type not in ("default", "birthday"):
        raise ValidationError("Event type must be default or birthday.")

    raw_summary = data.get("summary")
    if not isinstance(raw_summary, str) or not raw_summary.strip():
        label = "Name" if raw_type == "birthday" else "Event title"
        raise ValidationError(f"{label} is required.")
    summary = raw_summary.strip()
    if len(summary) > 500:
        raise ValidationError("Event title must be 500 characters or fewer.")

    color_id = validate_color_id(data.get("color_id", ""))
    reminders = validate_reminders(data.get("reminders"))

    if raw_type == "birthday":
        try:
            bday_start = parse_iso_date(str(data.get("start_date", "")))
        except TimeFormatError as exc:
            raise ValidationError(str(exc)) from exc
        bday_end = bday_start + timedelta(days=1)
        bday_body: dict[str, Any] = {
            "summary": summary,
            "eventType": "birthday",
            "birthdayProperties": {"type": "birthday"},
            "start": {"date": bday_start.isoformat()},
            "end": {"date": bday_end.isoformat()},
            "recurrence": ["RRULE:FREQ=YEARLY"],
        }
        if color_id:
            bday_body["colorId"] = color_id
        if reminders is not None:
            bday_body["reminders"] = reminders
        return bday_body

    raw_desc = data.get("description", "")
    if raw_desc is None:
        raw_desc = ""
    if not isinstance(raw_desc, str) or len(raw_desc) > 8000:
        raise ValidationError("Event description must be 8000 characters or fewer.")

    raw_loc = data.get("location", "")
    if raw_loc is None:
        raw_loc = ""
    if not isinstance(raw_loc, str) or len(raw_loc.strip()) > 500:
        raise ValidationError("Event location must be 500 characters or fewer.")

    is_all_day = bool(data.get("is_all_day", False))
    start_date = data.get("start_date", "")
    end_date = data.get("end_date", start_date)
    start_time = data.get("start_time", "09:00")
    end_time = data.get("end_time", "10:00")
    tz_name = data.get("time_zone") or default_tz

    try:
        start_obj, end_obj = build_google_event_times(
            is_all_day=is_all_day,
            start_date_str=str(start_date),
            end_date_str=str(end_date),
            start_time_str=str(start_time),
            end_time_str=str(end_time),
            tz_name=str(tz_name),
        )
    except TimeFormatError as exc:
        raise ValidationError(str(exc)) from exc

    recurrence = validate_rrule(data.get("recurrence", ""))

    event_body: dict[str, Any] = {
        "summary": summary,
        "description": raw_desc,
        "location": raw_loc.strip(),
        "start": start_obj,
        "end": end_obj,
    }
    if recurrence:
        event_body["recurrence"] = recurrence
    if color_id:
        event_body["colorId"] = color_id
    if reminders is not None:
        event_body["reminders"] = reminders
    if "attendees" in data:
        event_body["attendees"] = validate_attendees(data.get("attendees"))
    if "attachments" in data:
        event_body["attachments"] = validate_attachments(data.get("attachments"))
    if data.get("remove_meet") is True:
        event_body["conferenceData"] = None
    elif data.get("add_meet") is True and data.get("has_existing_meet") is not True:
        event_body["conferenceData"] = {
            "createRequest": {
                "requestId": f"noctalia-{secrets.token_hex(8)}",
                "conferenceSolutionKey": {"type": "hangoutsMeet"},
            }
        }
    return event_body


def validate_tasklist_id(raw_value: Any) -> str:
    """Validate a Google Tasks tasklist ID (or @default)."""
    if not isinstance(raw_value, str):
        raise ValidationError("Task list ID must be a string.")
    value = raw_value.strip()
    if value == "@default":
        return value
    if not value or ".." in value or not _TASK_ID_RE.match(value):
        raise ValidationError("Invalid Google Tasks list ID.")
    return value


def validate_tasklist_title(raw_value: Any) -> str:
    """Validate a Google Tasks list title."""
    if not isinstance(raw_value, str) or not raw_value.strip():
        raise ValidationError("Task list title is required.")
    cleaned = raw_value.strip()
    if len(cleaned) > 256:
        raise ValidationError("Task list title must be 256 characters or fewer.")
    return cleaned


def validate_task_id(raw_value: Any, label: str = "Task ID") -> str:
    """Validate a Google Tasks task or parent task ID."""
    if not isinstance(raw_value, str):
        raise ValidationError(f"{label} must be a string.")
    value = raw_value.strip()
    if not value or ".." in value or not _TASK_ID_RE.match(value):
        raise ValidationError(f"Invalid {label}.")
    return value


def validate_task_input(data: Any) -> dict[str, Any]:
    """Validate user task fields and build a Google Tasks API v1 task body."""
    if not isinstance(data, dict):
        raise ValidationError("Task payload must be a JSON object.")

    raw_title = data.get("title")
    if not isinstance(raw_title, str) or not raw_title.strip():
        raise ValidationError("Task title is required.")
    title = raw_title.strip()
    if len(title) > 1024:
        raise ValidationError("Task title must be 1024 characters or fewer.")

    raw_notes = data.get("notes", "")
    if raw_notes is None:
        raw_notes = ""
    if not isinstance(raw_notes, str) or len(raw_notes) > 8192:
        raise ValidationError("Task notes must be 8192 characters or fewer.")

    raw_status = data.get("status", "needsAction")
    if raw_status not in ("needsAction", "completed"):
        raise ValidationError("Task status must be needsAction or completed.")

    try:
        due_rfc3339 = format_task_due_rfc3339(data.get("due_date", ""))
    except TimeFormatError as exc:
        raise ValidationError(str(exc)) from exc

    body: dict[str, Any] = {
        "title": title,
        "notes": raw_notes,
        "status": raw_status,
        "due": due_rfc3339,
    }
    if raw_status == "needsAction":
        body["completed"] = None

    raw_parent = data.get("parent", "")
    if isinstance(raw_parent, str) and raw_parent.strip():
        body["parent"] = validate_task_id(raw_parent, "Parent Task ID")
    return body


def redact_secrets(message: str, secrets_to_mask: Iterable[str | None]) -> str:
    """Mask sensitive token or secret substrings before logging or displaying errors."""
    sanitized = str(message)
    for secret in secrets_to_mask:
        if isinstance(secret, str) and len(secret) >= 6:
            sanitized = sanitized.replace(secret, "[REDACTED]")
    return sanitized
