#!/bin/bash
# Replay a fixed RU/EN holdout with the app's actual dictionary router and alternative ranking.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-choices.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -O -module-cache-path "$work/modules" \
  Sources/Keyboop/{WordCompletionIndex,NextWordIndex,LayoutData,ExtraWords,PredictionPhrase,PredictionStyle,PredictionReferenceIndex,PersonalPredictionStore,RussianMorphology,PredictionRanker,PredictionDecision,PredictionAlternatives,PredictionUsage}.swift \
  Tests/PredictionChoices/*.swift -o "$work/replay"
KEYBOOP_DATA_DIR="$PWD/Sources/Keyboop/Resources" "$work/replay"
