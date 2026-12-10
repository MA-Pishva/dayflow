#!/usr/bin/env python3
"""JSON CLI router invoked on demand by Noctalia service.luau."""

import argparse
import json
import os
import pathlib
import sys
import traceback
from typing import Any

from auth import AuthError, AuthRequiredError, GoogleOAuthManager, open_browser_url
from avatar_cache import AvatarCache
from google_calendar import CalendarApiError, GoogleCalendarClient
from google_drive import DriveApiError, GoogleDriveClient
from google_keep import GoogleKeepClient, KeepApiError
from google_tasks import GoogleTasksClient, TasksApiError
from keyring_store import KeyringUnavailableError
from sync_engine import ConflictError, SyncEngine
from time_utils import TimeFormatError
from validators import ValidationError, redact_secrets

_RESULT_FILE = ""


def _emit(payload: dict[str, Any]) -> int:
    output = json.dumps(payload, separators=(",", ":")) + "\n"
    if _RESULT_FILE:
        path = pathlib.Path(_RESULT_FILE)
        temp_path = path.with_name(path.name + ".part")
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            fd = os.open(temp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as result_file:
                result_file.write(output)
            os.chmod(temp_path, 0o600)
            os.replace(temp_path, path)
            os.chmod(path, 0o600)
        except OSError as exc:
            sys.stderr.write(f"Unable to write the private login result file: {exc}\n")
            return 1
    sys.stdout.write(output)
    sys.stdout.flush()
    return 0


def _read_and_unlink_file(file_path: str) -> str:
    path = pathlib.Path(file_path)
    try:
        return path.read_text(encoding="utf-8")
    finally:
        try:
            if path.exists():
                os.unlink(path)
        except OSError:
            pass


def _load_json_payload_file(file_path: str) -> dict[str, Any]:
    raw = _read_and_unlink_file(file_path)
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ValidationError("Invalid JSON payload.") from exc
    if not isinstance(parsed, dict):
        raise ValidationError("Payload must be a JSON object.")
    return parsed


def _resolve_active_email(manager: GoogleOAuthManager) -> str:
    try:
        st = manager.status()
        active = st.get("active_account")
        if isinstance(active, dict) and isinstance(active.get("email"), str):
            return active["email"].strip().lower()
    except Exception:
        pass
    return ""


def main(
    argv: list[str] | None = None,
    oauth: GoogleOAuthManager | None = None,
    calendar_client: GoogleCalendarClient | None = None,
    tasks_client: GoogleTasksClient | None = None,
    sync_engine: SyncEngine | None = None,
    drive_client: GoogleDriveClient | None = None,
    avatar_cache: AvatarCache | None = None,
    keep_client: GoogleKeepClient | None = None,
) -> int:
    parser = argparse.ArgumentParser(prog="organizer_cli", add_help=True)
    parser.add_argument("--state-dir", default="", help="Optional private state directory for sync tokens & cache")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("auth-status", help="Inspect keyring availability and Google connection state")
    sub.add_parser("accounts-list", help="List all signed-in Google accounts")
    sub.add_parser("avatar-sync", help="Download missing local profile avatars for signed-in accounts")

    p_switch = sub.add_parser("account-switch", help="Switch active Google account")
    p_switch.add_argument("--email", required=True, help="Target Google account email")

    p_secret = sub.add_parser("save-client-secret", help="Store OAuth client ID and optional secret into keyring")
    p_secret.add_argument("--client-id", default="", help="Optional Google OAuth Desktop Client ID")
    p_secret.add_argument("--secret-file", default="", help="Ephemeral 0600 file containing secret (deleted after read)")

    p_login = sub.add_parser("login", help="Start Google OAuth 2.0 PKCE login flow")
    p_login.add_argument("--client-id", default="", help="Google OAuth 2.0 Desktop Client ID (optional if already saved)")
    p_login.add_argument("--login-hint", default="", help="Optional email hint for account re-verification")
    p_login.add_argument("--timeout", type=float, default=55.0, help="Callback timeout in seconds")
    p_login.add_argument("--result-file", default="", help=argparse.SUPPRESS)

    p_open_url = sub.add_parser("open-url", help="Open an HTTPS URL in the desktop browser")
    p_open_url.add_argument("--url", required=True, help="HTTPS URL to open")

    p_refresh = sub.add_parser("refresh", help="Ensure a valid access token is cached in keyring")
    p_refresh.add_argument("--client-id", default="", help="Optional Client ID override")
    p_refresh.add_argument("--force", action="store_true", help="Force immediate token refresh")

    p_logout = sub.add_parser("logout", help="Revoke Google OAuth token and clear keyring secrets")
    p_logout.add_argument("--email", default="", help="Optional specific account email to sign out")
    p_logout.add_argument("--all", action="store_true", help="Sign out all accounts")
    p_logout.add_argument("--keep-client", action="store_true", help="Preserve OAuth client credentials in keyring")

    p_sync_full = sub.add_parser("sync-full", help="Run two-way incremental sync across Calendar and Tasks")
    p_sync_full.add_argument("--tz", default="", help="Display IANA timezone")
    p_sync_full.add_argument("--force-full", action="store_true", help="Reset sync tokens and run full window sync")

    sub.add_parser("sync-status", help="Read cached snapshot and sync metadata without network calls")

    sub.add_parser("keep-sync", help="Refresh Google Keep notes")
    p_keep_create = sub.add_parser("keep-create", help="Create a Google Keep text note")
    p_keep_create.add_argument("--payload-file", required=True)
    p_keep_delete = sub.add_parser("keep-delete", help="Delete a Google Keep note")
    p_keep_delete.add_argument("--note-id", required=True)

    p_drive = sub.add_parser("drive-search", help="Search Google Drive files for Calendar attachments")
    p_drive.add_argument("--query", default="", help="Optional filename query")
    p_drive.add_argument("--limit", type=int, default=15, help="Maximum files to return")

    sub.add_parser("calendar-colors", help="Fetch Google Calendar event color palette")

    p_cal_fb = sub.add_parser("calendar-freebusy", help="Check free/busy schedules for self and invited guests")
    p_cal_fb.add_argument("--start-date", required=True)
    p_cal_fb.add_argument("--end-date", required=True)
    p_cal_fb.add_argument("--start-time", default="09:00")
    p_cal_fb.add_argument("--end-time", default="10:00")
    p_cal_fb.add_argument("--all-day", action="store_true")
    p_cal_fb.add_argument("--emails", default="", help="Comma-separated guest emails")
    p_cal_fb.add_argument("--tz", default="", help="Display IANA timezone")

    p_cal_search = sub.add_parser("calendar-search", help="Search Google Calendar events by keyword")
    p_cal_search.add_argument("--query", required=True, help="Search query text")
    p_cal_search.add_argument("--calendar-id", default="", help="Optional single calendar ID filter")
    p_cal_search.add_argument("--tz", default="", help="Display IANA timezone")

    p_cal_sync = sub.add_parser("calendar-sync", help="Fetch calendars and events in a time window")
    p_cal_sync.add_argument("--time-min", default="", help="RFC 3339 lower bound")
    p_cal_sync.add_argument("--time-max", default="", help="RFC 3339 upper bound")
    p_cal_sync.add_argument("--calendar-id", default="", help="Optional single calendar ID filter")
    p_cal_sync.add_argument("--tz", default="", help="Display IANA timezone")

    p_cal_get = sub.add_parser("calendar-get", help="Fetch a single calendar event")
    p_cal_get.add_argument("--calendar-id", required=True)
    p_cal_get.add_argument("--event-id", required=True)
    p_cal_get.add_argument("--tz", default="")

    p_cal_create = sub.add_parser("calendar-create", help="Create a Google Calendar event")
    p_cal_create.add_argument("--calendar-id", required=True)
    p_cal_create.add_argument("--payload-file", required=True)
    p_cal_create.add_argument("--tz", default="")

    p_cal_update = sub.add_parser("calendar-update", help="Update an existing Google Calendar event")
    p_cal_update.add_argument("--calendar-id", required=True)
    p_cal_update.add_argument("--event-id", required=True)
    p_cal_update.add_argument("--payload-file", required=True)
    p_cal_update.add_argument("--tz", default="")
    p_cal_update.add_argument("--base-updated", default="")
    p_cal_update.add_argument("--base-etag", default="")
    p_cal_update.add_argument("--force", action="store_true")

    p_cal_delete = sub.add_parser("calendar-delete", help="Delete a Google Calendar event")
    p_cal_delete.add_argument("--calendar-id", required=True)
    p_cal_delete.add_argument("--event-id", required=True)

    p_tasks_sync = sub.add_parser("tasks-sync", help="Fetch all Google Tasks lists and tasks")
    p_tasks_sync.add_argument("--tasklist-id", default="", help="Optional single tasklist ID filter")

    p_list_create = sub.add_parser("tasklists-create", help="Create a new Google Tasks list")
    p_list_create.add_argument("--title", required=True)

    p_list_update = sub.add_parser("tasklists-update", help="Rename a Google Tasks list")
    p_list_update.add_argument("--tasklist-id", required=True)
    p_list_update.add_argument("--title", required=True)

    p_list_delete = sub.add_parser("tasklists-delete", help="Delete a Google Tasks list")
    p_list_delete.add_argument("--tasklist-id", required=True)

    p_tasks_clear = sub.add_parser("tasks-clear-completed", help="Clear completed tasks from a Google Tasks list")
    p_tasks_clear.add_argument("--tasklist-id", required=True)

    p_tasks_star = sub.add_parser("tasks-star", help="Star or unstar a Google Task in local state")
    p_tasks_star.add_argument("--task-id", required=True)
    p_tasks_star.add_argument("--starred", required=True, choices=["true", "false"])

    p_tasks_create = sub.add_parser("tasks-create", help="Create a task or subtask in Google Tasks")
    p_tasks_create.add_argument("--tasklist-id", required=True)
    p_tasks_create.add_argument("--payload-file", required=True)

    p_tasks_update = sub.add_parser("tasks-update", help="Update an existing Google Task")
    p_tasks_update.add_argument("--tasklist-id", required=True)
    p_tasks_update.add_argument("--task-id", required=True)
    p_tasks_update.add_argument("--payload-file", required=True)
    p_tasks_update.add_argument("--base-updated", default="")
    p_tasks_update.add_argument("--base-etag", default="")
    p_tasks_update.add_argument("--force", action="store_true")

    p_tasks_toggle = sub.add_parser("tasks-toggle", help="Complete or uncomplete a Google Task")
    p_tasks_toggle.add_argument("--tasklist-id", required=True)
    p_tasks_toggle.add_argument("--task-id", required=True)
    p_tasks_toggle.add_argument("--completed", required=True, choices=["true", "false"])

    p_tasks_move = sub.add_parser("tasks-move", help="Move a task within or between Google Tasks lists")
    p_tasks_move.add_argument("--source-list-id", required=True)
    p_tasks_move.add_argument("--target-list-id", required=True)
    p_tasks_move.add_argument("--task-id", required=True)
    p_tasks_move.add_argument("--parent-id", default="")

    p_tasks_delete = sub.add_parser("tasks-delete", help="Delete a Google Task")
    p_tasks_delete.add_argument("--tasklist-id", required=True)
    p_tasks_delete.add_argument("--task-id", required=True)

    args = parser.parse_args(argv)
    global _RESULT_FILE
    _RESULT_FILE = args.result_file if args.command == "login" else ""
    manager = oauth or GoogleOAuthManager()
    cal = calendar_client or GoogleCalendarClient(oauth=manager)
    tasks = tasks_client or GoogleTasksClient(oauth=manager)
    keep = keep_client or GoogleKeepClient(oauth=manager)
    drive = drive_client or GoogleDriveClient(oauth=manager)
    avatars = avatar_cache or AvatarCache(state_dir=args.state_dir or None)
    active_email = _resolve_active_email(manager)
    engine = sync_engine or SyncEngine(
        calendar_client=cal,
        tasks_client=tasks,
        state_dir=args.state_dir or None,
        account_email=active_email,
        keep_client=keep,
    )

    try:
        if args.command == "open-url":
            if not args.url.startswith("https://"):
                return _emit({"ok": False, "error_kind": "validation", "message": "Only HTTPS URLs can be opened."})
            if not open_browser_url(args.url):
                return _emit({"ok": False, "error_kind": "browser", "message": "Could not open a browser."})
            return _emit({"ok": True})
        if args.command in ("auth-status", "accounts-list"):
            st = avatars.attach_avatar_paths(manager.status(), fetch_missing=False)
            return _emit({"ok": True, **st})
        if args.command == "avatar-sync":
            st = avatars.attach_avatar_paths(manager.status(), fetch_missing=True)
            return _emit({"ok": True, **st})
        if args.command == "account-switch":
            st = avatars.attach_avatar_paths(manager.switch_account(args.email), fetch_missing=False)
            switched_email = _resolve_active_email(manager)
            switched_engine = SyncEngine(
                calendar_client=cal,
                tasks_client=tasks,
                state_dir=args.state_dir or None,
                account_email=switched_email,
            )
            cached = switched_engine.load_state()
            return _emit({
                "ok": True,
                **st,
                "time_zone": cached["time_zone"],
                "calendars": cached["calendars"],
                "events": cached["events"],
                "event_colors": cached.get("event_colors", []),
                "tasklists": cached["tasklists"],
                "tasks": cached["tasks"],
                "starred_task_ids": cached.get("starred_task_ids", []),
                "notes": cached.get("notes", []),
                "last_keep_synced_at": cached.get("last_keep_synced_at", 0),
                "keep_error_kind": cached.get("keep_error_kind", ""),
                "keep_error": cached.get("keep_error", ""),
                "last_synced_at": cached["last_synced_at"],
            })
        if args.command == "save-client-secret":
            raw_secret = _read_and_unlink_file(args.secret_file) if args.secret_file else ""
            manager.save_client_secret(raw_secret, raw_client_id=args.client_id)
            st = avatars.attach_avatar_paths(manager.status(), fetch_missing=False)
            return _emit({"ok": True, **st})
        if args.command == "login":
            auth_url_path = str(pathlib.Path(args.state_dir) / ".auth_url.tmp") if args.state_dir else ""
            res = manager.login(raw_client_id=args.client_id, timeout_seconds=args.timeout, login_hint=args.login_hint, auth_url_file=auth_url_path)
            st = avatars.attach_avatar_paths(res, fetch_missing=True)
            return _emit({"ok": True, **st})
        if args.command == "refresh":
            manager.get_valid_access_token(raw_client_id=args.client_id, force_refresh=args.force)
            st = avatars.attach_avatar_paths(manager.status(), fetch_missing=False)
            return _emit({"ok": True, **st})
        if args.command == "logout":
            target_email = args.email.strip().lower() or active_email
            res = manager.logout(email=args.email, all_accounts=args.all, keep_client_config=args.keep_client)
            if args.all:
                engine.clear_all_states()
                avatars.clear_all()
            elif target_email:
                engine.clear_state_for_email(target_email)
                avatars.remove_avatar(target_email)
            else:
                engine.clear_state()
            st = avatars.attach_avatar_paths(res, fetch_missing=False)
            return _emit({"ok": True, **st})
        if args.command == "sync-full":
            res = engine.sync_all(display_tz=args.tz or None, force_full=args.force_full)
            return _emit({"ok": True, **res})
        if args.command == "sync-status":
            st = engine.load_state()
            return _emit({
                "ok": True,
                "time_zone": st["time_zone"],
                "calendars": st["calendars"],
                "events": st["events"],
                "event_colors": st.get("event_colors", []),
                "tasklists": st["tasklists"],
                "tasks": st["tasks"],
                "starred_task_ids": st.get("starred_task_ids", []),
                "notes": st.get("notes", []),
                "last_keep_synced_at": st.get("last_keep_synced_at", 0),
                "keep_error_kind": st.get("keep_error_kind", ""),
                "keep_error": st.get("keep_error", ""),
                "last_synced_at": st["last_synced_at"],
                "consecutive_failures": st["consecutive_failures"],
                "next_retry_at": st["next_retry_at"],
            })
        if args.command == "drive-search":
            files = drive.search_files(query_text=args.query, page_size=args.limit)
            return _emit({"ok": True, "drive_files": files})
        if args.command == "keep-sync":
            return _emit({"ok": True, **engine.sync_keep()})
        if args.command == "keep-create":
            payload = _load_json_payload_file(args.payload_file)
            note = engine.create_note(payload.get("title"), payload.get("content"))
            return _emit({"ok": True, "note": note})
        if args.command == "keep-delete":
            result = engine.delete_note(args.note_id)
            return _emit({"ok": True, **result})
        if args.command == "calendar-colors":
            colors = cal.get_colors()
            return _emit({"ok": True, "event_colors": colors})
        if args.command == "calendar-freebusy":
            email_list = [e.strip() for e in args.emails.split(",") if e.strip()]
            fb = cal.query_free_busy(
                start_date_str=args.start_date,
                end_date_str=args.end_date,
                start_time_str=args.start_time,
                end_time_str=args.end_time,
                is_all_day=args.all_day,
                emails=email_list,
                display_tz=args.tz or None,
            )
            return _emit({"ok": True, "freebusy": fb})
        if args.command == "calendar-search":
            results = cal.search_events(args.query, calendar_id=args.calendar_id, display_tz=args.tz or None)
            return _emit({"ok": True, "search_results": results})
        if args.command == "calendar-sync":
            res = cal.sync_window(
                time_min=args.time_min or None,
                time_max=args.time_max or None,
                calendar_id=args.calendar_id,
                display_tz=args.tz or None,
            )
            return _emit({"ok": True, **res})
        if args.command == "calendar-get":
            ev = cal.get_event(args.calendar_id, args.event_id, display_tz=args.tz or None)
            return _emit({"ok": True, "event": ev})
        if args.command == "calendar-create":
            payload = _load_json_payload_file(args.payload_file)
            ev = cal.create_event(args.calendar_id, payload, display_tz=args.tz or None)
            return _emit({"ok": True, "event": ev})
        if args.command == "calendar-update":
            payload = _load_json_payload_file(args.payload_file)
            ev = engine.update_event_checked(
                args.calendar_id,
                args.event_id,
                payload,
                base_updated=args.base_updated,
                base_etag=args.base_etag,
                force=args.force,
                display_tz=args.tz or None,
            )
            return _emit({"ok": True, "event": ev})
        if args.command == "calendar-delete":
            res = cal.delete_event(args.calendar_id, args.event_id)
            return _emit({"ok": True, **res})
        if args.command == "tasks-sync":
            res = tasks.sync_all(tasklist_id=args.tasklist_id)
            return _emit({"ok": True, **res})
        if args.command == "tasklists-create":
            tl = tasks.create_tasklist(args.title)
            return _emit({"ok": True, "tasklist": tl})
        if args.command == "tasklists-update":
            tl = tasks.update_tasklist(args.tasklist_id, args.title)
            return _emit({"ok": True, "tasklist": tl})
        if args.command == "tasklists-delete":
            res = tasks.delete_tasklist(args.tasklist_id)
            return _emit({"ok": True, **res})
        if args.command == "tasks-clear-completed":
            res = tasks.clear_completed(args.tasklist_id)
            return _emit({"ok": True, **res})
        if args.command == "tasks-star":
            starred_ids = engine.set_task_starred(args.task_id, args.starred == "true")
            return _emit({"ok": True, "starred_task_ids": starred_ids})
        if args.command == "tasks-create":
            payload = _load_json_payload_file(args.payload_file)
            task = tasks.create_task(args.tasklist_id, payload)
            return _emit({"ok": True, "task": task})
        if args.command == "tasks-update":
            payload = _load_json_payload_file(args.payload_file)
            task = engine.update_task_checked(
                args.tasklist_id,
                args.task_id,
                payload,
                base_updated=args.base_updated,
                base_etag=args.base_etag,
                force=args.force,
            )
            return _emit({"ok": True, "task": task})
        if args.command == "tasks-toggle":
            task = tasks.set_completed(args.tasklist_id, args.task_id, args.completed == "true")
            return _emit({"ok": True, "task": task})
        if args.command == "tasks-move":
            task = tasks.move_task(args.source_list_id, args.target_list_id, args.task_id, parent_id=args.parent_id)
            return _emit({"ok": True, "task": task})
        if args.command == "tasks-delete":
            res = tasks.delete_task(args.tasklist_id, args.task_id)
            return _emit({"ok": True, **res})
        return _emit({"ok": False, "error_kind": "validation", "message": "Unknown command."})
    except KeyringUnavailableError as exc:
        return _emit({"ok": False, "error_kind": "keyring_unavailable", "message": str(exc)})
    except AuthRequiredError as exc:
        return _emit({"ok": False, "error_kind": "auth_required", "message": str(exc)})
    except ConflictError as exc:
        return _emit({"ok": False, "error_kind": "conflict", "message": str(exc)})
    except (ValidationError, TimeFormatError) as exc:
        return _emit({"ok": False, "error_kind": "validation", "message": str(exc)})
    except (CalendarApiError, TasksApiError, DriveApiError, KeepApiError) as exc:
        out: dict[str, Any] = {"ok": False, "error_kind": exc.kind, "message": str(exc)}
        if exc.retry_after is not None:
            out["retry_after"] = exc.retry_after
        return _emit(out)
    except AuthError as exc:
        return _emit({"ok": False, "error_kind": "auth_error", "message": str(exc)})
    except Exception as exc:
        tb = traceback.extract_tb(exc.__traceback__)
        loc = f" ({pathlib.Path(tb[-1].filename).name}:{tb[-1].lineno})" if tb else ""
        detail = redact_secrets(str(exc), [])
        return _emit({"ok": False, "error_kind": "internal_error", "message": f"Unexpected helper error: {type(exc).__name__}{loc}: {detail}"})


if __name__ == "__main__":
    raise SystemExit(main())
