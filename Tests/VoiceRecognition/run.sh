#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-voice-jobs.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
swiftc -O -swift-version 5 -module-cache-path "$test_dir/modules" \
  Sources/Keyboop/{AudioDevices,MicVolume,AudioRecorder,AudioImportCore,VoiceRecognitionJob,VoiceDeliveryQueue,WhisperGhosts}.swift Tests/VoiceRecognition/*.swift -o "$test_dir/tests"
"$test_dir/tests"
