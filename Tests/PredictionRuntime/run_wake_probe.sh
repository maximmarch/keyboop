#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bundle="${1:?Pass Keyboop.app and the path to Qwen3 0.6B Base Q4_K_M}"
weights="${2:?Pass the path to Qwen3 0.6B Base Q4_K_M}"
test "$(shasum -a 256 "$weights" | awk '{print $1}')" = 218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492
tmp=$(mktemp -d /tmp/keyboop-wake.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/WakeProbe.app/Contents"
models="$tmp/home/Library/Application Support/Keyboop/prediction-models"
mkdir -p "$app/MacOS" "$app/Helpers" "$models"
cp -c "$weights" "$models/qwen3-0.6b-base-q4_k_m.gguf"
ditto "$bundle/Contents/Helpers/llama" "$app/Helpers/llama"
plutil -create xml1 "$app/Info.plist"
plutil -insert CFBundleExecutable -string WakeProbe "$app/Info.plist"
plutil -insert CFBundleIdentifier -string local.keyboop.wakeprobe "$app/Info.plist"
# Use the production pressure handler without putting the host under pressure.
cat Sources/Keyboop/PredictionRuntime.swift Tests/PredictionRuntime/WakeProbe.swift > "$tmp/WakeRuntime.swift"
swiftc -parse-as-library -swift-version 5 -module-cache-path "$tmp/modules" \
  Sources/Keyboop/{ModelStaging,PredictionStorage,PredictiveLocalModel,PredictionPhrase,WordCompletionIndex,WordCompletionRequest}.swift \
  "$tmp/WakeRuntime.swift" -o "$app/MacOS/WakeProbe"
KEYBOOP_PROBE_HOME="$tmp/home" HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" "$app/MacOS/WakeProbe"
