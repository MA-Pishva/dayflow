"""Unit tests for two-way incremental sync, 410 Gone recovery, conflict detection, starred tasks, and backoff."""

import pathlib
import stat
import subprocess
import sys
import tempfile
import unittest

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from auth import GoogleOAuthManager  # noqa: E402
from google_calendar import CalendarApiError, GoogleCalendarClient  # noqa: E402
from google_tasks import GoogleTasksClient  # noqa: E402
from keyring_store import KeyringStore  # noqa: E402
from google_keep import KeepApiError  # noqa: E402
from sync_engine import ConflictError, SyncEngine, compute_backoff_seconds  # noqa: E402


def _seeded_oauth() -> GoogleOAuthManager:
    vault: dict[str, str] = {}

    def runner(args, **kwargs):
        if args[0] == "dbus-send":
            return subprocess.CompletedProcess(args, 0, stdout="   boolean true\n", stderr="")
        action = args[1]
        account = args[-1]
        if action == "store":
            vault[account] = kwargs.get("input", "")
            return subprocess.CompletedProcess(args, 0, stdout="", stderr="")
        if action == "lookup":
            if account in vault:
                return subprocess.CompletedProcess(args, 0, stdout=vault[account] + "\n", stderr="")
            return subprocess.CompletedProcess(args, 1, stdout="", stderr="")
        if action == "clear":
            vault.pop(account, None)
            return subprocess.CompletedProcess(args, 0, stdout="", stderr="")
        return subprocess.CompletedProcess(args, 1, stdout="", stderr="")

    keyring = KeyringStore(runner=runner, which=lambda cmd: f"/usr/bin/{cmd}")
    keyring.save_token_bundle({
        "client_id": "1234567890-test.apps.googleusercontent.com",
        "access_token": "ya29.sync_token",
        "refresh_token": "1//refresh_sync",
        "expires_at": 999999,
    })
    return GoogleOAuthManager(keyring=keyring, clock=lambda: 1000.0)


class TestSyncEngine(unittest.TestCase):
    def test_keep_access_denial_preserves_cached_notes_and_does_not_fail_primary_sync(self) -> None:
        class FakeCalendar:
            def list_calendars(self):
                return []

            def get_colors(self):
                return []

        class FakeTasks:
            def list_tasklists(self):
                return []

        class DeniedKeep:
            def list_notes(self):
                raise KeepApiError("Workspace access required.", kind="keep_access_required", status_code=403)

        with tempfile.TemporaryDirectory() as tmpdir:
            engine = SyncEngine(
                FakeCalendar(),
                FakeTasks(),
                state_dir=tmpdir,
                clock=lambda: 4000.0,
                account_email="workspace@example.com",
                keep_client=DeniedKeep(),
            )
            state = engine.load_state()
            state["notes"] = [{"id": "cached_note", "title": "Keep this copy"}]
            engine.save_state(state)

            result = engine.sync_all(display_tz="UTC")
            persisted = engine.load_state()

            self.assertEqual(result["notes"], state["notes"])
            self.assertEqual(result["keep_error_kind"], "keep_access_required")
            self.assertIn("Workspace access required", result["keep_error"])
            self.assertEqual(persisted["notes"], state["notes"])
            self.assertEqual(persisted["keep_error_kind"], "keep_access_required")
            state_path = pathlib.Path(tmpdir) / engine._state_file().name
            self.assertEqual(stat.S_IMODE(state_path.stat().st_mode), 0o600)

    def test_force_full_sync_discovers_task_missing_from_incremental_delta(self) -> None:
        remote_tasks: list[dict[str, str]] = []

        class FakeCalendar:
            def list_calendars(self):
                return []

            def get_colors(self):
                return []

        class FakeTasks:
            def list_tasklists(self):
                return [{"id": "list_1", "title": "My Tasks"}]

            def list_tasks_delta(self, tasklist_id: str, updated_min: str = "", tasklist_title: str = ""):
                if updated_min:
                    return [], []
                return [
                    {
                        "id": task["id"],
                        "tasklist_id": tasklist_id,
                        "tasklist_title": tasklist_title,
                        "title": task["title"],
                        "due_date": "",
                        "completed": False,
                        "status": "needsAction",
                        "parent": "",
                        "position": "",
                    }
                    for task in remote_tasks
                ], []

        with tempfile.TemporaryDirectory() as tmpdir:
            engine = SyncEngine(FakeCalendar(), FakeTasks(), state_dir=tmpdir)
            first = engine.sync_all(display_tz="UTC")
            self.assertEqual(first["tasks"], [])

            remote_tasks.append({"id": "task_from_phone", "title": "Added on phone"})
            incremental = engine.sync_all(display_tz="UTC")
            self.assertEqual(incremental["tasks"], [])

            refreshed = engine.sync_all(display_tz="UTC", force_full=True)
            self.assertEqual([task["id"] for task in refreshed["tasks"]], ["task_from_phone"])

    def test_incremental_sync_merges_updates_deletions_and_recovers_from_410(self) -> None:
        oauth = _seeded_oauth()
        sync_pass = 1

        def fake_cal_http(_method: str, url: str, _headers, _body, _timeout: float):
            if "/users/me/calendarList" in url:
                return 200, {"items": [{"id": "primary", "summary": "Primary", "primary": True, "selected": True}]}, {}
            if "/calendars/primary/events" in url:
                if sync_pass == 1:
                    return 200, {
                        "nextSyncToken": "sync_tok_v1",
                        "items": [
                            {
                                "id": "ev_1",
                                "summary": "Morning Standup",
                                "updated": "2026-12-05T08:00:00Z",
                                "start": {"dateTime": "2026-12-10T09:00:00Z"},
                                "end": {"dateTime": "2026-12-10T09:30:00Z"},
                            },
                            {
                                "id": "ev_2",
                                "summary": "Dentist",
                                "updated": "2026-12-05T08:05:00Z",
                                "start": {"dateTime": "2026-12-11T14:00:00Z"},
                                "end": {"dateTime": "2026-12-11T15:00:00Z"},
                            },
                        ],
                    }, {}
                if sync_pass == 2:
                    self.assertIn("syncToken=sync_tok_v1", url)
                    return 200, {
                        "nextSyncToken": "sync_tok_v2",
                        "items": [
                            {
                                "id": "ev_1",
                                "summary": "Morning Standup (Moved)",
                                "updated": "2026-12-05T09:00:00Z",
                                "start": {"dateTime": "2026-12-10T10:00:00Z"},
                                "end": {"dateTime": "2026-12-10T10:30:00Z"},
                            },
                            {"id": "ev_2", "status": "cancelled"},
                        ],
                    }, {}
                if "syncToken=sync_tok_v2" in url:
                    return 410, {"error": {"message": "Sync token is no longer valid"}}, {}
                return 200, {
                    "nextSyncToken": "sync_tok_v3",
                    "items": [
                        {
                            "id": "ev_1",
                            "summary": "Morning Standup (Fresh)",
                            "start": {"dateTime": "2026-12-10T10:00:00Z"},
                            "end": {"dateTime": "2026-12-10T10:30:00Z"},
                        }
                    ],
                }, {}
            return 404, {}, {}

        def fake_tasks_http(_method: str, url: str, _headers, _body, _timeout: float):
            if "/users/@me/lists" in url:
                return 200, {"items": [{"id": "list_1", "title": "My Tasks"}]}, {}
            if "/lists/list_1/tasks" in url:
                if sync_pass == 1:
                    return 200, {
                        "items": [
                            {"id": "t_1", "title": "Buy coffee", "status": "needsAction", "updated": "2026-12-05T08:00:00Z"},
                            {"id": "t_2", "title": "Old item", "status": "needsAction", "updated": "2026-12-05T08:01:00Z"},
                        ]
                    }, {}
                return 200, {
                    "items": [
                        {"id": "t_1", "title": "Buy coffee", "status": "completed", "updated": "2026-12-05T09:10:00Z"},
                        {"id": "t_2", "deleted": True},
                    ]
                }, {}
            return 404, {}, {}

        cal = GoogleCalendarClient(oauth=oauth, http_json=fake_cal_http)
        tasks = GoogleTasksClient(oauth=oauth, http_json=fake_tasks_http)

        with tempfile.TemporaryDirectory() as tmpdir:
            engine = SyncEngine(cal, tasks, state_dir=tmpdir, clock=lambda: 2000.0)

            res1 = engine.sync_all(display_tz="UTC")
            self.assertFalse(res1["incremental"])
            self.assertEqual(len(res1["events"]), 2)
            self.assertEqual(len(res1["tasks"]), 2)

            stars = engine.set_task_starred("t_1", True)
            self.assertEqual(stars, ["t_1"])
            engine.set_task_starred("t_2", True)

            sync_pass = 2
            res2 = engine.sync_all(display_tz="UTC")
            self.assertTrue(res2["incremental"])
            self.assertEqual([e["id"] for e in res2["events"]], ["ev_1"])
            self.assertEqual(res2["events"][0]["summary"], "Morning Standup (Moved)")
            self.assertEqual([t["id"] for t in res2["tasks"]], ["t_1"])
            self.assertTrue(res2["tasks"][0]["completed"])
            self.assertEqual(res2["starred_task_ids"], ["t_1"])

            sync_pass = 3
            res3 = engine.sync_all(display_tz="UTC")
            self.assertEqual(res3["events"][0]["summary"], "Morning Standup (Fresh)")

    def test_conflict_detection_blocks_stale_update_until_forced(self) -> None:
        oauth = _seeded_oauth()

        def fake_cal_http(method: str, _url: str, _headers, body, _timeout: float):
            if method == "GET":
                return 200, {
                    "id": "ev_1",
                    "summary": "Edited on Android",
                    "updated": "2026-12-05T10:00:00Z",
                    "etag": "\"v2\"",
                    "start": {"dateTime": "2026-12-10T09:00:00Z"},
                    "end": {"dateTime": "2026-12-10T10:00:00Z"},
                }, {}
            return 200, {
                "id": "ev_1",
                "summary": body["summary"],
                "start": body["start"],
                "end": body["end"],
            }, {}

        def fake_tasks_http(method: str, _url: str, _headers, body, _timeout: float):
            if method == "GET":
                return 200, {
                    "id": "t_1",
                    "title": "Edited on Phone",
                    "status": "needsAction",
                    "updated": "2026-12-05T10:05:00Z",
                }, {}
            return 200, {"id": "t_1", "title": body["title"], "status": "needsAction"}, {}

        cal = GoogleCalendarClient(oauth=oauth, http_json=fake_cal_http)
        tasks = GoogleTasksClient(oauth=oauth, http_json=fake_tasks_http)
        engine = SyncEngine(cal, tasks)

        ev_payload = {
            "summary": "Edited on Desktop",
            "start_date": "2026-12-10",
            "end_date": "2026-12-10",
            "start_time": "09:00",
            "end_time": "10:00",
            "time_zone": "UTC",
        }
        with self.assertRaises(ConflictError):
            engine.update_event_checked("primary", "ev_1", ev_payload, base_updated="2026-12-05T08:00:00Z")

        forced_ev = engine.update_event_checked("primary", "ev_1", ev_payload, base_updated="2026-12-05T08:00:00Z", force=True)
        self.assertEqual(forced_ev["summary"], "Edited on Desktop")

        with self.assertRaises(ConflictError):
            engine.update_task_checked("list_1", "t_1", {"title": "Desktop Task"}, base_updated="2026-12-05T08:00:00Z")

        forced_task = engine.update_task_checked("list_1", "t_1", {"title": "Desktop Task"}, base_updated="2026-12-05T08:00:00Z", force=True)
        self.assertEqual(forced_task["title"], "Desktop Task")

    def test_network_outage_records_backoff_and_preserves_cached_snapshot(self) -> None:
        oauth = _seeded_oauth()
        offline = False

        def fake_cal_http(_method: str, url: str, _headers, _body, _timeout: float):
            if offline:
                raise CalendarApiError("Network unreachable", kind="network")
            if "/users/me/calendarList" in url:
                return 200, {"items": [{"id": "primary", "summary": "Primary", "primary": True, "selected": True}]}, {}
            return 200, {"items": []}, {}

        def fake_tasks_http(_method: str, url: str, _headers, _body, _timeout: float):
            if "/users/@me/lists" in url:
                return 200, {"items": []}, {}
            return 200, {"items": []}, {}

        cal = GoogleCalendarClient(oauth=oauth, http_json=fake_cal_http)
        tasks = GoogleTasksClient(oauth=oauth, http_json=fake_tasks_http)

        with tempfile.TemporaryDirectory() as tmpdir:
            engine = SyncEngine(cal, tasks, state_dir=tmpdir, clock=lambda: 3000.0, jitter_fn=lambda _a, _b: 0.0)
            engine.sync_all(display_tz="UTC")

            offline = True
            with self.assertRaises(CalendarApiError) as ctx:
                engine.sync_all(display_tz="UTC")
            self.assertEqual(ctx.exception.kind, "network")
            self.assertEqual(ctx.exception.retry_after, 5)

            persisted = engine.load_state()
            self.assertEqual(persisted["consecutive_failures"], 1)
            self.assertEqual(persisted["last_error_kind"], "network")
            self.assertEqual(len(persisted["calendars"]), 1)

        self.assertEqual(compute_backoff_seconds(3, jitter_fn=lambda _a, _b: 0.0), 20)
        self.assertEqual(compute_backoff_seconds(1, retry_after=45), 45)

    def test_per_account_sync_state_isolation(self) -> None:
        oauth = _seeded_oauth()

        def fake_cal_http(_method: str, url: str, _headers, _body, _timeout: float):
            if "/users/me/calendarList" in url:
                return 200, {"items": [{"id": "primary", "summary": "Primary", "primary": True, "selected": True}]}, {}
            return 200, {"items": []}, {}

        def fake_tasks_http(_method: str, url: str, _headers, _body, _timeout: float):
            if "/users/@me/lists" in url:
                return 200, {"items": [{"id": "l1", "title": "Tasks"}]}, {}
            return 200, {"items": [{"id": "t_alice", "title": "Alice Task", "status": "needsAction"}]}, {}

        cal = GoogleCalendarClient(oauth=oauth, http_json=fake_cal_http)
        tasks = GoogleTasksClient(oauth=oauth, http_json=fake_tasks_http)

        with tempfile.TemporaryDirectory() as tmpdir:
            eng_alice = SyncEngine(cal, tasks, state_dir=tmpdir, account_email="alice@gmail.com")
            eng_bob = SyncEngine(cal, tasks, state_dir=tmpdir, account_email="bob@gmail.com")

            eng_alice.sync_all(display_tz="UTC")
            eng_alice.set_task_starred("t_alice", True)

            self.assertEqual(len(eng_alice.load_state()["tasks"]), 1)
            self.assertEqual(eng_alice.load_state()["starred_task_ids"], ["t_alice"])
            self.assertEqual(eng_bob.load_state()["tasks"], [])
            self.assertEqual(eng_bob.load_state()["starred_task_ids"], [])

            alice_state = eng_alice.load_state()
            alice_state["notes"] = [{"id": "alice_note", "title": "Private note"}]
            eng_alice.save_state(alice_state)
            self.assertEqual(eng_alice.load_state()["notes"], alice_state["notes"])
            self.assertEqual(eng_bob.load_state()["notes"], [])

            eng_alice.clear_state()
            self.assertEqual(eng_alice.load_state()["tasks"], [])


if __name__ == "__main__":
    unittest.main()
