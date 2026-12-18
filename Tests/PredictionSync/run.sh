#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$scratch/modules}" \
    Sources/Keyboop/{PredictionSyncLedger,PredictionSync,PersonalPredictionStore,PredictionReferenceIndex,WordCompletionIndex}.swift \
    Sources/Keyboop/{DynamicKeymap,Keymap,SnippetStore,SnippetTemplateParser,VoiceContextProfile,PredictionStorage,PersonalDictionary}.swift \
    Sources/Keyboop/LibrarySync*.swift \
    Tests/PredictionSync/main.swift -o "$scratch/tests"
"$scratch/tests" "$scratch"
