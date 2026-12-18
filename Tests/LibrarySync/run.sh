#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-library.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
# Reuse the actual self-sizing controls without starting the app or touching its preferences.
{
    echo 'import AppKit'
    echo 'final class AppSettings { static let shared = AppSettings(); var language = "en"; var personalPredictionEnabled = false }'
    echo 'enum DS { static let coral = NSColor.systemRed }'
    sed -n '/^final class WrappingLabel:/,/^}/p' Sources/Keyboop/SettingsWindow.swift
    echo 'extension NSStackView {'
    sed -n '/^    func addFullWidthRow(/,/^    }/p' Sources/Keyboop/UIControls.swift
    echo '}'
} > "$scratch/Controls.swift"
swiftc -swift-version 5 -module-cache-path "${KEYBOOP_MODULE_CACHE:-$scratch/modules}" \
    Sources/Keyboop/{PredictionSyncLedger,PredictionSync,PersonalPredictionStore,PredictionReferenceIndex,WordCompletionIndex}.swift \
    Sources/Keyboop/{DynamicKeymap,Keymap,SnippetStore,SnippetTemplateParser,VoiceContextProfile,PredictionStorage,PersonalDictionary}.swift \
    Sources/Keyboop/{TextSnippetStore,SnippetsEditor}.swift \
    Sources/Keyboop/LibrarySync*.swift Sources/Keyboop/L10n.swift Sources/Keyboop/PredictionSyncView.swift \
    "$scratch/Controls.swift" Tests/LibrarySync/main.swift -o "$scratch/tests"
"$scratch/tests" "$scratch"
