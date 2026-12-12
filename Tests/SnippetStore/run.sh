#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -module-cache-path "${KEYBOOP_MODULE_CACHE:-$tmp/modules}" \
    Sources/Keyboop/{DynamicKeymap,Keymap,SnippetStore,TextSnippetStore,SnippetTemplateParser,SnippetVariableResolver,SnippetFormController,SnippetsEditor}.swift \
    Tests/SnippetStore/main.swift -o "$tmp/check"
"$tmp/check"
