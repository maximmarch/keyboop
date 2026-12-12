#!/bin/bash
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: $0 /path/to/arm64/Keyboop.app" >&2; exit 2; }
checker="$(dirname "$0")/check-app-bundle.sh"
"$checker" "$1"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
candidate="$scratch/Keyboop.app"
negative() {
  local label=$1 expected=$2 output
  shift 2
  rm -rf "$candidate"
  ditto "$bundle" "$candidate"
  "$@"
  if output="$("$checker" "$candidate" 2>&1)"; then
    echo "FAIL: checker accepted $label" >&2
    exit 1
  fi
  [[ "$output" == *"$expected"* ]] || { echo "$output" >&2; exit 1; }
  echo "PASS: rejected $label"
}
bundle=$1
break_signature() { printf 'tampered\n' >> "$candidate/Contents/Resources/models-catalog.json"; }
negative 'missing executable' 'missing Keyboop executable' rm "$candidate/Contents/MacOS/Keyboop"
negative 'missing Native Host' 'missing Native Host' rm "$candidate/Contents/Helpers/KeyboopNativeHost"
negative 'incorrect executable name' 'incorrect CFBundleExecutable' /usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable Other' "$candidate/Contents/Info.plist"
wrong_architecture() {
  printf 'int main(void) { return 0; }\n' | xcrun clang -arch x86_64 -x c - -o "$candidate/Contents/$1"
}
negative 'incorrect architecture' 'unexpected architecture' wrong_architecture MacOS/Keyboop
negative 'Intel-only llama-server' 'incorrect llama-server architecture' wrong_architecture Helpers/llama/llama-server
negative 'missing resource' 'missing resource: trigrams_ru.json' rm "$candidate/Contents/Resources/trigrams_ru.json"
remove_and_sign() {
  rm "$candidate/$1"
  codesign --force --sign - --timestamp=none --preserve-metadata=entitlements "$candidate" >/dev/null 2>&1
  codesign --verify --deep --strict "$candidate"
}
negative 'signed bundle without GigaAM' 'missing resource: libKeyboopGigaAM.dylib' remove_and_sign Contents/Helpers/sage/libKeyboopGigaAM.dylib
negative 'missing SAGE' 'missing resource: KeyboopSage' rm "$candidate/Contents/Helpers/sage/KeyboopSage"
negative 'missing ONNX Runtime' 'missing resource: libonnxruntime.1.22.1.dylib' rm "$candidate/Contents/Helpers/sage/libonnxruntime.1.22.1.dylib"
negative 'missing llama.cpp' 'missing resource: llama-server' rm "$candidate/Contents/Helpers/llama/llama-server"
negative 'wrong GigaAM binary' 'missing GigaAM entry point' cp "$candidate/Contents/Helpers/sage/KeyboopSage" "$candidate/Contents/Helpers/sage/libKeyboopGigaAM.dylib"
negative 'missing GigaAM catalog' 'missing resource: gigaam-onnx-catalog.json' rm "$candidate/Contents/Resources/gigaam-onnx-catalog.json"
drop_gpu_weights() {
  python3 - "$candidate/Contents/Resources/gigaam-onnx-catalog.json" <<'PY'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
entries = json.loads(p.read_text())
del next(e for e in entries if e["id"] == "gigaam-v4-e2e-rnnt-coreml")["files"]["coreML"]["weights"]
p.write_text(json.dumps(entries))
PY
}
negative 'catalog without Core ML encoder weights' 'invalid GigaAM catalog' drop_gpu_weights
negative 'missing prediction dictionary' 'missing resource: next_words.json' rm "$candidate/Contents/Resources/next_words.json"
negative 'signed bundle without Sparkle notice' 'missing resource: LICENSE' remove_and_sign Contents/Resources/Licenses/Sparkle/LICENSE
negative 'missing data attribution' 'missing resource: NOTICE.md' rm "$candidate/Contents/Resources/Licenses/wordfreq/NOTICE.md"
negative 'damaged seal' 'resource' break_signature
