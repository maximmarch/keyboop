#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-exception-startup.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" \
  Sources/Keyboop/{ExceptionStore,ExtraWords}.swift Tests/ExceptionStartup/main.swift -o "$work/test"
HOME="$work" CFFIXED_USER_HOME="$work" "$work/test"
