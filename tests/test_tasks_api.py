"""Unit tests for Google Tasks API v1 client, tasklists CRUD, clear completed, subtasks, and moves."""

import io
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from auth import GoogleOAuthManager  # noqa: E402
from google_tasks import GoogleTasksClient, TasksApiError  # noqa: E402
from keyring_store import KeyringStore  # noqa: E402
import organizer_cli  # noqa: E402
from validators import ValidationError  # noqa: E402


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
        "access_token": "ya29.tasks_token",
        "refresh_token": "1//refresh_tasks",
        "expires_at": 999999,
    })

    def fake_post(_url: str, _form: dict[str, str], _timeout: float):
        return 200, {"access_token": "ya29.refreshed_tasks", "expires_in": 3600, "token_type": "Bearer"}

    return GoogleOAuthManager(keyring=keyring, http_post=fake_post, clock=lambda: 1000.0)


class TestGoogleTasksClient(unittest.TestCase):
    def test_sync_all_paginates_lists_and_tasks_with_subtasks_and_links(self) -> None:
        oauth = _seeded_oauth()

        def fake_http(_method: str, url: str, headers: dict[str, str], _body, _timeout: float):
            self.assertEqual(headers["Authorization"], "Bearer ya29.tasks_token")
            if "/users/@me/lists" in url:
                return 200, {
                    "items": [
                        {"id": "list_personal", "title": "Personal"},
                        {"id": "list_work", "title": "Work"},
                    ]
                }, {}
            if "/lists/list_personal/tasks" in url:
                return 200, {
                    "items": [
                        {
                            "id": "t_parent",
                            "title": "Submit thesis draft",
                            "notes": "Chapter 4",
                            "status": "needsAction",
                            "due": "2026-12-15T00:00:00.000Z",
                            "links": [{"type": "document", "description": "Thesis Doc", "link": "https://docs.google.com/document/d/abc"}],
                            "position": "00000000000000000001",
                        },
                        {
                            "id": "t_sub",
                            "title": "Export figures",
                            "status": "completed",
                            "parent": "t_parent",
                            "position": "00000000000000000002",
                        },
                    ]
                }, {}
            if "/lists/list_work/tasks" in url:
                return 200, {"items": []}, {}
            return 404, {}, {}

        client = GoogleTasksClient(oauth=oauth, http_json=fake_http)
        res = client.sync_all()
        self.assertEqual(len(res["tasklists"]), 2)
        self.assertEqual(len(res["tasks"]), 2)
        parent = next(t for t in res["tasks"] if t["id"] == "t_parent")
        self.assertEqual(parent["links"][0]["url"], "https://docs.google.com/document/d/abc")
        sub = next(t for t in res["tasks"] if t["id"] == "t_sub")
        self.assertEqual(sub["parent"], "t_parent")
        self.assertTrue(sub["completed"])

    def test_tasklists_crud_and_clear_completed(self) -> None:
        oauth = _seeded_oauth()
        calls: list[tuple[str, str]] = []

        def fake_http(method: str, url: str, _headers, body, _timeout: float):
            calls.append((method, url))
            if method == "POST" and url.endswith("/users/@me/lists"):
                return 200, {"id": "list_study", "title": body["title"]}, {}
            if method == "PATCH" and url.endswith("/users/@me/lists/list_study"):
                return 200, {"id": "list_study", "title": body["title"]}, {}
            if method == "POST" and url.endswith("/lists/list_study/clear"):
                return 204, {}, {}
            if method == "DELETE" and url.endswith("/users/@me/lists/list_study"):
                return 204, {}, {}
            return 400, {}, {}

        client = GoogleTasksClient(oauth=oauth, http_json=fake_http)
        created = client.create_tasklist("University")
        self.assertEqual(created["id"], "list_study")

        renamed = client.update_tasklist("list_study", "University 2026")
        self.assertEqual(renamed["title"], "University 2026")

        cleared = client.clear_completed("list_study")
        self.assertTrue(cleared["cleared"])

        deleted = client.delete_tasklist("list_study")
        self.assertTrue(deleted["deleted"])
        with self.assertRaises(ValidationError):
            client.delete_tasklist("@default")

    def test_create_subtask_passes_parent_query_and_rejects_grandchild(self) -> None:
        oauth = _seeded_oauth()
        seen_urls: list[str] = []

        def fake_http(method: str, url: str, _headers: dict[str, str], body, _timeout: float):
            seen_urls.append(f"{method} {url}")
            if method == "GET" and url.endswith("/tasks/t_parent"):
                return 200, {"id": "t_parent", "title": "Parent"}, {}
            if method == "GET" and url.endswith("/tasks/t_child"):
                return 200, {"id": "t_child", "title": "Child", "parent": "t_parent"}, {}
            if method == "POST":
                return 200, {
                    "id": "t_new_sub",
                    "title": body["title"],
                    "status": "needsAction",
                    "parent": "t_parent",
                }, {}
            return 400, {}, {}

        client = GoogleTasksClient(oauth=oauth, http_json=fake_http)
        created = client.create_task("list_personal", {"title": "Subtask 1", "parent": "t_parent"})
        self.assertEqual(created["parent"], "t_parent")
        self.assertTrue(any("parent=t_parent" in u for u in seen_urls if u.startswith("POST")))

        with self.assertRaises(ValidationError):
            client.create_task("list_personal", {"title": "Nested", "parent": "t_child"})

    def test_toggle_completion_and_cross_list_move(self) -> None:
        oauth = _seeded_oauth()
        ops: list[tuple[str, str]] = []

        def fake_http(method: str, url: str, _headers: dict[str, str], body, _timeout: float):
            ops.append((method, url))
            if method == "PATCH":
                return 200, {
                    "id": "t_1",
                    "title": "Buy milk",
                    "status": body["status"],
                }, {}
            if method == "GET" and "/lists/list_a/tasks/t_1" in url:
                return 200, {
                    "id": "t_1",
                    "title": "Buy milk",
                    "notes": "2 liters",
                    "status": "needsAction",
                    "due": "2026-12-12T00:00:00.000Z",
                }, {}
            if method == "POST" and "/lists/list_b/tasks" in url:
                return 200, {
                    "id": "t_1_moved",
                    "title": body["title"],
                    "notes": body["notes"],
                    "status": body["status"],
                    "due": body["due"],
                }, {}
            if method == "DELETE" and "/lists/list_a/tasks/t_1" in url:
                return 204, {}, {}
            return 400, {}, {}

        client = GoogleTasksClient(oauth=oauth, http_json=fake_http)
        reopened = client.set_completed("list_a", "t_1", False)
        self.assertFalse(reopened["completed"])

        moved = client.move_task("list_a", "list_b", "t_1")
        self.assertEqual(moved["id"], "t_1_moved")
        self.assertEqual(moved["tasklist_id"], "list_b")
        self.assertEqual([m for m, _ in ops[-3:]], ["GET", "POST", "DELETE"])

    def test_cli_tasks_create_and_error_redaction(self) -> None:
        oauth = _seeded_oauth()

        def fake_http(method: str, _url: str, _headers: dict[str, str], body, _timeout: float):
            if method == "POST":
                return 200, {"id": "t_cli", "title": body["title"], "status": "needsAction"}, {}
            return 429, {"error": {"message": "Quota exceeded for ya29.tasks_token"}}, {"retry-after": "9"}

        tasks = GoogleTasksClient(oauth=oauth, http_json=fake_http)
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", delete=False) as tmp:
            json.dump({"title": "CLI Task", "due_date": "2026-12-22"}, tmp)
            tmp_path = pathlib.Path(tmp.name)

        buf = io.StringIO()
        orig_stdout = sys.stdout
        try:
            sys.stdout = buf
            rc = organizer_cli.main(
                ["tasks-create", "--tasklist-id", "@default", "--payload-file", str(tmp_path)],
                oauth=oauth,
                tasks_client=tasks,
            )
        finally:
            sys.stdout = orig_stdout

        self.assertEqual(rc, 0)
        self.assertFalse(tmp_path.exists())
        out = json.loads(buf.getvalue())
        self.assertTrue(out["ok"])
        self.assertEqual(out["task"]["id"], "t_cli")

        with self.assertRaises(TasksApiError) as ctx:
            tasks.list_tasklists()
        self.assertEqual(ctx.exception.kind, "rate_limit")
        self.assertNotIn("ya29.tasks_token", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
