#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-ranker-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

swiftc -O -swift-version 5 -module-cache-path "$test_dir/modules" \
  Sources/Keyboop/WordCompletionIndex.swift \
  Sources/Keyboop/NextWordIndex.swift \
  Sources/Keyboop/PredictionReferenceIndex.swift \
  Sources/Keyboop/PersonalPredictionStore.swift \
  Sources/Keyboop/PredictionDecision.swift \
  Sources/Keyboop/PredictionPhrase.swift \
  Sources/Keyboop/PredictionStyle.swift \
  Sources/Keyboop/RussianMorphology.swift \
  Sources/Keyboop/PredictionRanker.swift \
  Tests/PredictionRanker/main.swift \
  -o "$test_dir/tests"

KEYBOOP_DATA_DIR="$PWD/Sources/Keyboop/Resources" "$test_dir/tests"
