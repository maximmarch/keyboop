#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
swiftc -module-cache-path "$temporary/modules" \
  Sources/Keyboop/{ClipboardHistoryCore,ClipboardHistoryExport,ClipboardTransfer,VoiceClipDurations,VoiceHistoryArchive,VoiceHistory}.swift \
  Tests/VoiceHistory/*.swift -o "$temporary/test"
"$temporary/test"
swiftc -module-cache-path "$temporary/modules" Sources/Keyboop/VoiceClips.swift \
  Tests/VoiceHistory/ClipOwnership/main.swift -o "$temporary/clips"
"$temporary/clips"
