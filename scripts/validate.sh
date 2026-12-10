#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "=== 1. Verify Required Packaging Files ==="
for rel in LICENSE README.md google-organizer/LICENSE google-organizer/plugin.toml google-organizer/translations/en.json; do
  if [[ ! -s "$ROOT_DIR/$rel" ]]; then
    echo "[ERROR] Missing or empty required file: $rel" >&2
    exit 1
  fi
  echo "[OK] $rel"
done

echo "=== 2. Validate JSON & TOML Manifests ==="
python3 -m json.tool "$ROOT_DIR/google-organizer/translations/en.json" >/dev/null
echo "[OK] google-organizer/translations/en.json"
python3 -c 'import tomllib; tomllib.load(open("google-organizer/plugin.toml", "rb"))'
echo "[OK] google-organizer/plugin.toml"
python3 - <<'PY'
import tomllib

with open("google-organizer/plugin.toml", "rb") as manifest_file:
    manifest = tomllib.load(manifest_file)

services = manifest.get("service")
if not isinstance(services, list) or not any(
    service.get("id") == "sync" and service.get("entry") == "service.luau"
    for service in services
):
    raise SystemExit("[ERROR] Noctalia sync service entry is missing")

setting_keys = {setting.get("key") for setting in manifest.get("setting", [])}
required_settings = {"client_id", "sync_interval_minutes", "confirm_delete"}
missing_settings = required_settings - setting_keys
if missing_settings:
    raise SystemExit(f"[ERROR] Missing Noctalia settings: {', '.join(sorted(missing_settings))}")

print("[OK] Noctalia service entry and settings schema")
PY

echo "=== 3. Run Python Unit & End-to-End Tests ==="
python3 -m unittest discover -v -s tests -p "test_*.py"

echo "=== 4. Scan for Accidental Secrets ==="
if grep -rnE '(AIza[0-9A-Za-z_-]{35}|ya29\.[0-9A-Za-z._-]+|GOCSPX-[0-9A-Za-z_-]+)' "$ROOT_DIR" --exclude-dir=.git --exclude-dir=tests --exclude=repomix-output.xml --exclude=secret.txt; then
  echo "[ERROR] Potential secret or token detected!" >&2
  exit 1
fi
echo "[OK] No hardcoded credentials found"

echo "=== 5. Run Noctalia Plugin Linter (if installed) ==="
if command -v noctalia >/dev/null 2>&1; then
  noctalia plugins lint "$ROOT_DIR/google-organizer"
else
  echo "[SKIP] noctalia binary not on PATH"
fi
