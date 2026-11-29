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
v4 = 'gigaam-v4-e2e-rnnt-stream-640ms'
multilingual = 'gigaam-multilingual-v2-e2e-rnnt-stream-640ms'
roles = ('frontend', 'encoder', 'decoder', 'joint', 'tokenizer')
for source in resources.glob('*catalog.json'):
    catalog = json.loads(source.read_text())
    if isinstance(catalog, list):
        for model in catalog:
            if model.get('id') != v4:
                continue
            directory = scratch / 'models' / v4
            directory.mkdir()
            for role, graph in zip(roles, create(scratch / 'tensors')):
                artifact = model['streamingFiles'][role]
                data = graph.read_bytes()
                artifact.update(size=len(data), sha256=hashlib.sha256(data).hexdigest())
                (directory / Path(artifact['path']).name).write_bytes(data)
    (destination / source.name).write_text(json.dumps(catalog))
assert (scratch / 'models' / v4).is_dir(), 'missing bundled v4 streaming entry'
# Use the installed layout and receipt expected by the multilingual catalog entry.
directory = scratch / 'models' / multilingual
directory.mkdir()
sizes = {}
for role, graph in zip(roles, create(scratch / 'tensors', multilingual=True)):
    name = role + ('.model' if role == 'tokenizer' else '.onnx')
    shutil.copyfile(graph, directory / name)
    sizes[name] = graph.stat().st_size
(directory / 'stream-install.json').write_text(json.dumps({'version': 1, 'sizes': sizes}))
PY
tx=vendor/transcribe.cpp/install-macos14
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$scratch/modules" \
    -import-objc-header Sources/Keyboop/transcribe-bridging.h -I "$tx/include" -L "$tx/lib" \
    -ltranscribe -lggml -lggml-cpu -lggml-metal -lggml-base -lc++ -lm \
    -framework Foundation -framework Accelerate -framework Metal -framework MetalKit \
    Sources/Keyboop/{VoiceRecognitionLanguage,VoiceRecognitionJob,AudioImportCore,GigaAMStreamInstaller,ModelDownloader,GigaAMONNX,TranscribeBridge,WhisperPrompt}.swift \
    Tests/GigaAMStreaming/main.swift -o "$fixture/MacOS/Fixture"
"$fixture/MacOS/Fixture" "$scratch/models"
