#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-word-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
sources=(Sources/Keyboop/{WordCompletionIndex,NextWordIndex,LayoutData,ExtraWords,PredictionPhrase,PredictionStyle,PredictiveLocalModel,WordCompletionRequest,ReplyMessageText,PredictionReferenceIndex,PersonalPredictionStore,RussianMorphology,PredictionRanker,PredictionDecision,PredictionStorage,PersonalDictionary}.swift)
swiftc -O -swift-version 5 -module-cache-path "$test_dir/modules" \
  "${sources[@]}" Tests/WordCompletion/*.swift -o "$test_dir/tests"
KEYBOOP_DATA_DIR="$PWD/Sources/Keyboop/Resources" "$test_dir/tests"

swiftc -O -swift-version 5 -module-cache-path "$test_dir/modules" \
  Sources/Keyboop/{WordCompletionIndex,PredictionReferenceIndex,ReplyMessageText,ReplyChatSurface,ReplyMessageReader,ReplyMessageOCR,PredictionPhrase,WordCompletionRequest}.swift \
  Tests/ReplyMessages/main.swift -o "$test_dir/reply-tests"
"$test_dir/reply-tests"
python3 Tests/WordCompletion/test_import_dictionaries.py
