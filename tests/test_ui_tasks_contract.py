"""Contract checks for task editor rendering and filter layout."""

import pathlib
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]


class TestTaskUiContract(unittest.TestCase):
    def test_open_editor_is_rendered_beside_task_list(self) -> None:
        source = (ROOT / "google-organizer" / "lib" / "ui_tasks.luau").read_text()
        view = source.split("function M.view(props)", 1)[1]

        self.assertIn("if props.editor ~= nil then", view)
        self.assertIn("renderEditor(props)", view)
        self.assertIn("onClick = props.onNewTask", view)

    def test_filter_buttons_are_rendered_only_once(self) -> None:
        source = (ROOT / "google-organizer" / "lib" / "ui_tasks.luau").read_text()

        self.assertEqual(source.count("}, filterButtons)"), 1)
