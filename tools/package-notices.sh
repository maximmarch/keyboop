#!/bin/bash
# Copy notices from the same source trees used to link the application.
set -euo pipefail
[[ $# == 1 && -d "$1/Contents/Resources" ]] || { echo "Usage: $0 staged.app" >&2; exit 2; }
resources="$1/Contents/Resources"
root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="$root/vendor/transcribe.cpp"
notices="$resources/Licenses"
mkdir -p "$notices"/{Sparkle,transcribe.cpp,ggml,silero_vad,miniz}
install -m 644 "$root/LICENSE" "$resources/LICENSE"
cp -R "$root/Resources/Licenses/." "$notices/"
install -m 644 "$root/vendor/sparkle/LICENSE" "$notices/Sparkle/LICENSE"
install -m 644 "$source_dir/LICENSE" "$source_dir/THIRD-PARTY-LICENSES.md" "$notices/transcribe.cpp/"
install -m 644 "$source_dir/ggml/LICENSE" "$source_dir/ggml/UPSTREAM" "$notices/ggml/"
for name in silero_vad miniz; do
    install -m 644 "$source_dir/src/third_party/$name/LICENSE" "$source_dir/src/third_party/$name/UPSTREAM" "$notices/$name/"
done

sparkle_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$root/vendor/sparkle/Sparkle.framework/Resources/Info.plist")"
transcribe_header="$source_dir/install-macos14/include/transcribe.h"
transcribe_version="$(awk '/^#define TRANSCRIBE_VERSION_(MAJOR|MINOR|PATCH) [0-9]+$/ { part[++n] = $3 }
    END { if (n != 3) exit 1; print part[1] "." part[2] "." part[3] }' "$transcribe_header")"
printf 'Sparkle %s\ntranscribe.cpp %s\n' "$sparkle_version" "$transcribe_version" > "$notices/Versions.txt"
