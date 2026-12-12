#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-dictionary-selection.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$work/modules}" \
    Sources/Keyboop/{SelectionText,SageCorrectionText,TypographyContextAnalyzer,TypographyRule}.swift \
    Tests/PersonalDictionary/Selection/main.swift -o "$work/test"
"$work/test"
