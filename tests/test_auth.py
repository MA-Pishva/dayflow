"""Unit tests for Google OAuth 2.0 + PKCE, multi-account switching, profile lookup, and CLI."""

import base64
import hashlib
import io
import json
import pathlib
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
import urllib.error
import urllib.parse
import urllib.request

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from auth import (  # noqa: E402
    AuthError,
    AuthRequiredError,
    GoogleOAuthManager,
    _default_open_browser,
    _focus_browser_window,
    _installed_firefox_default_profile_args,
    _running_firefox_profile_args,
    build_authorization_url,
    generate_pkce_pair,
    open_browser_url,
)
from keyring_store import KeyringStore  # noqa: E402
import organizer_cli  # noqa: E402


def _make_memory_keyring() -> KeyringStore:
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

    return KeyringStore(runner=runner, which=lambda cmd: f"/usr/bin/{cmd}")


class TestGoogleOAuth(unittest.TestCase):
    def test_browser_opener_prefers_active_browser_and_session_environment(self) -> None:
        auth_url = "https://accounts.google.com/o/oauth2/v2/auth?state=test"
        session_env = {"BROWSER": "firefox", "WAYLAND_DISPLAY": "wayland-1"}
        with (
            mock.patch("auth._desktop_session_env", return_value=session_env),
            mock.patch("auth._firefox_profile_args", return_value=[]),
            mock.patch("auth.shutil.which", side_effect=lambda command: f"/usr/bin/{command}"),
            mock.patch(
                "auth.subprocess.run",
                return_value=subprocess.CompletedProcess(
                    ["xdg-settings"], 0, stdout="firefox-main.desktop\n", stderr=""
                ),
            ),
            mock.patch("auth.subprocess.Popen") as popen,
        ):
            popen.return_value.poll.return_value = None
            self.assertTrue(_default_open_browser(auth_url))

        self.assertEqual(popen.call_args.args[0], ["/usr/bin/gtk-launch", "firefox-main", auth_url])
        self.assertEqual(popen.call_args.kwargs["env"], session_env)

    def test_browser_opener_falls_back_if_desktop_launcher_fails(self) -> None:
        auth_url = "https://accounts.google.com/o/oauth2/v2/auth?state=test"
        failed = mock.Mock()
        failed.poll.return_value = 1
        succeeded = mock.Mock()
        succeeded.poll.return_value = None
        with (
            mock.patch("auth._desktop_session_env", return_value={"BROWSER": "firefox"}),
            mock.patch("auth._firefox_profile_args", return_value=[]),
            mock.patch("auth.shutil.which", side_effect=lambda command: f"/usr/bin/{command}"),
            mock.patch(
                "auth.subprocess.run",
                return_value=subprocess.CompletedProcess(
                    ["xdg-settings"], 0, stdout="firefox-main.desktop\n", stderr=""
                ),
            ),
            mock.patch("auth.subprocess.Popen", side_effect=[failed, succeeded]) as popen,
            mock.patch("auth.time.sleep"),
        ):
            self.assertTrue(_default_open_browser(auth_url))

        self.assertEqual(popen.call_args.args[0], ["firefox", "--new-tab", auth_url])

    def test_browser_opener_focuses_google_window_on_hyprland(self) -> None:
        clients = [
            {"class": "firefox", "title": "Google Accounts", "address": "0x123abc", "focusHistoryID": 3},
            {"class": "kitty", "title": "Google Accounts", "address": "0x456def", "focusHistoryID": 0},
        ]
        with (
            mock.patch("auth.shutil.which", return_value="/usr/bin/hyprctl"),
            mock.patch(
                "auth.subprocess.run",
                return_value=subprocess.CompletedProcess(
                    ["hyprctl"], 0, stdout=json.dumps(clients), stderr=""
                ),
            ) as run,
        ):
            _focus_browser_window(
                "https://accounts.google.com/o/oauth2/v2/auth",
                {"HYPRLAND_INSTANCE_SIGNATURE": "active"},
            )

        self.assertEqual(run.call_count, 2)
        focus_command = run.call_args.args[0]
        self.assertEqual(focus_command[:2], ["/usr/bin/hyprctl", "eval"])
        self.assertIn('address:0x123abc', focus_command[2])

    def test_browser_opener_targets_the_running_firefox_profile(self) -> None:
        auth_url = "https://accounts.google.com/o/oauth2/v2/auth?state=test"
        with (
            mock.patch("auth._desktop_session_env", return_value={"BROWSER": "firefox"}),
            mock.patch("auth._firefox_profile_args", return_value=["-P", "ActiveProfile"]),
            mock.patch("auth._default_desktop_browser_app_id", return_value=""),
            mock.patch(
                "auth.shutil.which",
                side_effect=lambda command: None if command in ("gio", "xdg-open") else f"/usr/bin/{command}",
            ),
            mock.patch("auth.subprocess.Popen") as popen,
        ):
            popen.return_value.poll.return_value = None
            self.assertTrue(_default_open_browser(auth_url))

        self.assertEqual(
            popen.call_args.args[0],
            ["firefox", "-P", "ActiveProfile", "--new-tab", auth_url],
        )

    def test_running_firefox_profile_is_detected_from_process_arguments(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            proc = pathlib.Path(tmpdir) / "1234"
            proc.mkdir()
            (proc / "comm").write_text("firefox\n", encoding="utf-8")
            (proc / "cmdline").write_bytes(b"/usr/bin/firefox\0-P\0ActiveProfile\0")
            self.assertEqual(_running_firefox_profile_args(pathlib.Path(tmpdir)), ["-P", "ActiveProfile"])

    def test_installed_firefox_default_profile_is_used(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            profile = root / "Profiles" / "default.release"
            profile.mkdir(parents=True)
            (root / "profiles.ini").write_text(
                "[Profile0]\nName=Default\nIsRelative=1\nPath=Profiles/default.release\n",
                encoding="utf-8",
            )
            (root / "installs.ini").write_text(
                "[Install123]\nDefault=Profiles/default.release\n",
                encoding="utf-8",
            )
            self.assertEqual(
                _installed_firefox_default_profile_args((root,)),
                ["--profile", str(profile.resolve())],
            )

    def test_legacy_firefox_default_profile_is_used(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = pathlib.Path(tmpdir)
            profile = root / "default.release"
            profile.mkdir()
            (root / "profiles.ini").write_text(
                "[Profile0]\nName=Default\nIsRelative=1\nPath=default.release\nDefault=1\n",
                encoding="utf-8",
            )
            self.assertEqual(
                _installed_firefox_default_profile_args((root,)),
                ["--profile", str(profile.resolve())],
            )

    def test_browser_opener_reports_when_no_launcher_can_start(self) -> None:
        with (
            mock.patch("auth._desktop_session_env", return_value={"BROWSER": "missing-browser"}),
            mock.patch("auth.shutil.which", return_value=None),
        ):
            self.assertFalse(_default_open_browser("https://accounts.google.com/"))

    def test_browser_opener_rejects_non_https_urls(self) -> None:
        with mock.patch("auth._desktop_session_env") as session_env:
            self.assertFalse(open_browser_url("http://127.0.0.1/"))
        session_env.assert_not_called()

    def test_login_reports_when_browser_cannot_be_started(self) -> None:
        mgr = GoogleOAuthManager(keyring=_make_memory_keyring(), browser_opener=lambda _url: False)
        with self.assertRaisesRegex(AuthError, "Could not open a browser"):
            mgr.login("1234567890-test.apps.googleusercontent.com", timeout_seconds=1.0)

    def test_pkce_pair_matches_rfc7636_s256(self) -> None:
        verifier, challenge = generate_pkce_pair()
        self.assertGreaterEqual(len(verifier), 43)
        self.assertLessEqual(len(verifier), 128)
        expected = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode("ascii")).digest()).rstrip(b"=").decode("ascii")
        self.assertEqual(challenge, expected)

    def test_build_authorization_url_contains_pkce_and_scopes(self) -> None:
        url = build_authorization_url("1234567890-test.apps.googleusercontent.com", "http://127.0.0.1:54321/callback", "state123456789012345", "chal_abc")
        parsed = urllib.parse.urlparse(url)
        qs = urllib.parse.parse_qs(parsed.query)
        self.assertEqual(qs["code_challenge_method"], ["S256"])
        self.assertEqual(qs["code_challenge"], ["chal_abc"])
        self.assertEqual(qs["access_type"], ["offline"])
        self.assertIn("openid", qs["scope"][0])
        self.assertIn("email", qs["scope"][0])
        self.assertIn("https://www.googleapis.com/auth/calendar", qs["scope"][0])
        self.assertIn("https://www.googleapis.com/auth/tasks", qs["scope"][0])
        self.assertNotIn("https://www.googleapis.com/auth/keep", qs["scope"][0])

    def test_loopback_login_exchanges_code_and_stores_bundle(self) -> None:
        keyring = _make_memory_keyring()
        token_requests: list[dict[str, str]] = []

        def fake_post(url: str, form: dict[str, str], _timeout: float):
            token_requests.append(dict(form))
            return 200, {
                "access_token": "ya29.fresh_token",
                "refresh_token": "1//fresh_refresh",
                "expires_in": 3600,
                "token_type": "Bearer",
                "scope": "openid email profile https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/tasks",
            }

        def fake_get(_url: str, _headers: dict[str, str], _timeout: float):
            return 200, {"email": "alice@gmail.com", "name": "Alice", "picture": "https://lh3.googleusercontent.com/a/alice"}

        def simulate_browser(auth_url: str) -> None:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
            redirect_uri = qs["redirect_uri"][0]
            state = qs["state"][0]
            cb_url = f"{redirect_uri}?code=4/mock_auth_code&state={urllib.parse.quote(state)}"
            threading.Thread(target=lambda: urllib.request.urlopen(cb_url, timeout=5).read(), daemon=True).start()

        mgr = GoogleOAuthManager(keyring=keyring, http_post=fake_post, http_get=fake_get, clock=lambda: 1000.0)
        res = mgr.login("1234567890-test.apps.googleusercontent.com", timeout_seconds=5.0, on_server_ready=simulate_browser)
        self.assertTrue(res["connected"])
        self.assertEqual(res["active_account"]["email"], "alice@gmail.com")
        self.assertEqual(res["active_account"]["picture"], "https://lh3.googleusercontent.com/a/alice")
        self.assertEqual(len(token_requests), 1)
        self.assertTrue(mgr.status()["connected"])

    def test_staged_login_leaves_browser_launch_to_service(self) -> None:
        keyring = _make_memory_keyring()
        opened_urls: list[str] = []

        def fake_post(_url: str, _form: dict[str, str], _timeout: float):
            return 200, {
                "access_token": "ya29.staged",
                "refresh_token": "1//staged",
                "expires_in": 3600,
                "token_type": "Bearer",
            }

        def fake_get(_url: str, _headers: dict[str, str], _timeout: float):
            return 200, {"email": "staged@gmail.com", "name": "Staged", "picture": ""}

        def service_open_staged_url() -> None:
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and not auth_url_file.exists():
                time.sleep(0.01)
            if not auth_url_file.exists():
                return
            auth_url = auth_url_file.read_text(encoding="utf-8")
            opened_urls.append(auth_url)
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
            redirect_uri = qs["redirect_uri"][0]
            state = qs["state"][0]
            callback = f"{redirect_uri}?code=4/staged_code&state={urllib.parse.quote(state)}"
            urllib.request.urlopen(callback, timeout=5).read()

        browser_opener = mock.Mock(return_value=False)
        mgr = GoogleOAuthManager(
            keyring=keyring,
            http_post=fake_post,
            http_get=fake_get,
            browser_opener=browser_opener,
        )
        with tempfile.TemporaryDirectory() as tmpdir:
            auth_url_file = pathlib.Path(tmpdir) / ".auth_url.tmp"
            service_thread = threading.Thread(target=service_open_staged_url, daemon=True)
            service_thread.start()
            result = mgr.login(
                "1234567890-test.apps.googleusercontent.com",
                timeout_seconds=5.0,
                auth_url_file=str(auth_url_file),
            )
            service_thread.join(timeout=5.0)
            self.assertTrue(result["connected"])
            self.assertFalse(auth_url_file.exists())
            browser_opener.assert_not_called()
        self.assertEqual(len(opened_urls), 1)

    def test_multi_account_login_switch_and_non_destructive_expiry(self) -> None:
        keyring = _make_memory_keyring()
        current_user = {"email": "work@gmail.com", "name": "Work User", "picture": "https://lh3.googleusercontent.com/a/work"}

        def fake_post(_url: str, form: dict[str, str], _timeout: float):
            if form.get("grant_type") == "refresh_token":
                return 400, {"error": "invalid_grant", "error_description": "Token has been expired or revoked."}
            email_val = current_user["email"]
            return 200, {
                "access_token": f"ya29.{email_val}",
                "refresh_token": f"1//ref.{email_val}",
                "expires_in": 3600,
                "token_type": "Bearer",
            }

        def fake_get(_url: str, _headers: dict[str, str], _timeout: float):
            return 200, dict(current_user)

        def simulate_browser(auth_url: str) -> None:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
            redir = qs["redirect_uri"][0]
            st_val = urllib.parse.quote(qs["state"][0])
            cb_url = f"{redir}?code=4/code&state={st_val}"
            threading.Thread(target=lambda: urllib.request.urlopen(cb_url, timeout=5).read(), daemon=True).start()

        mgr = GoogleOAuthManager(keyring=keyring, http_post=fake_post, http_get=fake_get, clock=lambda: 1000.0)
        mgr.login("1234567890-test.apps.googleusercontent.com", timeout_seconds=5.0, on_server_ready=simulate_browser)

        current_user = {"email": "personal@gmail.com", "name": "Personal", "picture": "https://lh3.googleusercontent.com/a/personal"}
        st2 = mgr.login("", timeout_seconds=5.0, on_server_ready=simulate_browser)
        self.assertEqual(st2["active_account"]["email"], "personal@gmail.com")
        self.assertEqual(len(st2["accounts"]), 2)

        switched = mgr.switch_account("work@gmail.com")
        self.assertEqual(switched["active_account"]["email"], "work@gmail.com")

        with self.assertRaises(AuthRequiredError):
            mgr.get_valid_access_token(force_refresh=True)
        after = mgr.status()
        self.assertFalse(after["connected"])
        self.assertTrue(after["needs_reauth"])
        self.assertEqual(after["client_id"], "1234567890-test.apps.googleusercontent.com")
        self.assertEqual(after["active_account"]["email"], "work@gmail.com")

    def test_token_exchange_error_formats_message_and_redacts_secrets(self) -> None:
        keyring = _make_memory_keyring()
        keyring.save_client_secret("GOCSPX-secretValue999")

        def fake_post(_url: str, form: dict[str, str], _timeout: float):
            sec = form.get("client_secret", "")
            ver = form.get("code_verifier", "")
            return 400, {
                "error": "invalid_client",
                "error_description": f"Bad secret {sec} or verifier {ver}",
            }

        def simulate_browser(auth_url: str) -> None:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
            redirect_uri = qs["redirect_uri"][0]
            state = qs["state"][0]
            cb_url = f"{redirect_uri}?code=4/mock_code_abc&state={urllib.parse.quote(state)}"
            threading.Thread(target=lambda: urllib.request.urlopen(cb_url, timeout=5).read(), daemon=True).start()

        mgr = GoogleOAuthManager(keyring=keyring, http_post=fake_post)
        with self.assertRaises(AuthError) as ctx:
            mgr.login("1234567890-test.apps.googleusercontent.com", timeout_seconds=5.0, on_server_ready=simulate_browser)
        self.assertIn("invalid_client", str(ctx.exception))
        self.assertNotIn("GOCSPX-secretValue999", str(ctx.exception))

    def test_loopback_rejects_csrf_state_mismatch(self) -> None:
        keyring = _make_memory_keyring()

        def simulate_csrf(auth_url: str) -> None:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(auth_url).query)
            redirect_uri = qs["redirect_uri"][0]
            cb_url = f"{redirect_uri}?code=4/evil_code&state=forged_state_value"

            def _hit():
                try:
                    with urllib.request.urlopen(cb_url, timeout=5) as resp:
                        resp.read()
                except urllib.error.HTTPError as err:
                    err.read()
                    err.close()

            threading.Thread(target=_hit, daemon=True).start()

        mgr = GoogleOAuthManager(keyring=keyring)
        with self.assertRaises(AuthError) as ctx:
            mgr.login("1234567890-test.apps.googleusercontent.com", timeout_seconds=5.0, on_server_ready=simulate_csrf)
        self.assertIn("CSRF", str(ctx.exception))

    def test_get_valid_access_token_refreshes_when_expired(self) -> None:
        keyring = _make_memory_keyring()
        keyring.save_token_bundle({
            "email": "user@gmail.com",
            "client_id": "1234567890-test.apps.googleusercontent.com",
            "access_token": "ya29.old_token",
            "refresh_token": "1//keep_refresh",
            "expires_at": 1030,
            "scope": "calendar tasks",
        })
        refresh_calls = 0

        def fake_post(_url: str, form: dict[str, str], _timeout: float):
            nonlocal refresh_calls
            refresh_calls += 1
            self.assertEqual(form["grant_type"], "refresh_token")
            return 200, {
                "access_token": "ya29.renewed_token",
                "expires_in": 3600,
                "token_type": "Bearer",
            }

        mgr = GoogleOAuthManager(keyring=keyring, http_post=fake_post, clock=lambda: 1000.0)
        token = mgr.get_valid_access_token()
        self.assertEqual(token, "ya29.renewed_token")
        self.assertEqual(refresh_calls, 1)

        mgr2 = GoogleOAuthManager(keyring=keyring, http_post=fake_post, clock=lambda: 1100.0)
        self.assertEqual(mgr2.get_valid_access_token(), "ya29.renewed_token")
        self.assertEqual(refresh_calls, 1)

    def test_logout_revokes_and_clears_keyring(self) -> None:
        keyring = _make_memory_keyring()
        keyring.save_token_bundle({
            "email": "user@gmail.com",
            "client_id": "1234567890-test.apps.googleusercontent.com",
            "access_token": "ya29.active",
            "refresh_token": "1//revoke_me",
            "expires_at": 9999,
        })
        keyring.save_client_secret("GOCSPX-secret12345")
        revoked_tokens: list[str] = []

        def fake_post(url: str, form: dict[str, str], _timeout: float):
            if "revoke" in url:
                revoked_tokens.append(form["token"])
            return 200, {}

        mgr = GoogleOAuthManager(keyring=keyring, http_post=fake_post)
        out = mgr.logout()
        self.assertFalse(out["connected"])
        self.assertTrue(out["revoked_remote"])
        self.assertEqual(revoked_tokens, ["1//revoke_me"])
        self.assertIsNone(keyring.load_token_bundle())
        self.assertEqual(keyring.load_client_secret(), "")

    def test_cli_save_client_secret_file_stores_and_unlinks(self) -> None:
        keyring = _make_memory_keyring()
        mgr = GoogleOAuthManager(keyring=keyring)
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", delete=False) as tmp:
            tmp.write("GOCSPX-ephemeralSecret99\n")
            tmp_path = pathlib.Path(tmp.name)

        buf = io.StringIO()
        orig_stdout = sys.stdout
        try:
            sys.stdout = buf
            rc = organizer_cli.main(["save-client-secret", "--secret-file", str(tmp_path)], oauth=mgr)
        finally:
            sys.stdout = orig_stdout

        self.assertEqual(rc, 0)
        self.assertFalse(tmp_path.exists())
        self.assertEqual(keyring.load_client_secret(), "GOCSPX-ephemeralSecret99")

    def test_cli_auth_status_and_unauthenticated_refresh(self) -> None:
        keyring = _make_memory_keyring()
        mgr = GoogleOAuthManager(keyring=keyring)
        buf = io.StringIO()
        orig_stdout = sys.stdout
        try:
            sys.stdout = buf
            rc = organizer_cli.main(["auth-status"], oauth=mgr)
        finally:
            sys.stdout = orig_stdout
        self.assertEqual(rc, 0)
        parsed = json.loads(buf.getvalue())
        self.assertTrue(parsed["ok"])
        self.assertFalse(parsed["connected"])

        with self.assertRaises(AuthRequiredError):
            mgr.get_valid_access_token()


if __name__ == "__main__":
    unittest.main()
