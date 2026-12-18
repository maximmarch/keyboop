#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-exception-startup.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
# macOS can still use the shared preferences daemon with CFFIXED_USER_HOME.
# A unique executable name gives this first-launch test its own defaults domain.
binary="$work/${work##*/}"
xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" \
  Sources/Keyboop/{ExceptionStore,ExtraWords}.swift Tests/ExceptionStartup/main.swift -o "$binary"
HOME="$work" CFFIXED_USER_HOME="$work" "$binary"
