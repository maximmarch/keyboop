#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -module-cache-path "$scratch/modules" Sources/Keyboop/PredictionUsage.swift Tests/PredictionUsage/main.swift -o "$scratch/tests"
"$scratch/tests"

swiftc -swift-version 5 -module-cache-path "$scratch/modules" \
  Sources/Keyboop/{WordCompletionIndex,NextWordIndex,PredictionPhrase,PredictionStyle,PredictionReferenceIndex,PersonalPredictionStore,RussianMorphology,PredictionRanker,PredictionDecision,PredictionUsage,L10n,PredictionUsageView}.swift \
  Tests/PredictionUsage/ui_test.swift -o "$scratch/ui_tests"
"$scratch/ui_tests"
