#!/bin/bash
set -euo pipefail

[[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: $0 /path/to/Keyboop.app [arm64|universal]" >&2; exit 2; }
app=$1
architecture=${2:-arm64}
fail() { echo "FAIL: $*" >&2; exit 1; }
require() { [[ -f "$1" && -s "$1" ]] || fail "missing resource: ${1##*/}"; }
plist="$app/Contents/Info.plist"
main="$app/Contents/MacOS/Keyboop"
host="$app/Contents/Helpers/KeyboopNativeHost"
resources="$app/Contents/Resources"
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
sage="$app/Contents/Helpers/sage"
llama="$app/Contents/Helpers/llama"
ort="libonnxruntime.1.22.1.dylib"
[[ -d "$app" && "$app" == *.app ]] || fail "expected an app bundle"
[[ -f "$main" && -x "$main" ]] || fail "missing Keyboop executable"
[[ -f "$host" && -x "$host" ]] || fail "missing Native Host"
plutil -lint "$plist"
read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ "$(read_key CFBundleExecutable)" == Keyboop ]] || fail "incorrect CFBundleExecutable"
case "$(read_key CFBundleIdentifier)" in
  ru.keyboop.app|ru.keyboop.app.dev) ;;
  *) fail "incorrect bundle identifier" ;;
esac
case "$architecture" in
  arm64) expected=arm64 ;;
  universal) expected="arm64 x86_64" ;;
  *) fail "invalid architecture expectation" ;;
esac
for binary in "$main" "$host" "$sparkle" "$sage/KeyboopSage" "$sage/libKeyboopGigaAM.dylib" "$sage/$ort"; do
  require "$binary"
  [[ -x "$binary" ]] || fail "not executable: ${binary##*/}"
  actual="$(lipo -archs "$binary" | tr ' ' '\n' | LC_ALL=C sort | paste -sd ' ' -)"
  if [[ "$binary" == "$sparkle" ]]; then
    [[ " $actual " == *" arm64 "* ]] || fail "unsupported Sparkle architecture: $actual"
    if [[ "$architecture" == universal ]]; then
      [[ " $actual " == *" x86_64 "* ]] || fail "missing Intel Sparkle slice"
    fi
  else
    [[ "$actual" == "$expected" ]] || fail "unexpected architecture: ${binary##*/} ($actual, expected $expected)"
  fi
done
[[ "$(read_key LSMinimumSystemVersion)" == 13.0 &&
   "$(read_key LSMinimumSystemVersionByArchitecture:arm64)" == 14.0 &&
   "$(read_key LSMinimumSystemVersionByArchitecture:x86_64)" == 13.0 ]] ||
  fail "incorrect deployment targets"
[[ "$(read_key LSUIElement)" == true ]] || fail "LSUIElement must be enabled"
for key in CFBundleShortVersionString CFBundleVersion NSMicrophoneUsageDescription NSAudioCaptureUsageDescription; do
  [[ -n "$(read_key "$key")" ]] || fail "missing metadata: $key"
done
if read_key SUFeedURL >/dev/null 2>&1; then
  [[ -n "$(read_key SUPublicEDKey)" ]] || fail "missing metadata: SUPublicEDKey"
fi
for resource in AppIcon.icns models-catalog.json gigaam-onnx-catalog.json trigrams_en.json trigrams_ru.json \
    gigaam-stream/{prepare.sh,prepare_gigaam_stream.py,check_gigaam_stream.py,gigaam_stream_coreml.py,probe.wav} \
    gigaam-stream/{gigaam-stream-requirements.txt,gigaam-stream-coreml-requirements.txt} \
    typo_rules.json words_en.json words_ru.json word_frequencies.json next_words.json next_words_weighted.json infill_words.json \
    completion_dictionary_ru.json morphology_ru_v1.json Extensions/chrome/{manifest.json,background.js,popup.js,popup.html} \
    Extensions/chrome/icons/{icon-16,icon-48,icon-128}.png THIRD_PARTY.md LICENSE Licenses/Versions.txt \
    Licenses/{Sparkle,transcribe.cpp,ggml,silero_vad,miniz,keyswitcher,onnxruntime}/LICENSE \
    Licenses/transcribe.cpp/THIRD-PARTY-LICENSES.md Licenses/{ggml,silero_vad,miniz}/UPSTREAM \
    Licenses/onnxruntime/ThirdPartyNotices.txt Licenses/wordfreq/NOTICE.md \
    Licenses/CreativeCommons/{CC-BY-4.0,CC-BY-SA-4.0,CC-BY-SA-3.0,CC0-1.0}.txt \
    Licenses/CreativeCommons/CC-BY-2.0-FR.html; do
  require "$resources/$resource"
done
stream_weights="$(find "$resources/gigaam-stream" \( -name 'prebuilt-*' -o -name '*.onnx' -o -name '*.mlpackage' -o -name '*.mlmodelc' -o -name '*.safetensors' \) -print -quit)"
[[ -z "$stream_weights" ]] || fail "streaming model weights belong in Application Support: $stream_weights"
if [[ -f "$resources/Licenses/llama.cpp/LICENSE" ]]; then
  require "$resources/Licenses/llama.cpp/LICENSE"
else
  for name in LLAMA_CPP_LICENSE LLAMA_CPP_VENDORS_LICENSE CPP_HTTPLIB_LICENSE DLPACK_LICENSE \
              FMT_LICENSE JSON_LICENSE.MIT METAL_CPP_LICENSE.txt PICOJSON_LICENSE XGRAMMAR_LICENSE XGRAMMAR_NOTICE; do
    require "$resources/Licenses/llama.cpp/$name"
  done
fi
python3 - "$resources/gigaam-onnx-catalog.json" <<'PY'
import json, re, sys
from pathlib import Path

def validate_asset(asset):
    if not (isinstance(asset["path"], str) and asset["path"] and asset["size"] > 0
            and re.fullmatch(r"[0-9a-f]{64}", asset["sha256"])):
        raise ValueError("incomplete model asset")

try:
    entries = json.loads(Path(sys.argv[1]).read_bytes())
    by_id = {entry["id"]: entry for entry in entries}
    if len(by_id) != len(entries): raise ValueError("duplicate model ID")
    families = {
        "gigaam-v4-e2e-rnnt": ("files", ("encoder", "advance", "tokenizer")),
        "gigaam-multilingual-v2-e2e-rnnt": ("files", ("encoder", "advance", "tokenizer")),
        "gigaam-v4-e2e-rnnt-stream-640ms": ("streamingFiles", ("frontend", "encoder", "decoder", "joint", "tokenizer")),
    }
    base = "gigaam-multilingual-v2-e2e-rnnt"
    for suffix, recipe in [("", "onnx"), ("-coreml", "coreML")]:
        entry = by_id[base + "-stream-640ms" + suffix]
        if entry["preparedStream"] != recipe or entry["languages"] != by_id[base]["languages"]:
            raise ValueError("invalid Multilingual streaming recipe or language order")
    for family, (key, roles) in families.items():
        for suffix in ("", "-coreml"):
            entry = by_id[family + suffix]
            files = entry[key]
            if not entry["repository"] or not re.fullmatch(r"[0-9a-f]{40}", entry["revision"]):
                raise ValueError("missing model repository or revision")
            for role in roles: validate_asset(files[role])
            if suffix:
                for role in ("manifest", "weights"): validate_asset(files["coreML"][role])
except (ValueError, KeyError, TypeError) as error:
    sys.exit(f"FAIL: invalid GigaAM catalog: {error}")
PY

for arch in $expected; do
  runtime="$llama"
  [[ "$arch" != x86_64 ]] || runtime="$llama/x86_64"
  require "$runtime/llama-server"
  [[ -x "$runtime/llama-server" ]] || fail "not executable: llama-server"
  lipo "$runtime/llama-server" -verify_arch "$arch" || fail "incorrect llama-server architecture"
  # Verify the adjacent runtime dependencies of the server and its libraries, including versioned symlinks.
  shopt -s nullglob
  llama_binaries=("$runtime/llama-server" "$runtime"/*.dylib "$runtime"/*.so)
  dependencies="$(otool -arch "$arch" -L "${llama_binaries[@]}")" || fail "cannot inspect llama libraries ($arch)"
  while read -r dep; do
    [[ -z "$dep" ]] || require "$runtime/${dep##*/}"
  done < <(awk '$1 ~ /^@(rpath|loader_path|executable_path)\// { print $1 }' <<< "$dependencies" | sort -u)
  codesign --verify --strict "$runtime/llama-server"
  for binary in "$sage/KeyboopSage" "$sage/libKeyboopGigaAM.dylib"; do
    dependencies="$(otool -arch "$arch" -L "$binary")"
    [[ "$dependencies" == *"@rpath/$ort "* ]] || fail "missing ONNX Runtime dependency in ${binary##*/}"
  done
  symbols="$(nm -arch "$arch" -gjU "$sage/libKeyboopGigaAM.dylib")"
  for symbol in open open_coreml close run run_with_language_mask set_predictor abort \
                stream_open stream_close stream_begin stream_begin_with_language_mask stream_compile_encoder stream_feed stream_finish stream_reset stream_abort stream_set_predictor; do
    grep -Fxq "_keyboop_gigaam_$symbol" <<< "$symbols" || fail "missing GigaAM entry point: $symbol"
  done
done
otool -L "$main" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle'
otool -L "$host"
for binary in "$host" "$sage/KeyboopSage" "$sage/libKeyboopGigaAM.dylib" "$sage/$ort"; do
  codesign --verify --strict "$binary"
done
codesign --verify --deep --strict --verbose=2 "$app"
echo "PASS: $(read_key CFBundleIdentifier) $(read_key CFBundleShortVersionString) ($(read_key CFBundleVersion)), $expected"
