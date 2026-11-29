#!/bin/bash
# Invoked by Keyboop for an explicit model installation. All tools and intermediate files
# live in a private temporary directory that the caller removes on completion or cancellation.
set -euo pipefail
resources=$1
work=$2
backend=$3
case "$backend" in onnx|coreml) ;; *) exit 2 ;; esac
[[ "$(uname -m)" == arm64 ]] || { echo "Подготовка модели поддерживается на Mac с Apple Silicon." >&2; exit 1; }
cd "$work"

progress() { echo "KEYBOOP_INSTALL_PROGRESS $1"; }
progress 0.01
# GitHub release asset 329397618. uv's embedded platform manifest also verifies the
# managed CPython download. Extract only the executable from the verified archive.
uv_url=https://github.com/astral-sh/uv/releases/download/0.9.18/uv-aarch64-apple-darwin.tar.gz
uv_sha=dc3bee4abbb3bac267a3985a23ea7617d19d41ff381dbaf560ba415ad65af68f
/usr/bin/curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 30 --retry 2 --output uv.tar.gz "$uv_url"
if ! echo "$uv_sha  uv.tar.gz" | /usr/bin/shasum -a 256 -c - >/dev/null; then
    echo "Контрольная сумма загруженного установщика не совпала." >&2
    exit 1
fi
/usr/bin/tar -xzf uv.tar.gz uv-aarch64-apple-darwin/uv
uv="$work/uv-aarch64-apple-darwin/uv"

export UV_NO_CONFIG=1 UV_NO_PROGRESS=1 UV_NATIVE_TLS=1
export UV_CACHE_DIR="$work/uv-cache" UV_PYTHON_INSTALL_DIR="$work/python" UV_PYTHON_BIN_DIR="$work/bin"
export XDG_CACHE_HOME="$work/cache" HF_HOME="$work/cache/huggingface" TORCH_HOME="$work/cache/torch"
export MPLCONFIGDIR="$work/cache/matplotlib" PYTHONNOUSERSITE=1
progress 0.06
"$uv" venv --managed-python --python cpython-3.11.14 "$work/venv"
progress 0.14
requirements=(-r "$resources/gigaam-stream-requirements.txt")
export_args=(--output "$work/output" --verify-wav "$resources/probe.wav" --reference-text-out "$work/reference.txt")
verify_args=(--model "$work/output" --library "$resources/../../Helpers/sage/libKeyboopGigaAM.dylib"
             --wav "$resources/probe.wav" --reference-text "$work/reference.txt")
if [[ "$backend" == coreml ]]; then
    requirements+=(-r "$resources/gigaam-stream-coreml-requirements.txt")
    export_args+=(--coreml)
    verify_args+=(--coreml)
fi
"$uv" pip install --python "$work/venv/bin/python" --index-url https://pypi.org/simple "${requirements[@]}"
progress 0.35
"$work/venv/bin/python" -u "$resources/prepare_gigaam_stream.py" "${export_args[@]}"
"$work/venv/bin/python" -u "$resources/check_gigaam_stream.py" "${verify_args[@]}"
