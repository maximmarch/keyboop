#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d /tmp/keyboop-browser.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "$work/modules" Sources/Keyboop/{SiteRuleStore,WebsiteContextProvider}.swift Tests/BrowserContext/main.swift -o "$work/check"
"$work/check" "$work"
