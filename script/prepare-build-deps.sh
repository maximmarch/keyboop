#!/bin/bash
# Prepare the native libraries referenced by build-app.sh, or validate an existing cache offline.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# = 0 || ( $# = 1 && "$1" = --check ) ]] || { echo "Usage: $0 [--check]" >&2; exit 2; }
check_only=${1:-}
transcribe_revision=adfc50210a3f026a655a3e19937d90ef2bf0728c
sparkle_version=2.10.1
# Published in Sparkle's Package.swift at tag 2.10.1.
sparkle_sha=4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a
license_sha=389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe
src=vendor/transcribe.cpp
sparkle=vendor/sparkle

fail() { echo "Native dependencies: $* (see docs/building.md)" >&2; exit 1; }
digest() { shasum -a 256 "$1" | cut -d ' ' -f 1; }

if [[ ! -d "$src" && -z "$check_only" ]]; then
    mkdir -p vendor
    git clone --no-checkout https://github.com/handy-computer/transcribe.cpp "$src"
    git -C "$src" checkout --detach "$transcribe_revision"
fi
[[ -e "$src/.git" && "$(git -C "$src" rev-parse HEAD)" = "$transcribe_revision" ]] ||
    fail "expected transcribe.cpp at $transcribe_revision"
git -C "$src" diff --quiet HEAD -- || fail "tracked transcribe.cpp sources have local changes"

prepare_slice() {
    local suffix="$1" arch="$2" minimum="$3" metal="$4"
    shift 4
    local prefix="$PWD/$src/install-$suffix"
    if [[ -z "$check_only" ]]; then
        cmake -S "$src" -B "$src/build-$suffix" -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum" \
            -DTRANSCRIBE_BUILD_SHARED=OFF -DTRANSCRIBE_METAL="$metal" -DGGML_NATIVE=OFF \
            -DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_TOOLS=OFF "$@"
        cmake --build "$src/build-$suffix" --parallel
        cmake --install "$src/build-$suffix" --prefix "$prefix"
    fi
    [[ -s "$prefix/lib/libtranscribe.a" && -s "$prefix/include/transcribe.h" ]] ||
        fail "missing $arch libraries; run script/prepare-build-deps.sh"
    local manifest="$prefix/lib/transcribe-link.json" commit
    commit="$(plutil -extract commit raw -o - "$manifest")" || fail "missing native build revision"
    [[ ${#commit} -ge 7 && "$transcribe_revision" = "$commit"* ]] || fail "stale $arch native libraries"
    lipo -verify_arch "$arch" "$prefix/lib/libtranscribe.a" || fail "wrong native architecture"
}
prepare_slice macos14 arm64 14.0 ON -DGGML_METAL_EMBED_LIBRARY=ON
if [[ ${KEYBOOP_UNIVERSAL:-0} = 1 ]]; then
    prepare_slice x86 x86_64 13.0 OFF -DTRANSCRIBE_X86_CONSERVATIVE=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON
fi

if [[ ! -e "$sparkle" && -z "$check_only" ]]; then
    work="$(mktemp -d "$PWD/vendor/.sparkle.XXXXXXXX")"
    trap 'rm -rf "$work"' EXIT
    curl -fLsS --retry 2 --connect-timeout 15 --max-time 300 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-for-Swift-Package-Manager.zip" -o "$work/sparkle.zip"
    [[ "$(digest "$work/sparkle.zip")" = "$sparkle_sha" ]] || fail "Sparkle archive checksum"
    ditto -x -k "$work/sparkle.zip" "$work/extracted"
    framework="$(find "$work/extracted" -type d -path '*/macos-arm64_x86_64/Sparkle.framework' -print -quit)"
    [[ -n "$framework" ]] || fail "missing universal Sparkle.framework"
    mkdir "$work/package"
    ditto "$framework" "$work/package/Sparkle.framework"
    install -m 644 "$work/extracted/LICENSE" "$work/package/LICENSE"
    [[ "$(digest "$work/package/LICENSE")" = "$license_sha" ]] || fail "Sparkle license checksum"
    mv "$work/sparkle.zip" "$work/package/Sparkle-for-Swift-Package-Manager.zip"
    # Publish a verified package on the same volume. A concurrent prepare may have won.
    python3 - "$work/package" "$sparkle" <<'PUBLISH'
import errno
import os
import sys
try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
        raise
PUBLISH
fi
framework="$sparkle/Sparkle.framework"
[[ -f "$framework/Resources/Info.plist" && -f "$sparkle/LICENSE" ]] ||
    fail "missing Sparkle distribution; run script/prepare-build-deps.sh"
[[ "$(plutil -extract CFBundleShortVersionString raw -o - "$framework/Resources/Info.plist")" = "$sparkle_version" ]] ||
    fail "expected Sparkle $sparkle_version"
[[ "$(digest "$sparkle/LICENSE")" = "$license_sha" ]] || fail "Sparkle license checksum"
# The signed framework executable seals its resources and nested code. Accept the previously
# distributed tarball's known executable or the executable from the verified official SPM zip.
installed_sha="$(digest "$framework/Versions/B/Sparkle")"
legacy_sha=9c78b2046e7637efeb8ca505d63170bc1557651925dbbfd45ac236845732b05a
if [[ "$installed_sha" != "$legacy_sha" ]]; then
    archive="$sparkle/Sparkle-for-Swift-Package-Manager.zip"
    [[ -f "$archive" && "$(digest "$archive")" = "$sparkle_sha" ]] || fail "unrecognized Sparkle framework"
    shipped_sha="$(unzip -p "$archive" '*/macos-arm64_x86_64/Sparkle.framework/Versions/B/Sparkle' | shasum -a 256 | cut -d ' ' -f 1)"
    [[ "$installed_sha" = "$shipped_sha" ]] || fail "cached Sparkle executable differs from the pinned archive"
fi
codesign --verify --deep --strict "$framework"
echo "Native dependencies verified: transcribe.cpp $transcribe_revision, Sparkle $sparkle_version"
