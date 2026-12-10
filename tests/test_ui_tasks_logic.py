"""Behavior tests for the pure-Lua task hierarchy helper used by the UI."""

import pathlib
import shutil
import subprocess
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
LUA = shutil.which("lua")


@unittest.skipUnless(LUA, "Lua interpreter is required to exercise task hierarchy logic")
class TestTaskHierarchy(unittest.TestCase):
    def test_parent_lookup_survives_task_filtering(self) -> None:
        subprocess.run(
            [LUA, str(ROOT / "tests" / "test_task_hierarchy.lua")],
            cwd=ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
