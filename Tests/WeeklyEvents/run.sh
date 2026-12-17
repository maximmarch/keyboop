#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-weekly-events.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Same-file extension seeds the visible overlay without creating a panel, loading
# models or reading any real field. Production acceptance and undo run unchanged.
cat Sources/Keyboop/WordCompletion.swift Tests/WeeklyEvents/Overlay.swift > "$work/WordCompletion.swift"
xcrun swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$work/modules}" \
    Sources/Keyboop/{KeystrokeBuffer,UndoLearner,PredictionUsage,RussianMorphology,PredictionRanker,PredictionDecision,PredictionReferenceIndex,WordCompletionIndex,WordCompletionRequest,NextWordIndex,LayoutData,ExtraWords,PredictionPhrase,PredictiveLocalModel,ReplyMessageText,PersonalPredictionStore,SystemWordRecognizer,SymmetricDeleteIndex,PredictionAlternatives,PredictionStyle,GapPrediction}.swift \
    "$work/WordCompletion.swift" Tests/WeeklyEvents/{Boundaries,Editor,main}.swift -o "$work/test"
"$work/test" "$work"
