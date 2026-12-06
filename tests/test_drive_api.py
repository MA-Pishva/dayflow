"""Unit tests for Google Drive API v3 file search and organizer_cli drive-search."""

import io
import json
import pathlib
import subprocess
import sys
import unittest
import urllib.parse

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from auth import GoogleOAuthManager  # noqa: E402
from google_drive import DriveApiError, GoogleDriveClient  # noqa: E402
from keyring_store import KeyringStore  # noqa: E402
import organizer_cli  # noqa: E402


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
        "access_token": "ya29.drive_token",
        "refresh_token": "1//refresh_drive",
        "expires_at": 999999,
        "scope": "https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/tasks https://www.googleapis.com/auth/drive.readonly",
    })
    return GoogleOAuthManager(keyring=keyring, clock=lambda: 1000.0)


class TestGoogleDriveClient(unittest.TestCase):
    def test_search_files_escapes_query_and_normalizes_links(self) -> None:
        oauth = _seeded_oauth()
        seen_queries: list[dict[str, list[str]]] = []

        def fake_http(_method: str, url: str, headers: dict[str, str], _body, _timeout: float):
            self.assertEqual(headers["Authorization"], "Bearer ya29.drive_token")
            parsed = urllib.parse.urlparse(url)
            seen_queries.append(urllib.parse.parse_qs(parsed.query))
            return 200, {
                "files": [
                    {
                        "id": "file_123",
                        "name": "Q4 Roadmap.pdf",
                        "mimeType": "application/pdf",
                        "webViewLink": "https://drive.google.com/file/d/file_123/view",
                        "modifiedTime": "2026-12-05T10:00:00Z",
                    },
                    {
                        "id": "file_456",
                        "name": "Meeting Notes",
                        "mimeType": "application/vnd.google-apps.document",
                    },
                ]
            }, {}

        client = GoogleDriveClient(oauth=oauth, http_json=fake_http)
        files = client.search_files("Team\x27s Q4", page_size=10)
        self.assertEqual(len(files), 2)
        self.assertEqual(files[0]["file_id"], "file_123")
        self.assertEqual(files[0]["file_url"], "https://drive.google.com/file/d/file_123/view")
        self.assertEqual(files[1]["file_url"], "https://drive.google.com/open?id=file_456")
        self.assertIn("trashed = false and name contains", seen_queries[0]["q"][0])

    def test_cli_drive_search_and_403_handling(self) -> None:
        oauth = _seeded_oauth()
        self.assertTrue(oauth.status()["has_drive_scope"])

        def fake_ok(_method: str, _url: str, _headers, _body, _timeout: float):
            return 200, {"files": [{"id": "f1", "name": "Spec.docx", "webViewLink": "https://drive.google.com/file/d/f1/view"}]}, {}

        drive = GoogleDriveClient(oauth=oauth, http_json=fake_ok)
        buf = io.StringIO()
        orig_stdout = sys.stdout
        try:
            sys.stdout = buf
            rc = organizer_cli.main(["drive-search", "--query", "Spec"], oauth=oauth, drive_client=drive)
        finally:
            sys.stdout = orig_stdout
        self.assertEqual(rc, 0)
        payload = json.loads(buf.getvalue())
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["drive_files"][0]["title"], "Spec.docx")

        def fake_forbidden(_method: str, _url: str, _headers, _body, _timeout: float):
            return 403, {"error": {"message": "Insufficient Permission"}}, {}

        drive_err = GoogleDriveClient(oauth=oauth, http_json=fake_forbidden)
        with self.assertRaises(DriveApiError) as ctx:
            drive_err.search_files("Spec")
        self.assertEqual(ctx.exception.kind, "forbidden")


if __name__ == "__main__":
    unittest.main()
