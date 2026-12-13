#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-gap-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -O -swift-version 5 -module-cache-path "$scratch/modules" \
    Sources/Keyboop/{WordCompletionIndex,NextWordIndex,PredictionPhrase,GapPrediction}.swift \
    Tests/PredictionEval/GapEvaluation.swift Tests/GapPrediction/main.swift -o "$scratch/tests"
"$scratch/tests" "$scratch"
