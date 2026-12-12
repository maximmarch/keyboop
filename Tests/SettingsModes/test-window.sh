#!/bin/bash
# Full settings integration after preparing the same arm64 dependencies as build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d /tmp/keyboop-settings-window.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
transcribe="$PWD/vendor/transcribe.cpp/install-macos14"
sparkle="$PWD/vendor/sparkle"
app="$work/SettingsTest.app/Contents"
mkdir -p "$work/home/Library/Application Support" "$app/MacOS" "$app/Resources"
cp Resources/AppIcon.icns "$app/Resources/"
version="$(sed -n 's/.*<key>CFBundleShortVersionString<\/key> *<string>\([^<]*\)<\/string>.*/\1/p' build-app.sh | head -1)"
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>test.keyboop.settings.$(uuidgen)</string>
    <key>CFBundleExecutable</key><string>SettingsTest</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
# Use the real controllers with an alternate entry point. Never start AppDelegate.
sources=()
for file in Sources/Keyboop/*.swift; do
    if [[ "$file" != Sources/Keyboop/main.swift ]]; then sources+=("$file"); fi
done
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -whole-module-optimization -Onone -num-threads 4 \
    -module-cache-path "$work/modules" -import-objc-header Sources/Keyboop/transcribe-bridging.h \
    -I "$transcribe/include" -L "$transcribe/lib" \
    -ltranscribe -lggml -lggml-cpu -lggml-metal -lggml-base -lc++ -lm \
    -framework AppKit -framework Carbon -framework ServiceManagement -framework ApplicationServices -framework IOKit \
    -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework Metal -framework MetalKit \
    -framework Accelerate -framework Foundation -framework SwiftUI -Xlinker -weak_framework -Xlinker FoundationModels \
    -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker "$sparkle" \
    "${sources[@]}" Tests/SettingsModes/Window/main.swift -o "$app/MacOS/SettingsTest"
CFFIXED_USER_HOME="$work/home" HOME="$work/home" "$app/MacOS/SettingsTest"
