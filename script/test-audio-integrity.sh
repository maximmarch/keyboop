#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library -module-cache-path "$work/modules" \
    Sources/Keyboop/{ApplicationTermination,AudioImportCore,VoiceRecognitionJob,LivePauseChunker,CallRecordingCore,CallRecorder,AudioImporter,SystemVolume}.swift \
    Tests/AudioIntegrity/*.swift -o "$work/test"
TMPDIR="$work/" "$work/test"
