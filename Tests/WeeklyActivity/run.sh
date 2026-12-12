#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/activity.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -O -swift-version 5 -module-cache-path "$work/modules" \
    Sources/Keyboop/WeeklyActivity.swift Tests/WeeklyActivity/main.swift -o "$work/check"
"$work/check"
