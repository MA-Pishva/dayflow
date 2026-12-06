"""Unit tests for RFC 3339 parsing, IANA timezone conversions, and Calendar/Tasks dates."""

from datetime import datetime
import pathlib
import sys
import unittest

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from time_utils import (  # noqa: E402
    TimeFormatError,
    build_google_event_times,
    format_rfc3339,
    format_task_due_rfc3339,
    local_timezone_name,
    normalize_event_window,
    parse_rfc3339,
    parse_task_due_date,
    validate_timezone,
)


class TestTimeUtils(unittest.TestCase):
    def test_local_timezone_name_returns_valid_iana_zone(self) -> None:
        tz = local_timezone_name()
        self.assertEqual(validate_timezone(tz), tz)

    def test_validate_timezone_rejects_unknown_zone(self) -> None:
        with self.assertRaises(TimeFormatError):
            validate_timezone("Mars/Olympus_Mons")

    def test_parse_and_format_rfc3339_across_timezones(self) -> None:
        dt_utc = parse_rfc3339("2026-12-05T08:30:00Z")
        berlin_str = format_rfc3339(dt_utc, "Europe/Berlin")
        self.assertEqual(berlin_str, "2026-12-05T09:30:00+01:00")

        naive = datetime(2026, 7, 15, 14, 0, 0)
        ny_str = format_rfc3339(naive, "America/New_York")
        self.assertEqual(ny_str, "2026-07-15T14:00:00-04:00")

    def test_build_google_event_times_timed_and_all_day(self) -> None:
        start_obj, end_obj = build_google_event_times(
            is_all_day=False,
            start_date_str="2026-12-10",
            end_date_str="2026-12-10",
            start_time_str="14:00",
            end_time_str="15:30",
            tz_name="Europe/Berlin",
        )
        self.assertEqual(start_obj, {"dateTime": "2026-12-10T14:00:00+01:00", "timeZone": "Europe/Berlin"})
        self.assertEqual(end_obj, {"dateTime": "2026-12-10T15:30:00+01:00", "timeZone": "Europe/Berlin"})

        all_start, all_end = build_google_event_times(
            is_all_day=True,
            start_date_str="2026-12-10",
            end_date_str="2026-12-11",
        )
        self.assertEqual(all_start, {"date": "2026-12-10"})
        self.assertEqual(all_end, {"date": "2026-12-11"})

    def test_build_google_event_times_rejects_inverted_range(self) -> None:
        with self.assertRaises(TimeFormatError):
            build_google_event_times(False, "2026-12-10", "2026-12-10", "16:00", "15:00", "UTC")
        with self.assertRaises(TimeFormatError):
            build_google_event_times(True, "2026-12-10", "2026-12-10")

    def test_normalize_event_window_converts_remote_timezone_to_display_zone(self) -> None:
        win = normalize_event_window(
            {"dateTime": "2026-12-10T09:00:00-05:00", "timeZone": "America/New_York"},
            {"dateTime": "2026-12-10T10:30:00-05:00", "timeZone": "America/New_York"},
            display_tz="Europe/Berlin",
        )
        self.assertFalse(win["is_all_day"])
        self.assertEqual(win["start_date"], "2026-12-10")
        self.assertEqual(win["start_time"], "15:00")
        self.assertEqual(win["end_time"], "16:30")
        self.assertEqual(win["time_zone"], "America/New_York")

        all_win = normalize_event_window({"date": "2026-12-24"}, {"date": "2026-12-26"}, display_tz="Europe/Berlin")
        self.assertTrue(all_win["is_all_day"])
        self.assertEqual(all_win["inclusive_end_date"], "2026-12-25")

    def test_task_due_date_formatting_and_parsing(self) -> None:
        self.assertEqual(format_task_due_rfc3339("2026-12-18"), "2026-12-18T00:00:00.000Z")
        self.assertIsNone(format_task_due_rfc3339(""))
        self.assertIsNone(format_task_due_rfc3339(None))
        self.assertEqual(parse_task_due_date("2026-12-18T00:00:00.000Z"), "2026-12-18")
        self.assertEqual(parse_task_due_date(""), "")
        with self.assertRaises(TimeFormatError):
            format_task_due_rfc3339("18-12-2026")


if __name__ == "__main__":
    unittest.main()
