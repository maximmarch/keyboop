#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-weekly-ui.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" \
  Sources/Keyboop/{WeeklyActivity,WeeklyActivityView}.swift \
  Tests/WeeklyUI/main.swift -o "$work/ui"
"$work/ui"
