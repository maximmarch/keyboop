#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-boundary-tests.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
sources=(Sources/Keyboop/{WordCompletionIndex,NextWordIndex,LayoutData,ExtraWords,PredictionPhrase,PredictionStyle,PredictiveLocalModel,WordCompletionRequest,PredictionReferenceIndex,PersonalPredictionStore,RussianMorphology,PredictionRanker,PredictionDecision,PredictionAlternatives,PredictionComparison,PredictionUsage}.swift)
swiftc -swift-version 5 -module-cache-path "$work/modules" \
  "${sources[@]}" Tests/PredictionEval/Boundaries/main.swift -o "$work/harness-tests"
KEYBOOP_DATA_DIR="$PWD/Sources/Keyboop/Resources" "$work/harness-tests"
