#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -module-cache-path "$tmp/modules" Sources/Keyboop/{DynamicKeymap,Keymap,SnippetStore,TextSnippetStore,SnippetTemplateParser}.swift Tests/SnippetStore/main.swift -o "$tmp/check"
"$tmp/check"
