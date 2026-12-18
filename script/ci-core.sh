#!/bin/bash
# Run the macOS regression suites without installing the app or downloading models.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d /tmp/keyboop-ci-core.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
export TMPDIR="$work/"

run() {
    printf '\nRunning %s\n' "$*"
    "$@"
}
swift_suite() {
    local suite="$1"
    shift
    run xcrun swiftc -swift-version 5 -module-cache-path "$work/modules" "$@" \
        "Tests/$suite/main.swift" -o "$work/$suite"
    run "$work/$suite"
}

run xcrun swiftc -frontend -parse Sources/Keyboop/*.swift
if git grep -n -E 'ClipboardWatcher|PasteQueueSystem|PlainPaste\.paste|TranslationEngine|convertSelection\(' -- 'Sources/Keyboop/*.swift'; then
    echo "Retired feature dependency in application sources" >&2
    exit 1
else
    status=$?
    [[ $status == 1 ]] || exit "$status"
fi

run ./script/test-build-destination.sh
run ./script/test-local-install.sh
run python3 script/test-update-config.py
run ./script/test-audio-integrity.sh
run ./Tests/VoiceRecognition/run.sh
if [[ -f vendor/transcribe.cpp/include/transcribe.h ]]; then
    run ./Tests/VoiceSession/run.sh
else
    echo 'VoiceSession runs in the bundle job after preparing transcribe.cpp headers'
fi
run ./script/test-voice-history.sh
run ./script/test-input-safety.sh
run ./script/test-clipboard-transfer.sh
run ./Tests/BrowserContext/run.sh
run node --test Tests/BrowserContext/background.test.cjs
run ./Tests/SettingsPolicies/run.sh
run bash Tests/ExceptionStartup/run.sh
run ./Tests/SettingsModes/run.sh
run ./Tests/WeeklyActivity/run.sh
run ./Tests/WeeklyEvents/run.sh
run ./Tests/WeeklyUI/run.sh
run ./Tests/ModelSafety/run.sh
run ./Tests/SnippetStore/run.sh

run ./Tests/WordCompletion/run.sh
run ./Tests/RussianMorphology/run.sh
run ./Tests/PredictionRanker/run.sh
run ./Tests/PredictionModes/run.sh
run ./Tests/PredictionChoices/run.sh
run ./Tests/GapPrediction/run.sh
run ./Tests/PredictionRuntime/run.sh
run ./Tests/PersonalDictionary/run.sh
run ./Tests/PersonalDictionary/test-ui.sh
run ./Tests/PersonalDictionary/test-selection.sh
run ./Tests/PersonalPrediction/run.sh
run ./Tests/PredictionSync/run.sh
run ./Tests/LibrarySync/run.sh
run ./Tests/PredictionUsage/run.sh
run ./Tests/PredictionPilot/run.sh
run ./Tests/PredictionEval/run_boundary_tests.sh
run python3 -B Tests/PredictionEval/test_calibration_46.py
run ./Tests/Spelling/run.sh
run ./Tests/SageRuntime/run.sh

swift_suite CaretGeometry Sources/Keyboop/CaretLocator.swift
swift_suite FeedbackAttachment Sources/Keyboop/FeedbackAttachmentCore.swift
swift_suite VoicePreview Sources/Keyboop/VoicePreview.swift
swift_suite PredictionPhrase Sources/Keyboop/{PredictionPhrase,KeystrokeBuffer,WordCompletionIndex}.swift
swift_suite SageCorrection Sources/Keyboop/{SageCorrectionText,TypographyContextAnalyzer,TypographyRule,VoiceTextCleaner,VoiceRecognitionLanguage}.swift
swift_suite SageTokenizer Sources/Keyboop/SageTokenizer.swift
