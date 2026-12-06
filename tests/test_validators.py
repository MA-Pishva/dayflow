"""Unit tests for input validation, CSRF state checks, Calendar/Tasks schemas, and redaction."""

import pathlib
import sys
import unittest

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from validators import (  # noqa: E402
    ValidationError,
    redact_secrets,
    validate_attachments,
    validate_attendees,
    validate_calendar_id,
    validate_client_id,
    validate_client_secret,
    validate_color_id,
    validate_event_input,
    validate_reminders,
    validate_rrule,
    validate_task_id,
    validate_task_input,
    validate_tasklist_id,
    validate_token_payload,
    verify_oauth_state,
)


class TestValidators(unittest.TestCase):
    def test_validate_client_id_accepts_valid_google_id(self) -> None:
        cid = "  1234567890-abcdefg.apps.googleusercontent.com  "
        self.assertEqual(validate_client_id(cid), "1234567890-abcdefg.apps.googleusercontent.com")

    def test_validate_client_id_rejects_empty_or_whitespace(self) -> None:
        with self.assertRaises(ValidationError):
            validate_client_id("   ")
        with self.assertRaises(ValidationError):
            validate_client_id("bad id with spaces")

    def test_validate_client_secret_allows_empty_and_valid_secret(self) -> None:
        self.assertEqual(validate_client_secret(""), "")
        self.assertEqual(validate_client_secret("  GOCSPX-exampleSecret123  "), "GOCSPX-exampleSecret123")
        with self.assertRaises(ValidationError):
            validate_client_secret("short")

    def test_verify_oauth_state_blocks_mismatch(self) -> None:
        expected = "a1b2c3d4e5f6g7h8i9j0"
        verify_oauth_state(expected, expected)
        with self.assertRaises(ValidationError):
            verify_oauth_state(expected, "wrong-state-value-123")
        with self.assertRaises(ValidationError):
            verify_oauth_state(expected, None)

    def test_validate_token_payload(self) -> None:
        cleaned = validate_token_payload({
            "access_token": "ya29.mock_access",
            "expires_in": 3599,
            "token_type": "Bearer",
            "refresh_token": "1//mock_refresh",
        })
        self.assertEqual(cleaned["access_token"], "ya29.mock_access")
        self.assertEqual(cleaned["refresh_token"], "1//mock_refresh")
        with self.assertRaises(ValidationError):
            validate_token_payload({"access_token": "", "expires_in": 3600})

    def test_validate_calendar_id(self) -> None:
        self.assertEqual(validate_calendar_id("primary"), "primary")
        self.assertEqual(validate_calendar_id("team_123@group.calendar.google.com"), "team_123@group.calendar.google.com")
        self.assertEqual(validate_calendar_id("en.iranian#holiday@group.v.calendar.google.com"), "en.iranian#holiday@group.v.calendar.google.com")
        with self.assertRaises(ValidationError):
            validate_calendar_id("../etc/passwd")

    def test_validate_attachments(self) -> None:
        atts = validate_attachments([
            {"file_url": "https://drive.google.com/file/d/abc/view", "title": "Slides.pdf", "mime_type": "application/pdf"},
            {"file_url": "https://drive.google.com/file/d/abc/view", "title": "Duplicate"},
        ])
        self.assertEqual(atts, [{"fileUrl": "https://drive.google.com/file/d/abc/view", "title": "Slides.pdf", "mimeType": "application/pdf"}])
        with self.assertRaises(ValidationError):
            validate_attachments([{"file_url": "http://insecure.example.com/file"}])

    def test_validate_attendees_and_meet_conferencing(self) -> None:
        guests = validate_attendees(["Alice@Example.com", "alice@example.com", {"email": "bob@work.org", "optional": True}])
        self.assertEqual(guests, [{"email": "Alice@Example.com", "optional": False}, {"email": "bob@work.org", "optional": True}])
        with self.assertRaises(ValidationError):
            validate_attendees(["not-an-email"])

        payload = validate_event_input(
            {
                "summary": "Design Review",
                "start_date": "2026-12-12",
                "end_date": "2026-12-12",
                "start_time": "14:00",
                "end_time": "15:00",
                "time_zone": "Asia/Tehran",
                "attendees": ["alice@example.com"],
                "attachments": [{"file_url": "https://drive.google.com/file/d/xyz/view", "title": "Design Doc"}],
                "add_meet": True,
            }
        )
        self.assertEqual(payload["attendees"], [{"email": "alice@example.com", "optional": False}])
        self.assertEqual(payload["attachments"], [{"fileUrl": "https://drive.google.com/file/d/xyz/view", "title": "Design Doc"}])
        self.assertEqual(payload["conferenceData"]["createRequest"]["conferenceSolutionKey"]["type"], "hangoutsMeet")

        removed = validate_event_input(
            {
                "summary": "Design Review",
                "start_date": "2026-12-12",
                "end_date": "2026-12-12",
                "start_time": "14:00",
                "end_time": "15:00",
                "remove_meet": True,
            }
        )
        self.assertIn("conferenceData", removed)
        self.assertIsNone(removed["conferenceData"])

    def test_validate_color_id_and_reminders(self) -> None:
        self.assertEqual(validate_color_id(""), "")
        self.assertEqual(validate_color_id("default"), "")
        self.assertEqual(validate_color_id("7"), "7")
        with self.assertRaises(ValidationError):
            validate_color_id("12")

        rem = validate_reminders([{"method": "popup", "minutes": 30}, {"method": "email", "minutes": 1440}])
        self.assertEqual(rem, {"useDefault": False, "overrides": [{"method": "popup", "minutes": 30}, {"method": "email", "minutes": 1440}]})
        self.assertEqual(validate_reminders([]), {"useDefault": True})
        with self.assertRaises(ValidationError):
            validate_reminders([{"method": "popup", "minutes": 10}] * 6)

    def test_validate_rrule(self) -> None:
        self.assertEqual(validate_rrule(""), [])
        self.assertEqual(validate_rrule("weekly"), ["RRULE:FREQ=WEEKLY"])
        self.assertEqual(validate_rrule("FREQ=DAILY;COUNT=5"), ["RRULE:FREQ=DAILY;COUNT=5"])
        with self.assertRaises(ValidationError):
            validate_rrule("RRULE:INVALID_RULE")

    def test_validate_event_input_builds_clean_google_event_and_birthday(self) -> None:
        payload = validate_event_input(
            {
                "summary": "  Architecture Sync  ",
                "description": "Review Phase 10",
                "location": "  Room 42  ",
                "is_all_day": False,
                "start_date": "2026-12-12",
                "end_date": "2026-12-12",
                "start_time": "10:00",
                "end_time": "11:00",
                "time_zone": "Asia/Tehran",
                "recurrence": "WEEKLY",
                "color_id": "2",
                "reminders": [{"method": "popup", "minutes": 15}],
            }
        )
        self.assertEqual(payload["summary"], "Architecture Sync")
        self.assertEqual(payload["colorId"], "2")
        self.assertEqual(payload["reminders"]["overrides"], [{"method": "popup", "minutes": 15}])

        bday = validate_event_input(
            {
                "event_type": "birthday",
                "summary": "  Ali Birthday  ",
                "start_date": "2026-12-18",
                "color_id": "10",
                "reminders": [{"method": "popup", "minutes": 540}],
            }
        )
        self.assertEqual(bday["eventType"], "birthday")
        self.assertEqual(bday["start"], {"date": "2026-12-18"})
        self.assertEqual(bday["end"], {"date": "2026-12-19"})
        self.assertEqual(bday["recurrence"], ["RRULE:FREQ=YEARLY"])
        self.assertNotIn("description", bday)
        self.assertNotIn("location", bday)

        with self.assertRaises(ValidationError):
            validate_event_input({"summary": "   ", "start_date": "2026-12-12"})

    def test_validate_task_and_list_ids(self) -> None:
        self.assertEqual(validate_tasklist_id("@default"), "@default")
        self.assertEqual(validate_tasklist_id("MTIzNDU2Nzg5MA"), "MTIzNDU2Nzg5MA")
        self.assertEqual(validate_task_id("task_abc-123"), "task_abc-123")
        with self.assertRaises(ValidationError):
            validate_tasklist_id("../bad")
        with self.assertRaises(ValidationError):
            validate_task_id("")

    def test_validate_task_input_normalizes_fields(self) -> None:
        task = validate_task_input(
            {
                "title": "  Prepare release notes  ",
                "notes": "Include security summary",
                "due_date": "2026-12-20",
                "status": "needsAction",
                "parent": "parent_task_99",
            }
        )
        self.assertEqual(task["title"], "Prepare release notes")
        self.assertEqual(task["due"], "2026-12-20T00:00:00.000Z")
        self.assertEqual(task["parent"], "parent_task_99")
        self.assertIsNone(task["completed"])

        with self.assertRaises(ValidationError):
            validate_task_input({"title": ""})

    def test_redact_secrets_masks_tokens(self) -> None:
        raw = "HTTP error with ya29.secret_token_999 and 1//refresh_abc"
        masked = redact_secrets(raw, ["ya29.secret_token_999", "1//refresh_abc", None])
        self.assertNotIn("ya29.secret_token_999", masked)
        self.assertNotIn("1//refresh_abc", masked)
        self.assertIn("[REDACTED]", masked)


if __name__ == "__main__":
    unittest.main()
