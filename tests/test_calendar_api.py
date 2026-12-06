"""Unit tests for Google Calendar API v3 client, Drive attachments, Meet, attendees, freeBusy, and 401 retry."""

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
from google_calendar import CalendarApiError, GoogleCalendarClient  # noqa: E402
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
        "access_token": "ya29.initial_token",
        "refresh_token": "1//refresh_token",
        "expires_at": 999999,
    })

    def fake_post(_url: str, _form: dict[str, str], _timeout: float):
        return 200, {"access_token": "ya29.refreshed_token", "expires_in": 3600, "token_type": "Bearer"}

    return GoogleOAuthManager(keyring=keyring, http_post=fake_post, clock=lambda: 1000.0)


class TestGoogleCalendarClient(unittest.TestCase):
    def test_sync_window_paginates_and_normalizes_events_with_colors_and_reminders(self) -> None:
        oauth = _seeded_oauth()

        def fake_http(_method: str, url: str, headers: dict[str, str], _body, _timeout: float):
            self.assertEqual(headers["Authorization"], "Bearer ya29.initial_token")
            if "/users/me/calendarList" in url:
                if "pageToken=p2" not in url:
                    return 200, {
                        "items": [{"id": "work@group.calendar.google.com", "summary": "Work", "selected": True}],
                        "nextPageToken": "p2",
                    }, {}
                return 200, {
                    "items": [{"id": "primary", "summary": "Personal", "primary": True, "selected": True}],
                }, {}
            if "/calendars/primary/events" in url:
                self.assertIn("maxResults=2500", url)
                return 200, {
                    "items": [
                        {
                            "id": "ev_standup_1",
                            "summary": "Daily Standup",
                            "colorId": "7",
                            "hangoutLink": "https://meet.google.com/abc-defg-hij",
                            "attendees": [{"email": "alice@example.com", "responseStatus": "accepted"}],
                            "attachments": [{"fileId": "f1", "fileUrl": "https://drive.google.com/file/d/f1/view", "title": "Agenda.pdf", "mimeType": "application/pdf"}],
                            "reminders": {"useDefault": False, "overrides": [{"method": "popup", "minutes": 15}]},
                            "recurringEventId": "ev_standup_master",
                            "start": {"dateTime": "2026-12-10T09:00:00Z", "timeZone": "UTC"},
                            "end": {"dateTime": "2026-12-10T09:30:00Z", "timeZone": "UTC"},
                        }
                    ]
                }, {}
            if "/calendars/work%40group.calendar.google.com/events" in url:
                self.assertIn("maxResults=2500", url)
                return 200, {
                    "items": [
                        {
                            "id": "ev_holiday",
                            "summary": "Team Offsite",
                            "start": {"date": "2026-12-10"},
                            "end": {"date": "2026-12-11"},
                        }
                    ]
                }, {}
            return 404, {"error": {"message": "Not found"}}, {}

        client = GoogleCalendarClient(oauth=oauth, http_json=fake_http)
        result = client.sync_window(
            time_min="2026-12-01T00:00:00Z",
            time_max="2026-12-31T23:59:59Z",
            display_tz="Asia/Tehran",
        )
        self.assertEqual(len(result["calendars"]), 2)
        self.assertEqual(result["calendars"][0]["id"], "primary")
        self.assertEqual(len(result["events"]), 2)
        standup = next(e for e in result["events"] if e["id"] == "ev_standup_1")
        self.assertTrue(standup["is_recurring"])
        self.assertTrue(standup["has_meet"])
        self.assertEqual(standup["hangout_link"], "https://meet.google.com/abc-defg-hij")
        self.assertEqual(standup["attendees"][0]["email"], "alice@example.com")
        self.assertEqual(standup["attachments"][0]["title"], "Agenda.pdf")
        self.assertEqual(standup["color_id"], "7")
        self.assertEqual(standup["start_time"], "12:30")

    def test_meet_conference_attachments_and_freebusy_schedule_check(self) -> None:
        oauth = _seeded_oauth()

        def fake_http(method: str, url: str, _headers: dict[str, str], body, _timeout: float):
            if method == "POST" and "/calendars/primary/events" in url:
                self.assertIn("conferenceDataVersion=1", url)
                self.assertIn("supportsAttachments=true", url)
                self.assertEqual(body["conferenceData"]["createRequest"]["conferenceSolutionKey"]["type"], "hangoutsMeet")
                return 200, {
                    "id": "meet_ev_1",
                    "summary": body["summary"],
                    "hangoutLink": "https://meet.google.com/xyz-uvwx-rst",
                    "attendees": body["attendees"],
                    "attachments": body["attachments"],
                    "start": body["start"],
                    "end": body["end"],
                }, {}
            if method == "POST" and url.endswith("/freeBusy"):
                return 200, {
                    "calendars": {
                        "primary": {"busy": []},
                        "alice@example.com": {"busy": [{"start": "2026-12-15T10:00:00Z", "end": "2026-12-15T11:00:00Z"}]},
                        "external@other.org": {"errors": [{"domain": "calendar", "reason": "notFound"}]},
                    }
                }, {}
            return 404, {}, {}

        client = GoogleCalendarClient(oauth=oauth, http_json=fake_http)
        created = client.create_event(
            "primary",
            {
                "summary": "Video Sync",
                "start_date": "2026-12-15",
                "end_date": "2026-12-15",
                "start_time": "13:30",
                "end_time": "14:30",
                "time_zone": "Asia/Tehran",
                "attendees": ["alice@example.com"],
                "attachments": [{"file_url": "https://drive.google.com/file/d/f9/view", "title": "Brief.pdf"}],
                "add_meet": True,
            },
            display_tz="Asia/Tehran",
        )
        self.assertEqual(created["hangout_link"], "https://meet.google.com/xyz-uvwx-rst")
        self.assertEqual(created["attachments"][0]["title"], "Brief.pdf")

        fb = client.query_free_busy(
            start_date_str="2026-12-15",
            end_date_str="2026-12-15",
            start_time_str="13:00",
            end_time_str="15:00",
            emails=["alice@example.com", "external@other.org"],
            display_tz="Asia/Tehran",
        )
        self.assertEqual(len(fb["schedules"]), 3)
        alice = next(s for s in fb["schedules"] if s["id"] == "alice@example.com")
        self.assertEqual(alice["busy_count"], 1)
        self.assertEqual(alice["busy"][0]["start_time"], "13:30")

    def test_colors_birthday_creation_and_search(self) -> None:
        oauth = _seeded_oauth()
        posted_urls: list[str] = []

        def fake_http(method: str, url: str, _headers: dict[str, str], body, _timeout: float):
            if url.endswith("/colors"):
                return 200, {"event": {"1": {"background": "#a4bdfc", "foreground": "#1d1d1d"}}}, {}
            if "/users/me/calendarList" in url:
                return 200, {"items": [{"id": "primary", "summary": "Primary", "primary": True, "selected": True}]}, {}
            if method == "POST" and "/calendars/primary/events" in url:
                posted_urls.append(url)
                return 200, {
                    "id": "bday_1",
                    "summary": body["summary"],
                    "eventType": body["eventType"],
                    "colorId": body.get("colorId", ""),
                    "start": body["start"],
                    "end": body["end"],
                }, {}
            if method == "GET" and "q=Dentist" in url:
                return 200, {
                    "items": [
                        {
                            "id": "ev_dentist",
                            "summary": "Dentist Visit",
                            "start": {"dateTime": "2026-12-20T10:00:00Z"},
                            "end": {"dateTime": "2026-12-20T11:00:00Z"},
                        }
                    ]
                }, {}
            return 404, {}, {}

        client = GoogleCalendarClient(oauth=oauth, http_json=fake_http)
        colors = client.get_colors()
        self.assertEqual(colors[0]["id"], "1")
        self.assertEqual(colors[0]["background"], "#a4bdfc")

        bday = client.create_event(
            "secondary@group.calendar.google.com",
            {"event_type": "birthday", "summary": "Sara", "start_date": "2026-12-22", "color_id": "10"},
            display_tz="UTC",
        )
        self.assertEqual(bday["event_type"], "birthday")
        self.assertEqual(bday["calendar_id"], "primary")
        self.assertEqual(len(posted_urls), 1)

        hits = client.search_events("Dentist", display_tz="UTC")
        self.assertEqual(len(hits), 1)
        self.assertEqual(hits[0]["id"], "ev_dentist")

    def test_create_update_and_delete_event(self) -> None:
        oauth = _seeded_oauth()
        requests_seen: list[tuple[str, str, dict | None]] = []

        def fake_http(method: str, url: str, _headers: dict[str, str], body, _timeout: float):
            requests_seen.append((method, url, body))
            if method == "POST":
                return 200, {
                    "id": "created_123",
                    "summary": body["summary"],
                    "location": body["location"],
                    "recurrence": body.get("recurrence", []),
                    "start": body["start"],
                    "end": body["end"],
                }, {}
            if method == "PATCH":
                return 200, {
                    "id": "created_123",
                    "summary": body["summary"],
                    "start": body["start"],
                    "end": body["end"],
                }, {}
            if method == "DELETE":
                return 204, {}, {}
            return 400, {}, {}

        client = GoogleCalendarClient(oauth=oauth, http_json=fake_http)
        created = client.create_event(
            "primary",
            {
                "summary": "Sprint Planning",
                "location": "Main Lab",
                "start_date": "2026-12-15",
                "end_date": "2026-12-15",
                "start_time": "10:00",
                "end_time": "11:00",
                "time_zone": "Asia/Tehran",
                "recurrence": "WEEKLY",
            },
            display_tz="Asia/Tehran",
        )
        self.assertEqual(created["id"], "created_123")
        self.assertEqual(created["recurrence"], ["RRULE:FREQ=WEEKLY"])

        updated = client.update_event(
            "primary",
            "created_123",
            {
                "summary": "Sprint Planning (Updated)",
                "start_date": "2026-12-15",
                "end_date": "2026-12-15",
                "start_time": "11:00",
                "end_time": "12:00",
                "time_zone": "Asia/Tehran",
            },
            display_tz="Asia/Tehran",
        )
        self.assertEqual(updated["summary"], "Sprint Planning (Updated)")
        self.assertEqual(requests_seen[1][0], "PATCH")

        deleted = client.delete_event("primary", "created_123")
        self.assertTrue(deleted["deleted"])
        self.assertEqual(requests_seen[2][0], "DELETE")

    def test_retries_once_on_401_and_classifies_429_rate_limit(self) -> None:
        oauth = _seeded_oauth()
        auth_headers: list[str] = []

        def fake_http(_method: str, _url: str, headers: dict[str, str], _body, _timeout: float):
            auth_headers.append(headers["Authorization"])
            if len(auth_headers) == 1:
                return 401, {"error": {"message": "Invalid Credentials"}}, {}
            if len(auth_headers) == 2:
                return 200, {"items": []}, {}
            return 429, {"error": {"message": "Rate Limit Exceeded with ya29.refreshed_token"}}, {"retry-after": "12"}

        client = GoogleCalendarClient(oauth=oauth, http_json=fake_http)
        cals = client.list_calendars()
        self.assertEqual(cals, [])
        self.assertEqual(auth_headers, ["Bearer ya29.initial_token", "Bearer ya29.refreshed_token"])

        with self.assertRaises(CalendarApiError) as ctx:
            client.list_calendars()
        self.assertEqual(ctx.exception.kind, "rate_limit")
        self.assertEqual(ctx.exception.retry_after, 12)
        self.assertNotIn("ya29.refreshed_token", str(ctx.exception))

    def test_cli_calendar_create_reads_and_deletes_payload_file(self) -> None:
        oauth = _seeded_oauth()

        def fake_http(method: str, _url: str, _headers: dict[str, str], body, _timeout: float):
            self.assertEqual(method, "POST")
            return 200, {
                "id": "ev_cli_1",
                "summary": body["summary"],
                "start": body["start"],
                "end": body["end"],
            }, {}

        cal = GoogleCalendarClient(oauth=oauth, http_json=fake_http)
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", delete=False) as tmp:
            json.dump(
                {
                    "summary": "CLI Meeting",
                    "start_date": "2026-12-20",
                    "end_date": "2026-12-20",
                    "start_time": "14:00",
                    "end_time": "15:00",
                    "time_zone": "Asia/Tehran",
                },
                tmp,
            )
            tmp_path = pathlib.Path(tmp.name)

        buf = io.StringIO()
        orig_stdout = sys.stdout
        try:
            sys.stdout = buf
            rc = organizer_cli.main(
                ["calendar-create", "--calendar-id", "primary", "--payload-file", str(tmp_path), "--tz", "Asia/Tehran"],
                oauth=oauth,
                calendar_client=cal,
            )
        finally:
            sys.stdout = orig_stdout

        self.assertEqual(rc, 0)
        self.assertFalse(tmp_path.exists())
        out = json.loads(buf.getvalue())
        self.assertTrue(out["ok"])
        self.assertEqual(out["event"]["id"], "ev_cli_1")


if __name__ == "__main__":
    unittest.main()
