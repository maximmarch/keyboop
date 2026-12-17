#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-prediction-modes.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$work/modules}" \
    Sources/Keyboop/{WordCompletionIndex,NextWordIndex,PredictionReferenceIndex,PersonalPredictionStore,RussianMorphology,PredictionRanker,PredictionDecision,PredictionPhrase,PredictionAlternatives,PredictionStyle,SystemWordRecognizer,SymmetricDeleteIndex}.swift \
    Tests/PredictionModes/{main,PolicyTests}.swift -o "$work/test"
"$work/test"
