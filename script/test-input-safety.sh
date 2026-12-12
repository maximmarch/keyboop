#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$work/modules}" \
    Sources/Keyboop/{InputEventPolicy,KeystrokeBuffer,NumericTypoRule,TextEventUnits,TextWriteTarget,TextReplacer,CapsRemap,KeyboardLayoutCache,SecureInputPolicy,VoiceHoldBinding}.swift \
    Sources/Keyboop/{TypographyContextAnalyzer,TypographyEngine,TypographyRule}.swift \
    Tests/InputSafety/*.swift -o "$work/test"
"$work/test"
