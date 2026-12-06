"""End-to-end CLI lifecycle test verifying auth, two-way sync, 0600 cache, and logout cleanup."""

import io
import json
import os
import pathlib
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock
import urllib.parse
import urllib.request

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from auth import GoogleOAuthManager  # noqa: E402
from google_calendar import GoogleCalendarClient  # noqa: E402
from google_tasks import GoogleTasksClient  # noqa: E402
from keyring_store import KeyringStore  # noqa: E402
import organizer_cli  # noqa: E402
from sync_engine import SyncEngine  # noqa: E402


def _run_cli_json(argv: list[str], oauth, cal, tasks, engine) -> dict:
    buf = io.StringIO()
    orig_stdout = sys.stdout
    try:
        sys.stdout = buf
        rc = organizer_cli.main(argv, oauth=oauth, calendar_client=cal, tasks_client=tasks, sync_engine=engine)
    finally:
        sys.stdout = orig_stdout
    assert rc == 0
    return json.loads(buf.getvalue())


class TestEndToEndLifecycle(unittest.TestCase):
    def test_cli_open_url_uses_browser_launcher(self) -> None:
        auth_url = "https://accounts.google.com/"
        with mock.patch("organizer_cli.open_browser_url", return_value=True) as opener:
            buf = io.StringIO()
            orig_stdout = sys.stdout
            try:
                sys.stdout = buf
                rc = organizer_cli.main(["open-url", "--url", auth_url])
            finally:
                sys.stdout = orig_stdout

        self.assertEqual(rc, 0)
        self.assertTrue(json.loads(buf.getvalue())["ok"])
        opener.assert_called_once_with(auth_url)

    def test_cli_open_url_rejects_non_https_without_launching_browser(self) -> None:
        with mock.patch("organizer_cli.open_browser_url") as opener:
            buf = io.StringIO()
            orig_stdout = sys.stdout
            try:
                sys.stdout = buf
                rc = organizer_cli.main(["open-url", "--url", "http://example.test/"])
            finally:
                sys.stdout = orig_stdout

        self.assertEqual(rc, 0)
        self.assertFalse(json.loads(buf.getvalue())["ok"])
        opener.assert_not_called()

    def test_full_cli_lifecycle_and_0600_cache_permissions(self) -> None:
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

        def fake_oauth_post(url: str, _form: dict[str, str], _timeout: float):
            if "revoke" in url:
                return 200, {}
            return 200, {
                "access_token": "ya29.e2e_access",
                "refresh_token": "1//e2e_refresh",
                "expires_in": 3600,
                "token_type": "Bearer",
            }

        def fake_browser(auth_url: str) -> None:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
            redirect_uri = qs["redirect_uri"][0]
            state = qs["state"][0]
            cb = f"{redirect_uri}?code=4/e2e_code&state={urllib.parse.quote(state)}"
            threading.Thread(target=lambda: urllib.request.urlopen(cb, timeout=5).read(), daemon=True).start()

        events_db = [
            {
                "id": "ev_init",
                "summary": "Initial Sync Event",
                "updated": "2026-12-05T08:00:00Z",
                "start": {"dateTime": "2026-12-10T09:00:00Z"},
                "end": {"dateTime": "2026-12-10T10:00:00Z"},
            }
        ]
        tasks_db = [
            {
                "id": "task_init",
                "title": "Initial Task",
                "status": "needsAction",
                "due": "2026-12-10T00:00:00.000Z",
            }
        ]

        def fake_cal_http(method: str, url: str, _headers, body, _timeout: float):
            if "/users/me/calendarList" in url:
                return 200, {"items": [{"id": "primary", "summary": "Primary", "primary": True, "selected": True}]}, {}
            if method == "GET" and "/calendars/primary/events" in url:
                return 200, {"items": list(events_db), "nextSyncToken": "tok_e2e_1"}, {}
            if method == "POST" and "/calendars/primary/events" in url:
                created = {"id": "ev_new", "summary": body["summary"], "start": body["start"], "end": body["end"]}
                events_db.append(created)
                return 200, created, {}
            return 404, {}, {}

        def fake_tasks_http(method: str, url: str, _headers, body, _timeout: float):
            if "/users/@me/lists" in url:
                return 200, {"items": [{"id": "list_default", "title": "My Tasks"}]}, {}
            if method == "GET" and "/lists/list_default/tasks" in url:
                return 200, {"items": list(tasks_db)}, {}
            if method == "POST" and "/lists/list_default/tasks" in url:
                created = {"id": "task_new", "title": body["title"], "status": "needsAction"}
                tasks_db.append(created)
                return 200, created, {}
            return 404, {}, {}

        oauth = GoogleOAuthManager(keyring=keyring, http_post=fake_oauth_post, browser_opener=fake_browser, clock=lambda: 5000.0)
        cal = GoogleCalendarClient(oauth=oauth, http_json=fake_cal_http)
        tasks = GoogleTasksClient(oauth=oauth, http_json=fake_tasks_http)

        with tempfile.TemporaryDirectory() as tmpdir:
            engine = SyncEngine(cal, tasks, state_dir=tmpdir, clock=lambda: 5000.0)

            login_result_file = pathlib.Path(tmpdir) / ".login_result.tmp"
            login_res = _run_cli_json(
                [
                    "login",
                    "--client-id",
                    "1234567890-e2e.apps.googleusercontent.com",
                    "--timeout",
                    "5",
                    "--result-file",
                    str(login_result_file),
                ],
                oauth,
                cal,
                tasks,
                engine,
            )
            self.assertTrue(login_res["ok"])
            self.assertTrue(login_res["connected"])
            self.assertEqual(json.loads(login_result_file.read_text(encoding="utf-8")), login_res)
            self.assertEqual(stat.S_IMODE(os.stat(login_result_file).st_mode), 0o600)

            sync_res = _run_cli_json(["sync-full", "--tz", "UTC"], oauth, cal, tasks, engine)
            self.assertTrue(sync_res["ok"])
            self.assertEqual(len(sync_res["events"]), 1)
            self.assertEqual(len(sync_res["tasks"]), 1)

            state_file = pathlib.Path(tmpdir) / "sync_state.json"
            self.assertTrue(state_file.exists())
            mode = stat.S_IMODE(os.stat(state_file).st_mode)
            self.assertEqual(mode, 0o600)

            ev_file = pathlib.Path(tmpdir) / "ev.json"
            ev_file.write_text(json.dumps({"summary": "E2E Event", "start_date": "2026-12-12", "end_date": "2026-12-12", "start_time": "11:00", "end_time": "12:00", "time_zone": "UTC"}), encoding="utf-8")
            ev_create = _run_cli_json(["calendar-create", "--calendar-id", "primary", "--payload-file", str(ev_file), "--tz", "UTC"], oauth, cal, tasks, engine)
            self.assertTrue(ev_create["ok"])
            self.assertFalse(ev_file.exists())

            task_file = pathlib.Path(tmpdir) / "task.json"
            task_file.write_text(json.dumps({"title": "E2E Task"}), encoding="utf-8")
            task_create = _run_cli_json(["tasks-create", "--tasklist-id", "list_default", "--payload-file", str(task_file)], oauth, cal, tasks, engine)
            self.assertTrue(task_create["ok"])
            self.assertFalse(task_file.exists())

            logout_res = _run_cli_json(["logout"], oauth, cal, tasks, engine)
            self.assertTrue(logout_res["ok"])
            self.assertFalse(logout_res["connected"])
            self.assertIsNone(logout_res["active_account"])
            self.assertEqual(logout_res["accounts"], [])
            self.assertFalse(state_file.exists())
            self.assertEqual(vault, {})


if __name__ == "__main__":
    unittest.main()
