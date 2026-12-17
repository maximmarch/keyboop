#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-harness-tests.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
sources=(Sources/Keyboop/{WordCompletionIndex,NextWordIndex,LayoutData,ExtraWords,PredictionPhrase,PredictiveLocalModel,WordCompletionRequest,PredictionReferenceIndex,PersonalPredictionStore,PredictionDecision,PredictionAlternatives,PredictionComparison,PredictionUsage}.swift)
swiftc -O -swift-version 5 -module-cache-path "$work/modules" \
  "${sources[@]}" Tests/PredictionEval/HarnessTests.swift -o "$work/harness-tests"
KEYBOOP_DATA_DIR="$PWD/Sources/Keyboop/Resources" "$work/harness-tests"
