#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-pilot-tests.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -module-cache-path "$work/modules" \
  Sources/Keyboop/{WordCompletionIndex,NextWordIndex,PredictionReferenceIndex,PersonalPredictionStore,RussianMorphology,PredictionRanker,PredictionDecision,PredictionPhrase,PredictionStyle,L10n,PredictionPilotControls}.swift \
  Tests/PredictionPilot/main.swift -o "$work/test"
"$work/test"
