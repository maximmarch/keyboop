#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/models"
cp Sources/Keyboop/Resources/gigaam-onnx-catalog.json "$work/"
swiftc -module-cache-path "$work/modules" Sources/Keyboop/{ModelDownloader,PostProcessCredential,PostProcessResponsePolicy}.swift Tests/ModelSafety/main.swift -o "$work/check"
"$work/check" "$work"
