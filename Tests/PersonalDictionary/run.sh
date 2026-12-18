#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-dictionary.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -O -swift-version 5 -module-cache-path "$work/modules" \
    Sources/Keyboop/{PredictionStorage,PersonalDictionary,VoiceDictionary}.swift \
    Tests/PersonalDictionary/main.swift -o "$work/keyboop-dictionary-$$"
"$work/keyboop-dictionary-$$" "$work"
