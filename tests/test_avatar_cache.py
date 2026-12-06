"""Unit tests for local HTTPS Google profile avatar caching and 0600 permissions."""

import pathlib
import sys
import tempfile
import unittest

HELPER_DIR = pathlib.Path(__file__).resolve().parents[1] / "google-organizer" / "helper"
sys.path.insert(0, str(HELPER_DIR))

from avatar_cache import AvatarCache, account_hash  # noqa: E402

PNG_STUB = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"


class TestAvatarCache(unittest.TestCase):
    def test_ensure_avatar_downloads_with_0600_permissions_and_reuses_cache(self) -> None:
        downloads = 0

        def fake_get(url: str, _timeout: float):
            nonlocal downloads
            downloads += 1
            self.assertEqual(url, "https://lh3.googleusercontent.com/a/alice")
            return 200, PNG_STUB, {"content-type": "image/png"}

        with tempfile.TemporaryDirectory() as tmpdir:
            cache = AvatarCache(state_dir=tmpdir, http_get_bytes=fake_get)
            expected_name = account_hash("alice@gmail.com") + ".png"
            path1 = cache.ensure_avatar("Alice@Gmail.com", "https://lh3.googleusercontent.com/a/alice")
            self.assertTrue(path1.endswith(expected_name))
            file_path = pathlib.Path(path1)
            self.assertTrue(file_path.is_file())
            self.assertEqual(file_path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(downloads, 1)

            # Second call hits local disk cache without network request
            path2 = cache.ensure_avatar("alice@gmail.com", "https://lh3.googleusercontent.com/a/alice")
            self.assertEqual(path1, path2)
            self.assertEqual(downloads, 1)

            status = {
                "active_account": {"email": "alice@gmail.com", "picture": "https://lh3.googleusercontent.com/a/alice"},
                "accounts": [
                    {"email": "alice@gmail.com", "picture": "https://lh3.googleusercontent.com/a/alice"},
                    {"email": "offline@gmail.com", "picture": "http://insecure.example.com/pic.png"},
                ],
            }
            enriched = cache.attach_avatar_paths(status, fetch_missing=True)
            self.assertEqual(enriched["active_account"]["avatar_path"], path1)
            self.assertEqual(enriched["accounts"][1]["avatar_path"], "")

            cache.remove_avatar("alice@gmail.com")
            self.assertEqual(cache.get_cached_avatar_path("alice@gmail.com"), "")


if __name__ == "__main__":
    unittest.main()
