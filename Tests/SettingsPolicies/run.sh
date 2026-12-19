#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" Sources/Keyboop/{LoginItemPolicy,ModelDownloadSelection,VoiceHotkeyDiagnostic}.swift \
    Tests/SettingsPolicies/main.swift -o "$work/hotkey"
"$work/hotkey"
frameworks="$PWD/vendor/sparkle"
if [[ -d "$frameworks/Sparkle.framework" ]]; then
    xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" -F "$frameworks" \
        -Xlinker -rpath -Xlinker "$frameworks" Sources/Keyboop/UpdaterController.swift \
        Tests/SettingsPolicies/Updater/main.swift -o "$work/update"
    python3 script/test-update-config.py --probe "$work/update" UpdateConfigurationTests.test_feed_scheme_and_port
    "$work/update"
else
    echo 'Sparkle integration requires prepared bundle dependencies'
fi
