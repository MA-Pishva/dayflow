"""Fail-closed Linux Secret Service (org.freedesktop.secrets) wrapper with multi-account storage."""

import json
import os
import shutil
import subprocess
from typing import Any, Callable

SERVICE_NAME = "noctalia-google-organizer"
LEGACY_TOKEN_ACCOUNT = "oauth_token_bundle"
LEGACY_SECRET_ACCOUNT = "oauth_client_secret"
CLIENT_CONFIG_ACCOUNT = "oauth_client_config"
ACCOUNTS_INDEX_ACCOUNT = "oauth_accounts_index"
TOKEN_PREFIX = "oauth_token_bundle:"
SECRET_TOOL_TIMEOUT = 8.0


class KeyringUnavailableError(RuntimeError):
    """Raised when secret-tool or org.freedesktop.secrets D-Bus service is unavailable."""


def _default_runner(
    args: list[str],
    input: str | None = None,
    timeout: float = SECRET_TOOL_TIMEOUT,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        input=input,
        text=True,
        capture_output=True,
        timeout=timeout,
        shell=False,
        check=False,
    )


def _normalize_email_key(email: str) -> str:
    return email.strip().lower()


class KeyringStore:
    """Stores and retrieves OAuth client config and per-account token bundles in the OS keyring."""

    def __init__(
        self,
        runner: Callable[..., subprocess.CompletedProcess[str]] = _default_runner,
        which: Callable[[str], str | None] = shutil.which,
    ) -> None:
        self._runner = runner
        self._which = which

    def ensure_available(self) -> None:
        """Verify secret-tool exists and org.freedesktop.secrets has an active D-Bus owner."""
        if not self._which("secret-tool"):
            raise KeyringUnavailableError(
                "secret-tool is not installed. Install libsecret (secret-tool) to store Google OAuth tokens."
            )
        if self._which("dbus-send"):
            try:
                proc = self._runner(
                    [
                        "dbus-send",
                        "--session",
                        "--dest=org.freedesktop.DBus",
                        "--type=method_call",
                        "--print-reply",
                        "/org/freedesktop/DBus",
                        "org.freedesktop.DBus.NameHasOwner",
                        "string:org.freedesktop.secrets",
                    ],
                    timeout=3.0,
                )
            except Exception as exc:
                raise KeyringUnavailableError(f"Failed to query D-Bus Secret Service: {exc}") from exc
            if proc.returncode != 0 or "boolean true" not in (proc.stdout or ""):
                raise KeyringUnavailableError(
                    "Linux Secret Service (org.freedesktop.secrets) is not running. Start gnome-keyring or kwallet."
                )

    def store_secret(self, account_key: str, secret_value: str, label: str) -> None:
        """Store a secret via stdin so secret values never appear in ps/argv."""
        self.ensure_available()
        try:
            proc = self._runner(
                [
                    "secret-tool",
                    "store",
                    f"--label={label}",
                    "service",
                    SERVICE_NAME,
                    "account",
                    account_key,
                ],
                input=secret_value,
                timeout=SECRET_TOOL_TIMEOUT,
            )
        except Exception as exc:
            raise KeyringUnavailableError(f"Keyring store failed: {exc}") from exc
        if proc.returncode != 0:
            err = (proc.stderr or "").strip() or "secret-tool store returned non-zero exit status"
            raise KeyringUnavailableError(f"Keyring store failed: {err}")

    def lookup_secret(self, account_key: str) -> str | None:
        """Look up a stored secret; returns None if not present."""
        self.ensure_available()
        try:
            proc = self._runner(
                [
                    "secret-tool",
                    "lookup",
                    "service",
                    SERVICE_NAME,
                    "account",
                    account_key,
                ],
                timeout=SECRET_TOOL_TIMEOUT,
            )
        except Exception as exc:
            raise KeyringUnavailableError(f"Keyring lookup failed: {exc}") from exc
        if proc.returncode != 0:
            return None
        value = (proc.stdout or "").rstrip("\r\n")
        return value if value else None

    def clear_secret(self, account_key: str) -> None:
        """Remove a stored secret from the keyring (idempotent)."""
        self.ensure_available()
        try:
            self._runner(
                [
                    "secret-tool",
                    "clear",
                    "service",
                    SERVICE_NAME,
                    "account",
                    account_key,
                ],
                timeout=SECRET_TOOL_TIMEOUT,
            )
        except Exception as exc:
            raise KeyringUnavailableError(f"Keyring clear failed: {exc}") from exc

    def save_client_config(self, client_id: str = "", client_secret: str | None = None) -> dict[str, str]:
        """Persist OAuth client_id and optional client_secret independently from user sessions."""
        existing = self.load_client_config()
        next_id = client_id.strip() if isinstance(client_id, str) and client_id.strip() else existing.get("client_id", "")
        if client_secret is None:
            next_secret = existing.get("client_secret", "")
        else:
            next_secret = client_secret.strip()
        cfg = {"client_id": next_id, "client_secret": next_secret}
        self.store_secret(
            CLIENT_CONFIG_ACCOUNT,
            json.dumps(cfg, separators=(",", ":")),
            "Dayflow OAuth Client Config",
        )
        if client_secret is not None:
            if next_secret:
                self.store_secret(LEGACY_SECRET_ACCOUNT, next_secret, "Dayflow OAuth Client Secret")
            else:
                self.clear_secret(LEGACY_SECRET_ACCOUNT)
        return cfg

    def load_client_config(self) -> dict[str, str]:
        """Load saved OAuth client_id and client_secret (migrating legacy keys or env vars if needed)."""
        raw = self.lookup_secret(CLIENT_CONFIG_ACCOUNT)
        cfg = {"client_id": "", "client_secret": ""}
        if raw:
            try:
                parsed = json.loads(raw)
                if isinstance(parsed, dict):
                    cfg["client_id"] = str(parsed.get("client_id") or "").strip()
                    cfg["client_secret"] = str(parsed.get("client_secret") or "").strip()
            except json.JSONDecodeError:
                pass
        if not cfg["client_secret"]:
            legacy_sec = self.lookup_secret(LEGACY_SECRET_ACCOUNT)
            if legacy_sec:
                cfg["client_secret"] = legacy_sec.strip()
        if not cfg["client_id"]:
            env_id = os.environ.get("NOCTALIA_GOOGLE_CLIENT_ID", "").strip()
            if env_id:
                cfg["client_id"] = env_id
        if not cfg["client_secret"]:
            env_sec = os.environ.get("NOCTALIA_GOOGLE_CLIENT_SECRET", "").strip()
            if env_sec:
                cfg["client_secret"] = env_sec
        return cfg

    def save_client_secret(self, client_secret: str) -> None:
        """Save or clear the optional OAuth client secret."""
        cleaned = client_secret.strip()
        self.save_client_config(client_secret=cleaned)

    def load_client_secret(self) -> str:
        """Return stored OAuth client secret, or empty string if none."""
        return self.load_client_config().get("client_secret", "")

    def _load_accounts_index(self) -> dict[str, Any]:
        raw = self.lookup_secret(ACCOUNTS_INDEX_ACCOUNT)
        if raw:
            try:
                parsed = json.loads(raw)
                if isinstance(parsed, dict):
                    accts = [str(e).strip().lower() for e in parsed.get("accounts", []) if isinstance(e, str) and e.strip()]
                    active = str(parsed.get("active_email") or "").strip().lower()
                    if active and active not in accts:
                        accts.insert(0, active)
                    if not active and accts:
                        active = accts[0]
                    return {"active_email": active, "accounts": accts}
            except json.JSONDecodeError:
                pass

        legacy_raw = self.lookup_secret(LEGACY_TOKEN_ACCOUNT)
        if legacy_raw:
            try:
                legacy = json.loads(legacy_raw)
                if isinstance(legacy, dict) and legacy.get("refresh_token"):
                    raw_email = legacy.get("email")
                    email_key = _normalize_email_key(raw_email) if isinstance(raw_email, str) and raw_email.strip() else "default@google.local"
                    self.store_secret(
                        f"{TOKEN_PREFIX}{email_key}",
                        json.dumps(legacy, separators=(",", ":")),
                        f"Dayflow Token ({email_key})",
                    )
                    idx = {"active_email": email_key, "accounts": [email_key]}
                    self._save_accounts_index(idx)
                    return idx
            except json.JSONDecodeError:
                pass
        return {"active_email": "", "accounts": []}

    def _save_accounts_index(self, index_data: dict[str, Any]) -> None:
        self.store_secret(
            ACCOUNTS_INDEX_ACCOUNT,
            json.dumps(index_data, separators=(",", ":")),
            "Dayflow Accounts Index",
        )

    def save_token_bundle(self, bundle: dict[str, Any]) -> None:
        """Persist an account OAuth token bundle and mark that account as active."""
        raw_email = bundle.get("email")
        has_explicit_email = isinstance(raw_email, str) and bool(raw_email.strip())
        email_key = _normalize_email_key(raw_email) if has_explicit_email else "default@google.local"
        stored = dict(bundle)
        if has_explicit_email:
            stored["email"] = email_key
        encoded = json.dumps(stored, separators=(",", ":"))
        self.store_secret(
            f"{TOKEN_PREFIX}{email_key}",
            encoded,
            f"Dayflow OAuth Session ({email_key})",
        )
        self.store_secret(LEGACY_TOKEN_ACCOUNT, encoded, "Dayflow OAuth Session")
        if isinstance(stored.get("client_id"), str) and stored["client_id"].strip():
            self.save_client_config(client_id=stored["client_id"].strip())
        idx = self._load_accounts_index()
        if email_key not in idx["accounts"]:
            idx["accounts"].append(email_key)
        idx["active_email"] = email_key
        self._save_accounts_index(idx)

    def load_token_bundle(self, email: str = "") -> dict[str, Any] | None:
        """Load the active (or specified) account token bundle from the keyring."""
        idx = self._load_accounts_index()
        target = _normalize_email_key(email) if email.strip() else idx.get("active_email", "")
        if target:
            raw = self.lookup_secret(f"{TOKEN_PREFIX}{target}")
            if raw:
                try:
                    parsed = json.loads(raw)
                    if isinstance(parsed, dict):
                        return parsed
                except json.JSONDecodeError:
                    return None
        raw_legacy = self.lookup_secret(LEGACY_TOKEN_ACCOUNT)
        if not raw_legacy:
            return None
        try:
            parsed = json.loads(raw_legacy)
        except json.JSONDecodeError:
            return None
        return parsed if isinstance(parsed, dict) else None

    def list_accounts(self) -> tuple[str, list[dict[str, Any]]]:
        """Return (active_email, list_of_account_summaries) from the keyring."""
        idx = self._load_accounts_index()
        active = idx.get("active_email", "")
        summaries: list[dict[str, Any]] = []
        for email_key in idx.get("accounts", []):
            bundle = self.load_token_bundle(email_key)
            if not isinstance(bundle, dict):
                continue
            has_refresh = isinstance(bundle.get("refresh_token"), str) and bool(bundle.get("refresh_token"))
            needs_reauth = bool(bundle.get("needs_reauth")) or not has_refresh
            summaries.append({
                "email": email_key,
                "name": str(bundle.get("name") or ""),
                "picture": str(bundle.get("picture") or ""),
                "active": email_key == active,
                "connected": has_refresh and not bool(bundle.get("needs_reauth")),
                "needs_reauth": needs_reauth,
            })
        return active, summaries

    def set_active_account(self, email: str) -> dict[str, Any] | None:
        """Switch the active Google account in the keyring index."""
        email_key = _normalize_email_key(email)
        idx = self._load_accounts_index()
        if email_key not in idx.get("accounts", []):
            return None
        bundle = self.load_token_bundle(email_key)
        if not isinstance(bundle, dict):
            return None
        idx["active_email"] = email_key
        self._save_accounts_index(idx)
        self.store_secret(
            LEGACY_TOKEN_ACCOUNT,
            json.dumps(bundle, separators=(",", ":")),
            "Dayflow OAuth Session",
        )
        return bundle

    def clear_account(self, email: str = "") -> str:
        """Remove one account bundle from keyring and switch active_email to next available account."""
        idx = self._load_accounts_index()
        target = _normalize_email_key(email) if email.strip() else idx.get("active_email", "")
        if target:
            self.clear_secret(f"{TOKEN_PREFIX}{target}")
            idx["accounts"] = [e for e in idx.get("accounts", []) if e != target]
        next_active = idx["accounts"][0] if idx["accounts"] else ""
        idx["active_email"] = next_active
        if idx["accounts"]:
            self._save_accounts_index(idx)
            next_bundle = self.load_token_bundle(next_active)
            if isinstance(next_bundle, dict):
                self.store_secret(
                    LEGACY_TOKEN_ACCOUNT,
                    json.dumps(next_bundle, separators=(",", ":")),
                    "Dayflow OAuth Session",
                )
        else:
            self.clear_secret(ACCOUNTS_INDEX_ACCOUNT)
            self.clear_secret(LEGACY_TOKEN_ACCOUNT)
        return next_active

    def clear_all(self, keep_client_config: bool = False) -> None:
        """Wipe all stored Google account sessions (and optionally client credentials)."""
        idx = self._load_accounts_index()
        for email_key in idx.get("accounts", []):
            self.clear_secret(f"{TOKEN_PREFIX}{email_key}")
        self.clear_secret(ACCOUNTS_INDEX_ACCOUNT)
        self.clear_secret(LEGACY_TOKEN_ACCOUNT)
        if not keep_client_config:
            self.clear_secret(CLIENT_CONFIG_ACCOUNT)
            self.clear_secret(LEGACY_SECRET_ACCOUNT)
