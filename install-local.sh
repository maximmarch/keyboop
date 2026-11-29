#!/bin/bash
# Build a fresh development application, verify it and restart its dedicated copy.
set -euo pipefail
cd "$(dirname "$0")"
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
KEYBOOP_BUILD_FRESH=1 bash build-app.sh | tee "$log"
bundle="$(LC_ALL=C sed -n 's/^Fresh development bundle: //p' "$log")"
[[ -n "$bundle" && -d "$bundle" ]] || { echo "Не найден путь к свежей сборке." >&2; exit 1; }
python3 script/install-dev-bundle.py "$bundle"
