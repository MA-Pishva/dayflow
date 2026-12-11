"""Contract checks for the navigation module used by the panel."""

import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]


class TestUiNavigationContract(unittest.TestCase):
    def test_panel_navigation_exports_header_and_tabs(self) -> None:
        panel = (ROOT / "google-organizer" / "panel.luau").read_text()
        navigation = (ROOT / "google-organizer" / "lib" / "ui_nav.luau").read_text()

        self.assertIn('require("./lib/ui_nav.luau")', panel)
        self.assertRegex(navigation, re.compile(r"function\s+M\.header\s*\("))
        self.assertRegex(navigation, re.compile(r"function\s+M\.tabs\s*\("))
        self.assertNotIn('noctalia.tr("tabs.notes")', navigation)
