"""Two-way synchronization engine with per-account state isolation, conflict detection, and backoff."""

from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
import pathlib
import random
import time
from typing import Any, Callable

from google_calendar import CalendarApiError, DEFAULT_EVENT_COLORS, GoogleCalendarClient
from google_keep import GoogleKeepClient, KeepApiError
from google_tasks import GoogleTasksClient, TasksApiError
from time_utils import local_timezone_name, validate_timezone
from validators import validate_task_id

SYNC_STATE_SCHEMA = 1
STATE_FILENAME = "sync_state.json"
BASE_BACKOFF_SECONDS = 5
MAX_BACKOFF_SECONDS = 300


class ConflictError(RuntimeError):
    """Raised when a remote item changed since the user opened it for editing."""

    def __init__(self, message: str, remote_item: dict[str, Any] | None = None) -> None:
        super().__init__(message)
        self.remote_item = remote_item


def state_filename_for_account(account_email: str = "") -> str:
    """Return an isolated sync state filename for named accounts or default sync_state.json."""
    cleaned = account_email.strip().lower()
    if not cleaned or cleaned == "default@google.local":
        return STATE_FILENAME
    digest = hashlib.sha256(cleaned.encode("utf-8")).hexdigest()[:16]
    return f"sync_state_{digest}.json"


def compute_backoff_seconds(
    consecutive_failures: int,
    retry_after: int | None = None,
    jitter_fn: Callable[[float, float], float] = random.uniform,
) -> int:
    """Calculate bounded exponential backoff with jitter (honoring server Retry-After)."""
    if retry_after is not None and retry_after > 0:
        return min(MAX_BACKOFF_SECONDS, max(1, int(retry_after)))
    exponent = max(0, min(6, int(consecutive_failures) - 1))
    base = min(MAX_BACKOFF_SECONDS, BASE_BACKOFF_SECONDS * (2 ** exponent))
    jitter = jitter_fn(0.0, max(1.0, base * 0.25))
    return min(MAX_BACKOFF_SECONDS, max(1, int(round(base + jitter))))


class SyncEngine:
    """Coordinates incremental Calendar/Tasks sync, per-account cache isolation, and conflict checks."""

    def __init__(
        self,
        calendar_client: GoogleCalendarClient,
        tasks_client: GoogleTasksClient,
        state_dir: str | pathlib.Path | None = None,
        clock: Callable[[], float] = time.time,
        jitter_fn: Callable[[float, float], float] = random.uniform,
        account_email: str = "",
        keep_client: GoogleKeepClient | None = None,
    ) -> None:
        self._cal = calendar_client
        self._tasks = tasks_client
        self._keep = keep_client
        self._state_dir = pathlib.Path(state_dir) if state_dir else None
        self._clock = clock
        self._jitter = jitter_fn
        self._account_email = account_email.strip().lower()

    def _state_file(self, account_email: str | None = None) -> pathlib.Path | None:
        if self._state_dir is None:
            return None
        target = self._account_email if account_email is None else account_email.strip().lower()
        return self._state_dir / state_filename_for_account(target)

    def _empty_state(self) -> dict[str, Any]:
        return {
            "schema": SYNC_STATE_SCHEMA,
            "account_email": self._account_email,
            "time_zone": local_timezone_name(),
            "calendars": [],
            "events": [],
            "event_colors": [dict(c) for c in DEFAULT_EVENT_COLORS],
            "calendar_sync_tokens": {},
            "tasklists": [],
            "tasks": [],
            "starred_task_ids": [],
            "notes": [],
            "last_keep_synced_at": 0,
            "keep_error_kind": "",
            "keep_error": "",
            "tasks_updated_min": {},
            "last_synced_at": 0,
            "consecutive_failures": 0,
            "next_retry_at": 0,
            "last_error_kind": "",
            "last_error": "",
        }

    def load_state(self) -> dict[str, Any]:
        """Load persisted sync tokens and cached items for the active account."""
        path = self._state_file()
        if path is None or not path.exists():
            return self._empty_state()
        try:
            raw = path.read_text(encoding="utf-8")
            parsed = json.loads(raw)
        except (OSError, json.JSONDecodeError):
            return self._empty_state()
        if not isinstance(parsed, dict) or parsed.get("schema") != SYNC_STATE_SCHEMA:
            return self._empty_state()
        base = self._empty_state()
        base.update(parsed)
        return base

    def save_state(self, state: dict[str, Any]) -> None:
        """Atomically persist sync state and cached snapshot with 0600 permissions."""
        path = self._state_file()
        if path is None:
            return
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = path.with_suffix(".json.tmp")
        encoded = json.dumps(state, separators=(",", ":"))
        tmp_path.write_text(encoded, encoding="utf-8")
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, path)
        os.chmod(path, 0o600)

    def clear_state(self) -> None:
        """Delete cached sync state for the active account."""
        path = self._state_file()
        if path is not None and path.exists():
            try:
                os.unlink(path)
            except OSError:
                pass

    def clear_state_for_email(self, email: str) -> None:
        """Delete cached sync state for a specific account email."""
        path = self._state_file(email)
        if path is not None and path.exists():
            try:
                os.unlink(path)
            except OSError:
                pass

    def clear_all_states(self) -> None:
        """Delete all sync_state*.json cache files in state_dir."""
        if self._state_dir is None or not self._state_dir.exists():
            return
        for candidate in self._state_dir.glob("sync_state*.json"):
            try:
                os.unlink(candidate)
            except OSError:
                pass

    def set_task_starred(self, task_id: str, starred: bool) -> list[str]:
        """Toggle local starred state for a Google Task ID and persist in account state."""
        tid = validate_task_id(task_id)
        state = self.load_state()
        current = [str(x) for x in state.get("starred_task_ids", []) if isinstance(x, str)]
        if starred:
            if tid not in current:
                current.append(tid)
        else:
            current = [x for x in current if x != tid]
        state["starred_task_ids"] = current
        self.save_state(state)
        return current

    def _merge_events(
        self,
        existing: list[dict[str, Any]],
        calendar_id: str,
        upserted: list[dict[str, Any]],
        cancelled_ids: list[str],
        replace_calendar: bool,
    ) -> list[dict[str, Any]]:
        cancelled_set = set(cancelled_ids)
        upserted_map = {ev["id"]: ev for ev in upserted}
        kept: list[dict[str, Any]] = []
        for ev in existing:
            if ev.get("calendar_id") != calendar_id:
                kept.append(ev)
                continue
            if replace_calendar:
                continue
            eid = ev.get("id")
            if eid in cancelled_set or eid in upserted_map:
                continue
            kept.append(ev)
        kept.extend(upserted)
        kept.sort(key=lambda e: (e.get("sort_key", ""), str(e.get("summary", "")).lower()))
        return kept

    def _merge_tasks(
        self,
        existing: list[dict[str, Any]],
        tasklist_id: str,
        upserted: list[dict[str, Any]],
        deleted_ids: list[str],
        replace_list: bool,
    ) -> list[dict[str, Any]]:
        deleted_set = set(deleted_ids)
        upserted_map = {t["id"]: t for t in upserted}
        kept: list[dict[str, Any]] = []
        for t in existing:
            if t.get("tasklist_id") != tasklist_id:
                kept.append(t)
                continue
            if replace_list:
                continue
            tid = t.get("id")
            if tid in deleted_set or tid in upserted_map:
                continue
            kept.append(t)
        kept.extend(upserted)
        kept.sort(key=lambda item: (item.get("position", ""), str(item.get("title", "")).lower()))
        return kept

    def _refresh_keep_notes(self, state: dict[str, Any]) -> tuple[list[dict[str, Any]], str, str, bool]:
        cached_notes = state.get("notes") if isinstance(state.get("notes"), list) else []
        if self._keep is None:
            return cached_notes, str(state.get("keep_error_kind") or ""), str(state.get("keep_error") or ""), False
        try:
            return self._keep.list_notes(), "", "", True
        except KeepApiError as exc:
            return cached_notes, exc.kind, str(exc), False

    def sync_all(self, display_tz: str | None = None, force_full: bool = False) -> dict[str, Any]:
        """Run incremental two-way delta sync for Google Calendar and Google Tasks."""
        tz_name = validate_timezone(display_tz or local_timezone_name())
        state = self.load_state()
        now_ts = int(self._clock())
        now_utc = datetime.now(timezone.utc)
        time_min = (now_utc - timedelta(days=35)).isoformat(timespec="seconds")
        time_max = (now_utc + timedelta(days=95)).isoformat(timespec="seconds")

        try:
            calendars = self._cal.list_calendars()
            event_colors = state.get("event_colors") or [dict(c) for c in DEFAULT_EVENT_COLORS]
            if force_full or not state.get("event_colors"):
                try:
                    event_colors = self._cal.get_colors()
                except CalendarApiError:
                    pass

            selected_ids = [c["id"] for c in calendars if c.get("selected", True)]
            if not selected_ids and calendars:
                selected_ids = [calendars[0]["id"]]
            selected_set = set(selected_ids)

            events = [ev for ev in state.get("events", []) if ev.get("calendar_id") in selected_set]
            cal_tokens: dict[str, str] = {} if force_full else dict(state.get("calendar_sync_tokens") or {})
            cal_tokens = {cid: tok for cid, tok in cal_tokens.items() if cid in selected_set}
            cal_summary_map = {c["id"]: c["summary"] for c in calendars}
            incremental_cals = 0

            for cid in selected_ids:
                summary = cal_summary_map.get(cid, cid)
                existing_token = cal_tokens.get(cid, "")
                if existing_token:
                    try:
                        upserted, cancelled, next_tok = self._cal.list_events_delta(
                            calendar_id=cid,
                            sync_token=existing_token,
                            calendar_summary=summary,
                            display_tz=tz_name,
                        )
                        events = self._merge_events(events, cid, upserted, cancelled, replace_calendar=False)
                        if next_tok:
                            cal_tokens[cid] = next_tok
                        incremental_cals += 1
                        continue
                    except CalendarApiError as exc:
                        if exc.status_code != 410:
                            raise
                        cal_tokens.pop(cid, None)

                upserted, cancelled, next_tok = self._cal.list_events_delta(
                    calendar_id=cid,
                    time_min=time_min,
                    time_max=time_max,
                    sync_token="",
                    calendar_summary=summary,
                    display_tz=tz_name,
                )
                events = self._merge_events(events, cid, upserted, cancelled, replace_calendar=True)
                if next_tok:
                    cal_tokens[cid] = next_tok

            tasklists = self._tasks.list_tasklists()
            list_ids = [tl["id"] for tl in tasklists]
            list_set = set(list_ids)
            tasks = [t for t in state.get("tasks", []) if t.get("tasklist_id") in list_set]
            task_watermarks: dict[str, str] = {} if force_full else dict(state.get("tasks_updated_min") or {})
            task_watermarks = {lid: wm for lid, wm in task_watermarks.items() if lid in list_set}
            list_title_map = {tl["id"]: tl["title"] for tl in tasklists}
            incremental_lists = 0
            sync_watermark = now_utc.isoformat(timespec="milliseconds").replace("+00:00", "Z")

            for lid in list_ids:
                title = list_title_map.get(lid, lid)
                wm = task_watermarks.get(lid, "")
                upserted_tasks, deleted_tasks = self._tasks.list_tasks_delta(
                    tasklist_id=lid,
                    updated_min=wm,
                    tasklist_title=title,
                )
                if wm:
                    incremental_lists += 1
                tasks = self._merge_tasks(tasks, lid, upserted_tasks, deleted_tasks, replace_list=(not wm))
                max_updated = max([t.get("updated", "") for t in upserted_tasks if t.get("updated")] + [wm, sync_watermark])
                task_watermarks[lid] = max_updated

            notes, keep_error_kind, keep_error, keep_synced = self._refresh_keep_notes(state)
            active_task_ids = {t["id"] for t in tasks if isinstance(t.get("id"), str)}
            starred_ids = [tid for tid in state.get("starred_task_ids", []) if tid in active_task_ids]

            next_state = {
                "schema": SYNC_STATE_SCHEMA,
                "account_email": self._account_email,
                "time_zone": tz_name,
                "calendars": calendars,
                "events": events,
                "event_colors": event_colors,
                "calendar_sync_tokens": cal_tokens,
                "tasklists": tasklists,
                "tasks": tasks,
                "starred_task_ids": starred_ids,
                "notes": notes,
                "last_keep_synced_at": now_ts if keep_synced else int(state.get("last_keep_synced_at") or 0),
                "keep_error_kind": keep_error_kind,
                "keep_error": keep_error,
                "tasks_updated_min": task_watermarks,
                "last_synced_at": now_ts,
                "consecutive_failures": 0,
                "next_retry_at": 0,
                "last_error_kind": "",
                "last_error": "",
            }
            self.save_state(next_state)
            return {
                "account_email": self._account_email,
                "time_zone": tz_name,
                "calendars": calendars,
                "events": events,
                "event_colors": event_colors,
                "tasklists": tasklists,
                "tasks": tasks,
                "starred_task_ids": starred_ids,
                "notes": notes,
                "last_keep_synced_at": next_state["last_keep_synced_at"],
                "keep_error_kind": keep_error_kind,
                "keep_error": keep_error,
                "last_synced_at": now_ts,
                "incremental": (incremental_cals > 0 or incremental_lists > 0),
            }
        except (CalendarApiError, TasksApiError) as exc:
            failures = int(state.get("consecutive_failures") or 0) + 1
            backoff = compute_backoff_seconds(failures, retry_after=exc.retry_after, jitter_fn=self._jitter)
            state["consecutive_failures"] = failures
            state["next_retry_at"] = now_ts + backoff
            state["last_error_kind"] = exc.kind
            state["last_error"] = str(exc)
            self.save_state(state)
            exc.retry_after = backoff
            raise

    def sync_keep(self) -> dict[str, Any]:
        """Refresh notes independently while retaining cached notes on Keep API errors."""
        state = self.load_state()
        notes, error_kind, error, synced = self._refresh_keep_notes(state)
        state["notes"] = notes
        state["keep_error_kind"] = error_kind
        state["keep_error"] = error
        if synced:
            state["last_keep_synced_at"] = int(self._clock())
        self.save_state(state)
        return {
            "notes": notes,
            "last_keep_synced_at": state.get("last_keep_synced_at", 0),
            "keep_error_kind": error_kind,
            "keep_error": error,
        }

    def create_note(self, title: Any, content: Any) -> dict[str, Any]:
        """Create a Keep note and patch the account's cached snapshot immediately."""
        if self._keep is None:
            raise KeepApiError("Google Keep client is unavailable.", kind="internal_error")
        note = self._keep.create_note(title, content)
        state = self.load_state()
        notes = [item for item in state.get("notes", []) if item.get("id") != note["id"]]
        notes.append(note)
        state["notes"] = notes
        state["keep_error_kind"] = ""
        state["keep_error"] = ""
        state["last_keep_synced_at"] = int(self._clock())
        self.save_state(state)
        return note

    def delete_note(self, note_id: Any) -> dict[str, Any]:
        """Delete a Keep note and remove it from the account's cached snapshot."""
        if self._keep is None:
            raise KeepApiError("Google Keep client is unavailable.", kind="internal_error")
        result = self._keep.delete_note(note_id)
        deleted_id = result["note_id"]
        state = self.load_state()
        state["notes"] = [
            note for note in state.get("notes", [])
            if note.get("id") != deleted_id and note.get("name") != f"notes/{deleted_id}"
        ]
        state["keep_error_kind"] = ""
        state["keep_error"] = ""
        state["last_keep_synced_at"] = int(self._clock())
        self.save_state(state)
        return result

    def update_event_checked(
        self,
        calendar_id: str,
        event_id: str,
        event_data: dict[str, Any],
        base_updated: str = "",
        base_etag: str = "",
        force: bool = False,
        display_tz: str | None = None,
    ) -> dict[str, Any]:
        """Verify remote event version before PATCH unless force=True."""
        if not force and (base_updated.strip() or base_etag.strip()):
            try:
                remote = self._cal.get_event(calendar_id, event_id, display_tz=display_tz)
            except CalendarApiError as exc:
                if exc.kind == "not_found":
                    raise ConflictError("This event was deleted remotely on another device.") from exc
                raise
            remote_updated = str(remote.get("updated") or "")
            remote_etag = str(remote.get("etag") or "")
            updated_changed = bool(base_updated.strip() and remote_updated and remote_updated != base_updated.strip())
            etag_changed = bool(base_etag.strip() and remote_etag and remote_etag != base_etag.strip())
            if updated_changed or etag_changed:
                raise ConflictError(
                    "This event changed remotely since your last sync. Click Save again to overwrite, or Cancel.",
                    remote_item=remote,
                )
        return self._cal.update_event(calendar_id, event_id, event_data, display_tz=display_tz)

    def update_task_checked(
        self,
        tasklist_id: str,
        task_id: str,
        task_data: dict[str, Any],
        base_updated: str = "",
        base_etag: str = "",
        force: bool = False,
    ) -> dict[str, Any]:
        """Verify remote task version before PATCH unless force=True."""
        if not force and (base_updated.strip() or base_etag.strip()):
            try:
                remote = self._tasks.get_task(tasklist_id, task_id)
            except TasksApiError as exc:
                if exc.kind == "not_found":
                    raise ConflictError("This task was deleted remotely on another device.") from exc
                raise
            remote_updated = str(remote.get("updated") or "")
            remote_etag = str(remote.get("etag") or "")
            updated_changed = bool(base_updated.strip() and remote_updated and remote_updated != base_updated.strip())
            etag_changed = bool(base_etag.strip() and remote_etag and remote_etag != base_etag.strip())
            if updated_changed or etag_changed:
                raise ConflictError(
                    "This task changed remotely since your last sync. Click Save again to overwrite, or Cancel.",
                    remote_item=remote,
                )
        return self._tasks.update_task(tasklist_id, task_id, task_data)
