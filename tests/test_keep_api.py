"""Unit tests for the supported Google Keep notes API operations and CLI."""

import io
import json
import pathlib
import sys
import tempfile
import unittest
from unittest import mock
from urllib.parse import parse_qs, urlparse

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from google_keep import GoogleKeepClient, KeepApiError  # noqa: E402
from validators import ValidationError  # noqa: E402
import organizer_cli  # noqa: E402


class FakeOAuth:
    def get_valid_access_token(self, force_refresh: bool = False) -> str:
        return "ya29.keep_test_token"


class TestGoogleKeepClient(unittest.TestCase):
    def test_list_notes_paginates_and_normalizes_text_and_checklists(self) -> None:
        seen_urls: list[str] = []

        def fake_http(method, url, _headers, _body, _timeout):
            self.assertEqual(method, "GET")
            seen_urls.append(url)
            if "pageToken" not in url:
                return 200, {
                    "notes": [{
                        "name": "notes/note_text",
                        "title": "Project",
                        "body": {"text": {"text": "Next steps"}},
                        "updateTime": "2026-12-10T10:00:00Z",
                    }],
                    "nextPageToken": "next_page",
                }, {}
            return 200, {
                "notes": [
                    {
                        "name": "notes/note_list",
                        "title": "Shopping",
                        "body": {"list": {"listItems": [
                            {"text": {"text": "Tea"}, "checked": False},
                            {"text": {"text": "Coffee"}, "checked": True},
                        ]}},
                    },
                    {"name": "notes/trashed", "trashed": True},
                ]
            }, {}

        notes = GoogleKeepClient(FakeOAuth(), http_json=fake_http).list_notes()

        self.assertEqual([note["id"] for note in notes], ["note_text", "note_list"])
        self.assertEqual(notes[0]["content"], "Next steps")
        self.assertEqual(notes[1]["content"], "[ ] Tea\n[x] Coffee")
        self.assertEqual(parse_qs(urlparse(seen_urls[0]).query), {"pageSize": ["100"]})
        self.assertEqual(parse_qs(urlparse(seen_urls[1]).query)["pageToken"], ["next_page"])

    def test_list_notes_fails_instead_of_silently_truncating_at_page_limit(self) -> None:
        requests = []

        def fake_http(_method, url, _headers, _body, _timeout):
            requests.append(url)
            return 200, {"notes": [], "nextPageToken": f"page_{len(requests)}"}, {}

        with self.assertRaises(KeepApiError) as caught:
            GoogleKeepClient(FakeOAuth(), http_json=fake_http).list_notes()

        self.assertEqual(caught.exception.kind, "pagination_limit")
        self.assertEqual(len(requests), 25)

    def test_create_note_sends_text_section_and_validates_input(self) -> None:
        requests = []

        def fake_http(method, url, _headers, body, _timeout):
            requests.append((method, url, body))
            return 200, {
                "name": "notes/new_note",
                "title": body["title"],
                "body": body["body"],
            }, {}

        client = GoogleKeepClient(FakeOAuth(), http_json=fake_http)
        note = client.create_note("Draft", "Line one\nLine two")

        self.assertEqual(note["id"], "new_note")
        self.assertEqual(note["content"], "Line one\nLine two")
        self.assertEqual(requests[0][0], "POST")
        self.assertEqual(requests[0][2], {"title": "Draft", "body": {"text": {"text": "Line one\nLine two"}}})
        with self.assertRaises(ValidationError):
            client.create_note("", "content")
        self.assertEqual(len(requests), 1)

    def test_delete_note_validates_and_encodes_resource_name(self) -> None:
        requests = []

        def fake_http(method, url, _headers, _body, _timeout):
            requests.append((method, url))
            return 204, {}, {}

        client = GoogleKeepClient(FakeOAuth(), http_json=fake_http)
        self.assertEqual(client.delete_note("notes/note_1"), {"deleted": True, "note_id": "note_1"})
        self.assertEqual(requests[0], ("DELETE", "https://keep.googleapis.com/v1/notes/note_1"))
        with self.assertRaises(ValidationError):
            client.delete_note("../../other")
        self.assertEqual(len(requests), 1)

    def test_403_has_workspace_guidance_and_does_not_leak_access_token(self) -> None:
        def denied_http(_method, _url, _headers, _body, _timeout):
            return 403, {"error": {"message": "Denied ya29.keep_test_token"}}, {}

        with self.assertRaises(KeepApiError) as caught:
            GoogleKeepClient(FakeOAuth(), http_json=denied_http).list_notes()

        self.assertEqual(caught.exception.kind, "keep_access_required")
        self.assertIn("Google Workspace", str(caught.exception))
        self.assertNotIn("ya29.keep_test_token", str(caught.exception))


class TestKeepCliCommands(unittest.TestCase):
    def test_cli_wires_keep_sync_create_and_delete(self) -> None:
        class FakeEngine:
            def sync_keep(self):
                return {"notes": [{"id": "n1"}], "keep_error_kind": "", "keep_error": ""}

            def create_note(self, title, content):
                return {"id": "created", "title": title, "content": content}

            def delete_note(self, note_id):
                return {"deleted": True, "note_id": note_id}

        def invoke(argv):
            output = io.StringIO()
            with mock.patch("sys.stdout", output):
                code = organizer_cli.main(argv, sync_engine=FakeEngine())
            self.assertEqual(code, 0)
            return json.loads(output.getvalue())

        self.assertEqual(invoke(["keep-sync"])["notes"], [{"id": "n1"}])

        with tempfile.TemporaryDirectory() as tmpdir:
            payload_path = pathlib.Path(tmpdir) / "note.json"
            payload_path.write_text(json.dumps({"title": "Draft", "content": "Body"}), encoding="utf-8")
            created = invoke(["keep-create", "--payload-file", str(payload_path)])
            self.assertEqual(created["note"]["id"], "created")
            self.assertFalse(payload_path.exists())

        deleted = invoke(["keep-delete", "--note-id", "n1"])
        self.assertEqual(deleted["note_id"], "n1")


if __name__ == "__main__":
    unittest.main()
