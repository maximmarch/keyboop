#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d /tmp/keyboop-settings-modes.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" \
    Sources/Keyboop/{L10n,SettingsNavigation}.swift Tests/SettingsModes/main.swift -o "$work/settings"
"$work/settings"
