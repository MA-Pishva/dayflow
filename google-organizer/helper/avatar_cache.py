"""Local HTTPS profile picture downloader and 0600 cache for Google account avatars."""

import hashlib
import os
import pathlib
import ssl
from typing import Any, Callable
import urllib.error
import urllib.request

AVATARS_DIRNAME = "avatars"
MAX_AVATAR_BYTES = 2 * 1024 * 1024


def account_hash(email: str) -> str:
    """Return a deterministic 16-hex-char SHA-256 prefix for an email address."""
    cleaned = email.strip().lower()
    return hashlib.sha256(cleaned.encode("utf-8")).hexdigest()[:16]


def _default_http_get_bytes(url: str, timeout: float = 10.0) -> tuple[int, bytes, dict[str, str]]:
    """Download binary image bytes over HTTPS with strict TLS verification and size cap."""
    req = urllib.request.Request(url, headers={"Accept": "image/*"}, method="GET")
    ctx = ssl.create_default_context()
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            raw = resp.read(MAX_AVATAR_BYTES + 1)
            if len(raw) > MAX_AVATAR_BYTES:
                return 413, b"", {}
            headers = {k.lower(): v for k, v in resp.headers.items()}
            return int(resp.status), raw, headers
    except urllib.error.HTTPError as exc:
        return int(exc.code), b"", {}
    except Exception:
        return 0, b"", {}


def _detect_extension(raw: bytes, content_type: str = "") -> str:
    ctype = content_type.lower()
    if raw.startswith(b"\x89PNG\r\n\x1a\n") or "image/png" in ctype:
        return ".png"
    if raw.startswith(b"\xff\xd8\xff") or "image/jpeg" in ctype or "image/jpg" in ctype:
        return ".jpg"
    if raw.startswith(b"RIFF") and b"WEBP" in raw[:16]:
        return ".webp"
    return ".png"


class AvatarCache:
    """Manages local 0600 profile picture files under <state_dir>/avatars/."""

    def __init__(
        self,
        state_dir: str | pathlib.Path | None,
        http_get_bytes: Callable[[str, float], tuple[int, bytes, dict[str, str]]] = _default_http_get_bytes,
    ) -> None:
        self._state_dir = pathlib.Path(state_dir) if state_dir else None
        self._http_get = http_get_bytes

    def _avatars_dir(self) -> pathlib.Path | None:
        if self._state_dir is None:
            return None
        return self._state_dir / AVATARS_DIRNAME

    def get_cached_avatar_path(self, email: str) -> str:
        """Return absolute path to cached avatar file if present on disk, else empty string."""
        base = self._avatars_dir()
        cleaned = email.strip().lower()
        if base is None or not cleaned or cleaned == "default@google.local" or not base.exists():
            return ""
        digest = account_hash(cleaned)
        for ext in (".png", ".jpg", ".webp"):
            candidate = base / f"{digest}{ext}"
            try:
                if candidate.is_file() and candidate.stat().st_size > 0:
                    return str(candidate)
            except OSError:
                continue
        return ""

    def ensure_avatar(self, email: str, picture_url: str, force: bool = False) -> str:
        """Ensure avatar is cached locally; downloads over HTTPS if missing or force=True."""
        base = self._avatars_dir()
        cleaned_email = email.strip().lower()
        cleaned_url = picture_url.strip()
        if base is None or not cleaned_email or cleaned_email == "default@google.local":
            return ""
        if not force:
            existing = self.get_cached_avatar_path(cleaned_email)
            if existing:
                return existing
        if not cleaned_url.startswith("https://") or len(cleaned_url) > 2048:
            return self.get_cached_avatar_path(cleaned_email)

        status, raw, headers = self._http_get(cleaned_url, 10.0)
        if status != 200 or not raw:
            return self.get_cached_avatar_path(cleaned_email)

        ext = _detect_extension(raw, headers.get("content-type", ""))
        digest = account_hash(cleaned_email)
        base.mkdir(parents=True, exist_ok=True)
        try:
            os.chmod(base, 0o700)
        except OSError:
            pass

        self.remove_avatar(cleaned_email)
        target = base / f"{digest}{ext}"
        tmp_path = base / f"{digest}{ext}.tmp"
        try:
            tmp_path.write_bytes(raw)
            os.chmod(tmp_path, 0o600)
            os.replace(tmp_path, target)
            os.chmod(target, 0o600)
            return str(target)
        except OSError:
            try:
                if tmp_path.exists():
                    os.unlink(tmp_path)
            except OSError:
                pass
            return ""

    def remove_avatar(self, email: str) -> None:
        """Delete cached avatar file(s) for a specific account."""
        base = self._avatars_dir()
        cleaned = email.strip().lower()
        if base is None or not cleaned or not base.exists():
            return
        digest = account_hash(cleaned)
        for ext in (".png", ".jpg", ".webp"):
            candidate = base / f"{digest}{ext}"
            if candidate.exists():
                try:
                    os.unlink(candidate)
                except OSError:
                    pass

    def clear_all(self) -> None:
        """Delete all cached avatar files."""
        base = self._avatars_dir()
        if base is None or not base.exists():
            return
        for entry in base.iterdir():
            if entry.is_file():
                try:
                    os.unlink(entry)
                except OSError:
                    pass

    def attach_avatar_paths(self, status_payload: dict[str, Any], fetch_missing: bool = False) -> dict[str, Any]:
        """Enrich active_account and accounts entries in a status dict with avatar_path."""
        accounts = status_payload.get("accounts")
        path_by_email: dict[str, str] = {}
        if isinstance(accounts, list):
            for acct in accounts:
                if not isinstance(acct, dict):
                    continue
                em = str(acct.get("email") or "").strip().lower()
                pic = str(acct.get("picture") or "").strip()
                if fetch_missing and pic:
                    local_path = self.ensure_avatar(em, pic, force=False)
                else:
                    local_path = self.get_cached_avatar_path(em)
                acct["avatar_path"] = local_path
                if em:
                    path_by_email[em] = local_path

        active = status_payload.get("active_account")
        if isinstance(active, dict):
            em = str(active.get("email") or "").strip().lower()
            pic = str(active.get("picture") or "").strip()
            if em in path_by_email:
                active["avatar_path"] = path_by_email[em]
            elif fetch_missing and pic:
                active["avatar_path"] = self.ensure_avatar(em, pic, force=False)
            else:
                active["avatar_path"] = self.get_cached_avatar_path(em)
        return status_payload
