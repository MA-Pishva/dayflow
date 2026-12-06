"""Unit tests for Linux Secret Service keyring wrapper (mocked subprocess)."""

import pathlib
import subprocess
import sys
import unittest

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from keyring_store import KeyringStore, KeyringUnavailableError


class TestKeyringStore(unittest.TestCase):
    def test_fails_closed_when_secret_tool_missing(self) -> None:
        store = KeyringStore(which=lambda _cmd: None)
        with self.assertRaises(KeyringUnavailableError):
            store.ensure_available()

    def test_fails_closed_when_dbus_secrets_has_no_owner(self) -> None:
        def fake_runner(args, **kwargs):
            return subprocess.CompletedProcess(args, 0, stdout="   boolean false\n", stderr="")

        store = KeyringStore(runner=fake_runner, which=lambda cmd: f"/usr/bin/{cmd}")
        with self.assertRaises(KeyringUnavailableError):
            store.lookup_secret("oauth_token_bundle")

    def test_store_and_load_token_bundle_passes_secret_via_stdin(self) -> None:
        vault: dict[str, str] = {}
        recorded_calls: list[list[str]] = []

        def fake_runner(args, **kwargs):
            recorded_calls.append(list(args))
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
            return subprocess.CompletedProcess(args, 1, stdout="", stderr="unknown")

        store = KeyringStore(runner=fake_runner, which=lambda cmd: f"/usr/bin/{cmd}")
        bundle = {"refresh_token": "1//secret_refresh_token", "access_token": "ya29.access"}
        store.save_token_bundle(bundle)

        # Ensure secret value was never passed in CLI arguments
        for call in recorded_calls:
            for arg in call:
                self.assertNotIn("1//secret_refresh_token", arg)

        loaded = store.load_token_bundle()
        self.assertEqual(loaded, bundle)

        store.clear_all()
        self.assertIsNone(store.load_token_bundle())


if __name__ == "__main__":
    unittest.main()
