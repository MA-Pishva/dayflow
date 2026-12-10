"""Google OAuth 2.0 Authorization Code + PKCE (S256) flow with multi-account & profile support."""

import base64
import configparser
import hashlib
import http.server
import json
import secrets
import ssl
import os
import pathlib
import re
import shutil
import shlex
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Callable

from keyring_store import KeyringStore, KeyringUnavailableError
from validators import (
    ValidationError,
    redact_secrets,
    validate_client_id,
    validate_client_secret,
    validate_email_address,
    validate_token_payload,
    verify_oauth_state,
)

GOOGLE_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
GOOGLE_REVOKE_URL = "https://oauth2.googleapis.com/revoke"
GOOGLE_USERINFO_URL = "https://www.googleapis.com/oauth2/v2/userinfo"

DRIVE_READONLY_SCOPE = "https://www.googleapis.com/auth/drive.readonly"
KEEP_SCOPE = "https://www.googleapis.com/auth/keep"

SCOPES = (
    "openid",
    "email",
    "profile",
    "https://www.googleapis.com/auth/calendar",
    "https://www.googleapis.com/auth/tasks",
    DRIVE_READONLY_SCOPE,
    KEEP_SCOPE,
)

REFRESH_SKEW_SECONDS = 60


class AuthError(RuntimeError):
    """Raised when Google OAuth authorization, token refresh, or callback fails."""


class AuthRequiredError(AuthError):
    """Raised when no valid session exists and interactive sign-in is required."""


def generate_pkce_pair() -> tuple[str, str]:
    """Generate an RFC 7636 PKCE code_verifier and S256 code_challenge."""
    verifier = secrets.token_urlsafe(64)
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


def build_authorization_url(
    client_id: str,
    redirect_uri: str,
    state: str,
    code_challenge: str,
    login_hint: str = "",
) -> str:
    """Construct the Google OAuth 2.0 consent URL with PKCE and account chooser."""
    params = {
        "client_id": client_id,
        "redirect_uri": redirect_uri,
        "response_type": "code",
        "scope": " ".join(SCOPES),
        "state": state,
        "code_challenge": code_challenge,
        "code_challenge_method": "S256",
        "access_type": "offline",
        "prompt": "select_account consent",
    }
    if login_hint.strip():
        params["login_hint"] = login_hint.strip()
    return f"{GOOGLE_AUTH_URL}?{urllib.parse.urlencode(params)}"


def _default_http_post_form(url: str, form_data: dict[str, str], timeout: float = 15.0) -> tuple[int, dict[str, Any]]:
    """Send an HTTPS application/x-www-form-urlencoded POST request with TLS verification."""
    encoded = urllib.parse.urlencode(form_data).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=encoded,
        headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json",
        },
        method="POST",
    )
    ctx = ssl.create_default_context()
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            data = json.loads(raw) if raw.strip() else {}
            return int(resp.status), data if isinstance(data, dict) else {}
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", errors="replace")
        try:
            data = json.loads(raw) if raw.strip() else {}
        except json.JSONDecodeError:
            data = {"error": f"http_{exc.code}"}
        return int(exc.code), data if isinstance(data, dict) else {}


def _default_http_get_json(url: str, headers: dict[str, str], timeout: float = 10.0) -> tuple[int, dict[str, Any]]:
    """Send an HTTPS GET JSON request with TLS verification."""
    req = urllib.request.Request(url, headers={"Accept": "application/json", **headers}, method="GET")
    ctx = ssl.create_default_context()
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            data = json.loads(raw) if raw.strip() else {}
            return int(resp.status), data if isinstance(data, dict) else {}
    except urllib.error.HTTPError as exc:
        return int(exc.code), {}


def _desktop_session_env() -> dict[str, str]:
    """Merge systemd user session environment so GUI browsers open on Wayland/X11."""
    env = dict(os.environ)
    if shutil.which("systemctl"):
        try:
            proc = subprocess.run(
                ["systemctl", "--user", "show-environment"],
                capture_output=True,
                text=True,
                timeout=2.0,
                shell=False,
                check=False,
            )
            if proc.returncode == 0 and proc.stdout:
                for line in proc.stdout.splitlines():
                    if "=" in line:
                        k, v = line.split("=", 1)
                        if k and v and not env.get(k):
                            env[k] = v
        except (OSError, subprocess.TimeoutExpired):
            pass

    uid = os.getuid()
    runtime_dir = env.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}"
    if os.path.isdir(runtime_dir):
        env["XDG_RUNTIME_DIR"] = runtime_dir
        if not env.get("WAYLAND_DISPLAY"):
            for sock in ("wayland-1", "wayland-0"):
                if os.path.exists(os.path.join(runtime_dir, sock)):
                    env["WAYLAND_DISPLAY"] = sock
                    break
        bus_sock = os.path.join(runtime_dir, "bus")
        if not env.get("DBUS_SESSION_BUS_ADDRESS") and os.path.exists(bus_sock):
            env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={bus_sock}"
    if not env.get("DISPLAY") and os.path.exists("/tmp/.X11-unix/X0"):
        env["DISPLAY"] = ":0"
    env.setdefault("MOZ_ENABLE_WAYLAND", "1")
    return env


def _try_spawn_detached(cmd: list[str], env: dict[str, str]) -> bool:
    try:
        proc = subprocess.Popen(
            cmd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            close_fds=True,
            shell=False,
            start_new_session=True,
        )
    except OSError:
        return False
    time.sleep(0.35)
    return proc.poll() in (None, 0)


def _running_firefox_profile_args(proc_root: pathlib.Path = pathlib.Path("/proc")) -> list[str]:
    profiles: set[tuple[str, str]] = set()
    for comm_path in proc_root.glob("[0-9]*/comm"):
        try:
            if comm_path.read_text(encoding="utf-8").strip().lower() not in ("firefox", "firefox-bin"):
                continue
            args = [arg.decode(errors="replace") for arg in (comm_path.parent / "cmdline").read_bytes().split(b"\0") if arg]
        except OSError:
            continue
        if not args or "-contentproc" in args:
            continue
        for index, arg in enumerate(args[:-1]):
            if arg in ("-P", "--profile", "-profile") and args[index + 1]:
                profiles.add((arg, args[index + 1]))
                break
    return list(next(iter(profiles))) if len(profiles) == 1 else []


def _installed_firefox_default_profile_args(profile_roots: tuple[pathlib.Path, ...] | None = None) -> list[str]:
    if profile_roots is None:
        home = pathlib.Path.home()
        config_home = pathlib.Path(os.environ.get("XDG_CONFIG_HOME", home / ".config"))
        profile_roots = (
            home / ".mozilla/firefox",
            config_home / "mozilla/firefox",
            home / ".var/app/org.mozilla.firefox/.mozilla/firefox",
            home / ".var/app/org.mozilla.firefox/.config/mozilla/firefox",
        )

    defaults: set[pathlib.Path] = set()
    for root in profile_roots:
        profiles_ini = configparser.RawConfigParser()
        installs_ini = configparser.RawConfigParser()
        try:
            profiles_ini.read(root / "profiles.ini", encoding="utf-8")
            installs_ini.read(root / "installs.ini", encoding="utf-8")
        except configparser.Error:
            continue

        known_profiles = set()
        for section in profiles_ini.sections():
            if not section.startswith("Profile"):
                continue
            profile_value = profiles_ini.get(section, "Path", fallback="")
            if not profile_value:
                continue
            profile_path = pathlib.Path(profile_value)
            if profiles_ini.getboolean(section, "IsRelative", fallback=True):
                profile_path = root / profile_path
            profile_path = profile_path.resolve()
            known_profiles.add(profile_path)
            if profiles_ini.getboolean(section, "Default", fallback=False) and profile_path.is_dir():
                defaults.add(profile_path)

        for section in installs_ini.sections():
            default_path = installs_ini.get(section, "Default", fallback="")
            if not default_path:
                continue
            profile_path = pathlib.Path(default_path)
            if not profile_path.is_absolute():
                profile_path = root / profile_path
            profile_path = profile_path.resolve()
            if profile_path in known_profiles and profile_path.is_dir():
                defaults.add(profile_path)

    return ["--profile", str(next(iter(defaults)))] if len(defaults) == 1 else []


def _firefox_profile_args() -> list[str]:
    return _running_firefox_profile_args() or _installed_firefox_default_profile_args()


def _default_desktop_browser_app_id() -> str:
    xdg_settings = shutil.which("xdg-settings")
    if not xdg_settings:
        return ""
    try:
        result = subprocess.run(
            [xdg_settings, "get", "default-web-browser"],
            capture_output=True,
            text=True,
            timeout=2.0,
            shell=False,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    app_id = result.stdout.strip()
    if result.returncode != 0 or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*\.desktop", app_id):
        return ""
    return app_id.removesuffix(".desktop")


def _focus_browser_window(url: str, env: dict[str, str]) -> None:
    if not env.get("HYPRLAND_INSTANCE_SIGNATURE"):
        return
    hyprctl = shutil.which("hyprctl")
    hostname = urllib.parse.urlparse(url).hostname or ""
    if not hyprctl or hostname != "accounts.google.com":
        return
    title_fragment = "google"

    for attempt in range(10):
        try:
            result = subprocess.run(
                [hyprctl, "clients", "-j"],
                capture_output=True,
                text=True,
                timeout=1.0,
                shell=False,
                check=False,
                env=env,
            )
        except (OSError, subprocess.TimeoutExpired):
            return
        if result.returncode == 0:
            try:
                clients = json.loads(result.stdout)
            except json.JSONDecodeError:
                clients = []
            if isinstance(clients, list):
                matches = [
                    client
                    for client in clients
                    if isinstance(client, dict)
                    and any(name in str(client.get("class", "")).lower() for name in ("firefox", "chrom", "brave", "librewolf", "zen"))
                    and title_fragment in str(client.get("title", "")).lower()
                    and re.fullmatch(r"0x[0-9a-fA-F]+", str(client.get("address", "")))
                ]
                if matches:
                    target = min(matches, key=lambda client: client.get("focusHistoryID", 2**31))
                    address = target["address"]
                    expression = f'hl.dispatch(hl.dsp.focus({{ window = "address:{address}" }}))'
                    try:
                        subprocess.run(
                            [hyprctl, "eval", expression],
                            capture_output=True,
                            text=True,
                            timeout=1.0,
                            shell=False,
                            check=False,
                            env=env,
                        )
                    except (OSError, subprocess.TimeoutExpired):
                        return
                    return
        if attempt < 9:
            time.sleep(0.2)


def _default_open_browser(url: str) -> bool:
    """Open a URL in the configured browser or desktop default using the GUI session environment."""
    env = _desktop_session_env()
    candidates: list[list[str]] = []
    firefox_profile_args = _firefox_profile_args()

    desktop_app_id = _default_desktop_browser_app_id()
    gtk_launch = shutil.which("gtk-launch")
    if desktop_app_id and gtk_launch:
        candidates.append([gtk_launch, desktop_app_id, url])

    def add_browser(browser_args: list[str]) -> None:
        executable = pathlib.Path(browser_args[0]).name.lower()
        is_firefox = "firefox" in executable
        if is_firefox and not any(arg in ("-P", "--profile", "-profile") for arg in browser_args):
            browser_args = [*browser_args, *firefox_profile_args]
        use_new_tab = is_firefox or executable in ("zen-browser", "librewolf")
        command = [*browser_args, "--new-tab", url] if use_new_tab else [*browser_args, url]
        if command not in candidates:
            candidates.append(command)

    env_browser = env.get("BROWSER", "").strip()
    if env_browser:
        try:
            browser_args = shlex.split(env_browser)
        except ValueError:
            browser_args = []
        if browser_args and shutil.which(browser_args[0]):
            add_browser(browser_args)

    for browser_bin in ("firefox", "zen-browser", "librewolf", "chromium", "google-chrome-stable", "brave"):
        if shutil.which(browser_bin):
            add_browser([browser_bin])

    for launcher in ("xdg-open", "gio"):
        if not firefox_profile_args and shutil.which(launcher):
            candidates.append([launcher, "open", url] if launcher == "gio" else [launcher, url])

    for cmd in candidates:
        if _try_spawn_detached(cmd, env):
            _focus_browser_window(url, env)
            return True
    return False


def open_browser_url(url: str) -> bool:
    """Open an HTTPS URL in the configured browser or desktop default."""
    if not url.startswith("https://"):
        return False
    return _default_open_browser(url)


class _LoopbackCallbackServer(http.server.HTTPServer):
    """Single-use localhost HTTP server capturing the OAuth redirect callback."""

    allow_reuse_address = True

    def __init__(self, expected_state: str) -> None:
        super().__init__(("127.0.0.1", 0), _LoopbackCallbackHandler)
        self.expected_state = expected_state
        self.auth_code: str | None = None
        self.auth_error: str | None = None
        self.done_event = threading.Event()


class _LoopbackCallbackHandler(http.server.BaseHTTPRequestHandler):
    """HTTP handler for /callback on 127.0.0.1."""

    def log_message(self, format: str, *args: Any) -> None:
        return

    def _send_html(self, status_code: int, title: str, message: str) -> None:
        body = (
            "<!doctype html><html><head><meta charset=utf-8><title>" + title + "</title>"
            "<style>body{font-family:sans-serif;max-width:480px;margin:4rem auto;padding:1.5rem;"
            "background:#111318;color:#e2e4ec;border-radius:12px;border:1px solid #2b303c;}"
            "h2{margin-top:0;}</style></head><body><h2>" + title + "</h2><p>" + message + "</p></body></html>"
        ).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        server: _LoopbackCallbackServer = self.server  # type: ignore[assignment]
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path != "/callback":
            self._send_html(404, "Not Found", "Invalid OAuth callback path.")
            return

        qs = urllib.parse.parse_qs(parsed.query)
        received_state = (qs.get("state") or [None])[0]
        try:
            verify_oauth_state(server.expected_state, received_state)
        except ValidationError as exc:
            server.auth_error = str(exc)
            self._send_html(400, "Authorization Rejected", "Invalid OAuth state parameter. You may close this tab.")
            server.done_event.set()
            return

        error_param = (qs.get("error") or [None])[0]
        if error_param:
            server.auth_error = f"Google authorization denied: {error_param}"
            self._send_html(400, "Authorization Cancelled", "Google sign-in was cancelled. You may close this tab.")
            server.done_event.set()
            return

        code = (qs.get("code") or [None])[0]
        if not code or not code.strip():
            server.auth_error = "OAuth callback did not include an authorization code."
            self._send_html(400, "Authorization Failed", "Missing authorization code. You may close this tab.")
            server.done_event.set()
            return

        server.auth_code = code.strip()
        self._send_html(
            200,
            "Authorization Received",
            "Browser step succeeded. Return to Noctalia to finish connecting your account.",
        )
        server.done_event.set()


class GoogleOAuthManager:
    """Coordinates PKCE login, multi-account storage, profile lookup, token refresh, and revocation."""

    def __init__(
        self,
        keyring: KeyringStore | None = None,
        http_post: Callable[[str, dict[str, str], float], tuple[int, dict[str, Any]]] = _default_http_post_form,
        http_get: Callable[[str, dict[str, str], float], tuple[int, dict[str, Any]]] | None = _default_http_get_json,
        browser_opener: Callable[[str], bool | None] = _default_open_browser,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._keyring = keyring or KeyringStore()
        self._http_post = http_post
        self._http_get = http_get
        self._open_browser = browser_opener
        self._clock = clock

    def _fetch_userinfo(self, access_token: str) -> dict[str, str]:
        if self._http_get is None:
            return {"email": "", "name": "", "picture": ""}
        try:
            status, data = self._http_get(GOOGLE_USERINFO_URL, {"Authorization": f"Bearer {access_token}"}, 10.0)
        except Exception:
            return {"email": "", "name": "", "picture": ""}
        if status != 200 or not isinstance(data, dict):
            return {"email": "", "name": "", "picture": ""}
        raw_email = str(data.get("email") or "").strip().lower()
        raw_name = str(data.get("name") or "").strip()[:120]
        raw_pic = str(data.get("picture") or "").strip()
        pic = raw_pic if raw_pic.startswith("https://") else ""
        return {"email": raw_email, "name": raw_name, "picture": pic}

    def status(self) -> dict[str, Any]:
        """Report keyring availability, active account profile, and all signed-in accounts."""
        try:
            self._keyring.ensure_available()
        except KeyringUnavailableError as exc:
            return {
                "keyring_available": False,
                "connected": False,
                "has_client_id": False,
                "has_client_secret": False,
                "has_drive_scope": False,
                "has_keep_scope": False,
                "active_account": None,
                "accounts": [],
                "error": str(exc),
            }

        client_cfg = self._keyring.load_client_config()
        active_email, accounts = self._keyring.list_accounts()
        bundle = self._keyring.load_token_bundle(active_email)
        has_secret = bool(client_cfg.get("client_secret"))
        has_refresh = bool(bundle and isinstance(bundle.get("refresh_token"), str) and bundle.get("refresh_token"))
        needs_reauth = bool(bundle and bundle.get("needs_reauth"))
        connected = has_refresh and not needs_reauth
        granted_scope = str(bundle.get("scope") or "") if isinstance(bundle, dict) else ""
        has_drive = DRIVE_READONLY_SCOPE in granted_scope.split()
        has_keep = KEEP_SCOPE in granted_scope.split()
        effective_cid = (
            (bundle.get("client_id", "") if isinstance(bundle, dict) else "")
            or client_cfg.get("client_id", "")
        )
        active_account = next((a for a in accounts if a.get("email") == active_email), None)
        return {
            "keyring_available": True,
            "connected": connected,
            "needs_reauth": needs_reauth,
            "has_client_id": bool(effective_cid),
            "has_client_secret": has_secret,
            "has_drive_scope": has_drive,
            "has_keep_scope": has_keep,
            "client_id": effective_cid,
            "active_account": active_account,
            "accounts": accounts,
            "expires_at": bundle.get("expires_at", 0) if isinstance(bundle, dict) else 0,
        }

    def save_client_secret(self, raw_secret: str, raw_client_id: str = "") -> None:
        """Validate and store OAuth client_id and optional client_secret in the keyring."""
        cleaned_sec = validate_client_secret(raw_secret)
        cleaned_id = validate_client_id(raw_client_id) if raw_client_id.strip() else ""
        self._keyring.save_client_config(client_id=cleaned_id, client_secret=cleaned_sec)

    def switch_account(self, raw_email: str) -> dict[str, Any]:
        """Switch the active Google account in keyring."""
        email = validate_email_address(raw_email).lower()
        self._keyring.ensure_available()
        bundle = self._keyring.set_active_account(email)
        if bundle is None:
            raise AuthRequiredError(f"Account {email} is not signed in.")
        return self.status()

    def login(
        self,
        raw_client_id: str = "",
        timeout_seconds: float = 180.0,
        login_hint: str = "",
        auth_url_file: str = "",
        on_server_ready: Callable[[str], None] | None = None,
    ) -> dict[str, Any]:
        """Run the full OAuth 2.0 Authorization Code + PKCE loopback login flow."""
        self._keyring.ensure_available()
        client_cfg = self._keyring.load_client_config()
        existing_bundle = self._keyring.load_token_bundle()
        candidate_id = (
            raw_client_id.strip()
            or client_cfg.get("client_id", "")
            or (str(existing_bundle.get("client_id") or "") if isinstance(existing_bundle, dict) else "")
        )
        if not candidate_id:
            raise ValidationError("Enter your Google OAuth Client ID once under OAuth Client Settings.")
        client_id = validate_client_id(candidate_id)
        self._keyring.save_client_config(client_id=client_id)
        client_secret = client_cfg.get("client_secret", "")

        verifier, challenge = generate_pkce_pair()
        state = secrets.token_urlsafe(32)
        server = _LoopbackCallbackServer(expected_state=state)
        port = server.server_address[1]
        redirect_uri = f"http://127.0.0.1:{port}/callback"
        auth_url = build_authorization_url(client_id, redirect_uri, state, challenge, login_hint=login_hint)

        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True)
        thread.start()
        url_path = pathlib.Path(auth_url_file) if auth_url_file else None
        try:
            if url_path is not None:
                try:
                    url_path.parent.mkdir(parents=True, exist_ok=True)
                    url_path.write_text(auth_url, encoding="utf-8")
                    os.chmod(url_path, 0o600)
                except OSError as exc:
                    raise AuthError("Unable to stage the Google sign-in URL for the desktop launcher.") from exc
            if on_server_ready is not None:
                on_server_ready(auth_url)
            elif url_path is None and self._open_browser(auth_url) is False:
                raise AuthError("Could not open a browser for Google sign-in.")

            if not server.done_event.wait(timeout=timeout_seconds):
                raise AuthError("Timed out waiting for Google sign-in in your browser.")
            if server.auth_error:
                raise AuthError(server.auth_error)
            if not server.auth_code:
                raise AuthError("No authorization code received from Google.")

            return self._exchange_code(
                client_id=client_id,
                client_secret=client_secret,
                code=server.auth_code,
                code_verifier=verifier,
                redirect_uri=redirect_uri,
                login_hint=login_hint,
            )
        finally:
            if url_path is not None:
                try:
                    if url_path.exists():
                        os.unlink(url_path)
                except OSError:
                    pass
            server.shutdown()
            server.server_close()
            thread.join(timeout=2.0)

    def _exchange_code(
        self,
        client_id: str,
        client_secret: str,
        code: str,
        code_verifier: str,
        redirect_uri: str,
        login_hint: str = "",
    ) -> dict[str, Any]:
        form = {
            "client_id": client_id,
            "code": code,
            "code_verifier": code_verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirect_uri,
        }
        if client_secret:
            form["client_secret"] = client_secret

        status_code, payload = self._http_post(GOOGLE_TOKEN_URL, form, 15.0)
        if status_code != 200:
            err_code = payload.get("error", f"http_{status_code}")
            err_desc = payload.get("error_description", "Token exchange failed.")
            msg = redact_secrets(f"Google OAuth error ({err_code}): {err_desc}", [code, code_verifier, client_secret])
            raise AuthError(msg)

        validated = validate_token_payload(payload)
        if not validated.get("refresh_token"):
            raise AuthError("Google did not return a refresh_token. Revoke prior app access and sign in again.")

        profile = self._fetch_userinfo(validated["access_token"])
        email = profile["email"] or login_hint.strip().lower() or "default@google.local"
        now = int(self._clock())
        granted_scope = validated["scope"] or " ".join(SCOPES)
        bundle = {
            "email": email,
            "name": profile["name"],
            "picture": profile["picture"],
            "client_id": client_id,
            "access_token": validated["access_token"],
            "refresh_token": validated["refresh_token"],
            "expires_at": now + int(validated["expires_in"]),
            "scope": granted_scope,
            "needs_reauth": False,
        }
        self._keyring.save_token_bundle(bundle)
        return self.status()

    def get_valid_access_token(self, raw_client_id: str = "", force_refresh: bool = False) -> str:
        """Return a valid access token for the active account, refreshing automatically when near expiry."""
        self._keyring.ensure_available()
        bundle = self._keyring.load_token_bundle()
        if not bundle or not isinstance(bundle.get("refresh_token"), str) or not bundle["refresh_token"]:
            raise AuthRequiredError("Not signed in to Google. Connect your account first.")

        now = int(self._clock())
        access_token = bundle.get("access_token")
        expires_at = int(bundle.get("expires_at") or 0)
        if (
            not force_refresh
            and not bundle.get("needs_reauth")
            and isinstance(access_token, str)
            and access_token
            and (expires_at - now) > REFRESH_SKEW_SECONDS
        ):
            return access_token

        client_cfg = self._keyring.load_client_config()
        client_id = bundle.get("client_id") or client_cfg.get("client_id") or ""
        if raw_client_id.strip():
            client_id = validate_client_id(raw_client_id)
        elif not client_id:
            raise AuthRequiredError("Missing OAuth Client ID for token refresh.")

        client_secret = client_cfg.get("client_secret", "")
        refresh_token = bundle["refresh_token"]
        form = {
            "client_id": client_id,
            "grant_type": "refresh_token",
            "refresh_token": refresh_token,
        }
        if client_secret:
            form["client_secret"] = client_secret

        status_code, payload = self._http_post(GOOGLE_TOKEN_URL, form, 15.0)
        if status_code != 200:
            err_code = str(payload.get("error", f"http_{status_code}"))
            if err_code == "invalid_grant":
                expired_bundle = dict(bundle)
                expired_bundle["access_token"] = ""
                expired_bundle["refresh_token"] = ""
                expired_bundle["needs_reauth"] = True
                self._keyring.save_token_bundle(expired_bundle)
                raise AuthRequiredError("Google session expired. Click Re-verify in Account & OAuth.")
            err_desc = str(payload.get("error_description", "Token refresh failed."))
            msg = redact_secrets(f"Token refresh error ({err_code}): {err_desc}", [refresh_token, client_secret])
            raise AuthError(msg)

        validated = validate_token_payload(payload)
        profile = self._fetch_userinfo(validated["access_token"]) if not bundle.get("picture") else {"email": "", "name": "", "picture": ""}
        updated_bundle = {
            "email": bundle.get("email") or profile["email"] or "default@google.local",
            "name": bundle.get("name") or profile["name"],
            "picture": bundle.get("picture") or profile["picture"],
            "client_id": client_id,
            "access_token": validated["access_token"],
            "refresh_token": validated.get("refresh_token") or refresh_token,
            "expires_at": now + int(validated["expires_in"]),
            "scope": validated.get("scope") or bundle.get("scope", ""),
            "needs_reauth": False,
        }
        self._keyring.save_token_bundle(updated_bundle)
        return updated_bundle["access_token"]

    def logout(self, email: str = "", all_accounts: bool = False, keep_client_config: bool = False) -> dict[str, Any]:
        """Revoke Google OAuth token(s) (best-effort) and clear account session(s)."""
        self._keyring.ensure_available()
        revoked_remote = False
        if all_accounts:
            _, accounts = self._keyring.list_accounts()
            for acct in accounts:
                b = self._keyring.load_token_bundle(acct["email"])
                tok = b.get("refresh_token") or b.get("access_token") if isinstance(b, dict) else ""
                if isinstance(tok, str) and tok:
                    try:
                        sc, _ = self._http_post(GOOGLE_REVOKE_URL, {"token": tok}, 10.0)
                        revoked_remote = revoked_remote or (sc == 200)
                    except Exception:
                        pass
            self._keyring.clear_all(keep_client_config=keep_client_config)
        else:
            bundle = self._keyring.load_token_bundle(email)
            target_email = email.strip().lower() or (str(bundle.get("email") or "") if isinstance(bundle, dict) else "")
            if isinstance(bundle, dict):
                token_to_revoke = bundle.get("refresh_token") or bundle.get("access_token")
                if isinstance(token_to_revoke, str) and token_to_revoke:
                    try:
                        status_code, _ = self._http_post(GOOGLE_REVOKE_URL, {"token": token_to_revoke}, 10.0)
                        revoked_remote = status_code == 200
                    except Exception:
                        revoked_remote = False
            self._keyring.clear_account(target_email)
            _, remaining = self._keyring.list_accounts()
            if not remaining and not keep_client_config:
                self._keyring.clear_all(keep_client_config=False)

        st = self.status()
        st["revoked_remote"] = revoked_remote
        return st
