#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/models"
cp Sources/Keyboop/Resources/gigaam-onnx-catalog.json "$work/"
xcrun clang++ -std=c++17 -Wall -Wextra -Werror Tests/ModelSafety/gigaam_language.cpp -o "$work/language"
"$work/language"
swiftc -module-cache-path "$work/modules" Sources/Keyboop/{GigaAMStreamInstaller,ModelDownloader,PostProcessCredential,PostProcessResponsePolicy,VoiceRecognitionLanguage,VoiceTextCleaner,SageCorrectionText,TypographyContextAnalyzer,TypographyRule}.swift Tests/ModelSafety/main.swift -o "$work/check"
"$work/check" "$work"
swiftc -module-cache-path "$work/modules" Sources/Keyboop/{ModelDownloader,VoiceRecognitionLanguage}.swift \
    Tests/ModelSafety/Upgrade/main.swift -o "$work/upgrade"
"$work/upgrade" "$work/upgrade-models"
