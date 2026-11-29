#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bundle="$(cd "${1:?expected built Keyboop.app}" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
fixture="$scratch/Fixture.app/Contents"
mkdir -p "$fixture/MacOS" "$fixture/Helpers" "$fixture/Resources" "$scratch/models" "$scratch/tensors"
ln -s "$bundle/Contents/Helpers/sage" "$fixture/Helpers/sage"
cat > "$fixture/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>ru.keyboop.tests.gigaamstream</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
PYTHONDONTWRITEBYTECODE=1 python3 - "$bundle/Contents/Resources" "$fixture/Resources" "$scratch" <<'PY'
import hashlib, json, shutil, sys
from pathlib import Path
sys.path.insert(0, 'Tests/GigaAMStreaming')
from fixture import create
resources, destination, scratch = map(Path, sys.argv[1:])
model_id = 'gigaam-v4-e2e-rnnt-stream-640ms'
directory = scratch / 'models' / model_id
directory.mkdir()
graphs = dict(zip(('frontend', 'step', 'decoder', 'joint', 'tokenizer'), create(scratch / 'tensors')))
def install(node):
    if isinstance(node, dict):
        if 'path' in node and 'sha256' in node:
            name = Path(node['path']).name
            key, = (role for role in graphs if role in name)
            data = graphs[key].read_bytes()
            node.update(size=len(data), sha256=hashlib.sha256(data).hexdigest())
            (directory / name).write_bytes(data)
        else:
            for value in node.values():
                install(value)
    elif isinstance(node, list):
        for value in node:
            install(value)
for source in resources.glob('*catalog.json'):
    catalog = json.loads(source.read_text())
    if isinstance(catalog, list):
        for model in catalog:
            if model.get('id') == model_id:
                install(model)
    (destination / source.name).write_text(json.dumps(catalog))
assert len(list(directory.iterdir())) == 5, 'missing published CPU streaming entry'
PY
tx=vendor/transcribe.cpp/install-macos14
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$scratch/modules" \
    -import-objc-header Sources/Keyboop/transcribe-bridging.h -I "$tx/include" -L "$tx/lib" \
    -ltranscribe -lggml -lggml-cpu -lggml-metal -lggml-base -lc++ -lm \
    -framework Foundation -framework Accelerate -framework Metal -framework MetalKit \
    Sources/Keyboop/{VoiceRecognitionLanguage,VoiceRecognitionJob,AudioImportCore,ModelDownloader,GigaAMONNX,TranscribeBridge,WhisperPrompt}.swift \
    Tests/GigaAMStreaming/main.swift -o "$fixture/MacOS/Fixture"
"$fixture/MacOS/Fixture" "$scratch/models"
