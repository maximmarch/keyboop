#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-voice-session.XXXXXX")"
trap 'rm -rf "$work"' EXIT
headers=vendor/transcribe.cpp/include
xcrun clang -Wall -Wextra -Werror -Wno-unused-parameter -I "$headers" -c Tests/VoiceSession/Backend.c -o "$work/backend.o"
xcrun swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$work/modules}" \
    -import-objc-header Tests/VoiceSession/Backend.h -I "$headers" "$work/backend.o" \
    Sources/Keyboop/{VoiceController,VoicePostProcessor,AppSettings,LoginItemPolicy,ModelDownloadSelection,SlapTypes,SageCorrectionText,TypographyContextAnalyzer,TypographyRule,VoiceContextProfile,PostProcessResponsePolicy,VoiceGate,VoiceDeliveryQueue,VoicePreview,LivePauseChunker,VoiceRecognitionLanguage,VoiceRecognitionJob,AudioImportCore,TranscribeBridge,WhisperPrompt,WhisperGhosts,VoiceTextCleaner,VoiceOutputCase,TextWriteTarget}.swift \
    Sources/Keyboop/{VoiceDictionary,PredictionStorage,PersonalDictionary}.swift Tests/VoiceSession/*.swift -o "$work/test"
"$work/test" "$work"
