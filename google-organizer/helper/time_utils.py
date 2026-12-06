"""RFC 3339 date/time parsing, IANA timezone conversions, and Calendar/Tasks window helpers."""

from datetime import date, datetime, time, timedelta, timezone
import os
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


class TimeFormatError(ValueError):
    """Raised when a date, time, RFC 3339 timestamp, or IANA timezone is invalid."""


def local_timezone_name() -> str:
    """Detect the active system IANA timezone name on Linux/CachyOS."""
    tz_env = os.environ.get("TZ", "").strip()
    if tz_env and not tz_env.startswith(":"):
        try:
            ZoneInfo(tz_env)
            return tz_env
        except ZoneInfoNotFoundError:
            pass

    try:
        resolved = os.path.realpath("/etc/localtime")
        marker = "zoneinfo/"
        if marker in resolved:
            candidate = resolved.split(marker, 1)[1]
            ZoneInfo(candidate)
            return candidate
    except (OSError, ZoneInfoNotFoundError):
        pass

    local_tz = datetime.now().astimezone().tzinfo
    key = getattr(local_tz, "key", None)
    if isinstance(key, str) and key:
        return key
    return "UTC"


def validate_timezone(tz_name: Any) -> str:
    """Validate an IANA timezone string (e.g. Europe/Berlin, UTC) and return it normalized."""
    if not isinstance(tz_name, str) or not tz_name.strip():
        raise TimeFormatError("Timezone must be a non-empty IANA timezone name.")
    cleaned = tz_name.strip()
    try:
        ZoneInfo(cleaned)
    except ZoneInfoNotFoundError as exc:
        raise TimeFormatError(f"Unknown IANA timezone: {cleaned}") from exc
    return cleaned


def parse_iso_date(raw_date: Any) -> date:
    """Parse a strict YYYY-MM-DD calendar date string."""
    if not isinstance(raw_date, str) or len(raw_date.strip()) != 10:
        raise TimeFormatError("Date must be formatted as YYYY-MM-DD.")
    try:
        return date.fromisoformat(raw_date.strip())
    except ValueError as exc:
        raise TimeFormatError(f"Invalid calendar date: {raw_date}") from exc


def parse_hhmm_time(raw_time: Any) -> time:
    """Parse a 24-hour HH:MM (or HH:MM:SS) time string."""
    if not isinstance(raw_time, str) or not raw_time.strip():
        raise TimeFormatError("Time must be formatted as HH:MM.")
    parts = raw_time.strip().split(":")
    if len(parts) not in (2, 3):
        raise TimeFormatError("Time must be formatted as HH:MM.")
    try:
        hour = int(parts[0])
        minute = int(parts[1])
        second = int(parts[2]) if len(parts) == 3 else 0
        return time(hour=hour, minute=minute, second=second)
    except ValueError as exc:
        raise TimeFormatError(f"Invalid time value: {raw_time}") from exc


def parse_rfc3339(raw_timestamp: str) -> datetime:
    """Parse an RFC 3339 timestamp string into a timezone-aware datetime."""
    if not isinstance(raw_timestamp, str) or not raw_timestamp.strip():
        raise TimeFormatError("Timestamp must be a non-empty RFC 3339 string.")
    normalized = raw_timestamp.strip()
    if normalized.endswith("Z") or normalized.endswith("z"):
        normalized = normalized[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise TimeFormatError(f"Invalid RFC 3339 timestamp: {raw_timestamp}") from exc
    if dt.tzinfo is None:
        raise TimeFormatError("RFC 3339 timestamp must include a timezone offset.")
    return dt


def format_rfc3339(dt: datetime, tz_name: str | None = None) -> str:
    """Format a datetime as an RFC 3339 string in the specified IANA timezone."""
    if tz_name is not None:
        zone = ZoneInfo(validate_timezone(tz_name))
        aware = dt.replace(tzinfo=zone) if dt.tzinfo is None else dt.astimezone(zone)
    else:
        if dt.tzinfo is None:
            raise TimeFormatError("Naive datetime requires an explicit tz_name.")
        aware = dt
    return aware.isoformat(timespec="seconds")


def format_task_due_rfc3339(raw_due_date: Any) -> str | None:
    """Convert an optional YYYY-MM-DD task due date to Google Tasks API v1 UTC midnight RFC 3339."""
    if raw_due_date is None:
        return None
    if not isinstance(raw_due_date, str):
        raise TimeFormatError("Task due date must be a string in YYYY-MM-DD format.")
    cleaned = raw_due_date.strip()
    if not cleaned:
        return None
    parsed = parse_iso_date(cleaned)
    return f"{parsed.isoformat()}T00:00:00.000Z"


def parse_task_due_date(raw_due_timestamp: Any) -> str:
    """Extract the YYYY-MM-DD due date string from a Google Tasks API v1 RFC 3339 due field."""
    if not isinstance(raw_due_timestamp, str) or not raw_due_timestamp.strip():
        return ""
    cleaned = raw_due_timestamp.strip()
    if len(cleaned) >= 10:
        try:
            return parse_iso_date(cleaned[:10]).isoformat()
        except TimeFormatError:
            pass
    dt = parse_rfc3339(cleaned)
    return dt.date().isoformat()


def build_google_event_times(
    is_all_day: bool,
    start_date_str: str,
    end_date_str: str,
    start_time_str: str = "09:00",
    end_time_str: str = "10:00",
    tz_name: str | None = None,
) -> tuple[dict[str, str], dict[str, str]]:
    """Build Google Calendar API start/end objects and validate chronological ordering."""
    start_d = parse_iso_date(start_date_str)
    end_d = parse_iso_date(end_date_str)

    if is_all_day:
        if end_d <= start_d:
            raise TimeFormatError("All-day event end date must be after start date.")
        return {"date": start_d.isoformat()}, {"date": end_d.isoformat()}

    resolved_tz = validate_timezone(tz_name or local_timezone_name())
    zone = ZoneInfo(resolved_tz)
    start_t = parse_hhmm_time(start_time_str)
    end_t = parse_hhmm_time(end_time_str)
    start_dt = datetime.combine(start_d, start_t, tzinfo=zone)
    end_dt = datetime.combine(end_d, end_t, tzinfo=zone)
    if end_dt <= start_dt:
        raise TimeFormatError("Event end date/time must be after start date/time.")
    return (
        {"dateTime": start_dt.isoformat(timespec="seconds"), "timeZone": resolved_tz},
        {"dateTime": end_dt.isoformat(timespec="seconds"), "timeZone": resolved_tz},
    )


def normalize_event_window(
    start_obj: dict[str, Any],
    end_obj: dict[str, Any],
    display_tz: str | None = None,
) -> dict[str, Any]:
    """Convert a Google Calendar event start/end payload into normalized local display fields."""
    target_tz_name = validate_timezone(display_tz or local_timezone_name())
    target_zone = ZoneInfo(target_tz_name)

    if isinstance(start_obj.get("date"), str):
        start_d = parse_iso_date(start_obj["date"])
        raw_end = end_obj.get("date") if isinstance(end_obj.get("date"), str) else (start_d + timedelta(days=1)).isoformat()
        end_d = parse_iso_date(raw_end)
        inclusive_end = end_d - timedelta(days=1) if end_d > start_d else start_d
        sort_utc = datetime.combine(start_d, time.min, tzinfo=timezone.utc).isoformat()
        return {
            "is_all_day": True,
            "start_date": start_d.isoformat(),
            "end_date": end_d.isoformat(),
            "inclusive_end_date": inclusive_end.isoformat(),
            "start_time": "",
            "end_time": "",
            "time_zone": target_tz_name,
            "sort_key": sort_utc,
        }

    raw_start_dt = start_obj.get("dateTime")
    if not isinstance(raw_start_dt, str):
        raise TimeFormatError("Event start object missing date or dateTime.")
    start_dt = parse_rfc3339(raw_start_dt).astimezone(target_zone)

    raw_end_dt = end_obj.get("dateTime")
    if isinstance(raw_end_dt, str):
        end_dt = parse_rfc3339(raw_end_dt).astimezone(target_zone)
    else:
        end_dt = start_dt + timedelta(hours=1)

    event_tz = start_obj.get("timeZone") if isinstance(start_obj.get("timeZone"), str) else target_tz_name
    return {
        "is_all_day": False,
        "start_date": start_dt.date().isoformat(),
        "end_date": end_dt.date().isoformat(),
        "inclusive_end_date": end_dt.date().isoformat(),
        "start_time": start_dt.strftime("%H:%M"),
        "end_time": end_dt.strftime("%H:%M"),
        "time_zone": event_tz,
        "sort_key": start_dt.astimezone(timezone.utc).isoformat(),
    }
