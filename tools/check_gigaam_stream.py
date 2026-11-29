"""Run prepared Multilingual v2 graphs through the native ASR library shipped with Keyboop."""

import argparse
from array import array
import ctypes
from difflib import SequenceMatcher
import math
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unicodedata
import wave


def read_speech(path):
    # The app's verification clip is mono PCM16. Accept the exporter's other WAV
    # formats when the preparation environment (including soundfile) is available.
    try:
        with wave.open(str(path), "rb") as wav:
            if wav.getnchannels() != 1 or wav.getframerate() != 16000:
                raise ValueError("The verification WAV must be 16 kHz mono")
            if wav.getsampwidth() == 2:
                pcm = array("h", wav.readframes(wav.getnframes()))
                if sys.byteorder != "little":
                    pcm.byteswap()
                return array("f", (sample / 32768 for sample in pcm))
    except wave.Error:
        pass
    import soundfile
    samples, rate = soundfile.read(path, dtype="float32")
    if samples.ndim != 1 or rate != 16000:
        raise ValueError("The verification WAV must be 16 kHz mono")
    return array("f", samples)


def bind(library, name, arguments, result):
    function = getattr(library, "keyboop_gigaam_stream_" + name)
    function.argtypes, function.restype = arguments, result
    return function


def recognize(handle, begin, feed, finish, samples, packet_size):
    # The reference model uses the same normalized ru-en hint for the whole utterance.
    if not begin(handle, 6):
        raise ValueError("Could not start native ru-en recognition")
    previous = b""
    for offset in range(0, len(samples), packet_size):
        pcm = ctypes.cast(ctypes.byref(samples, offset * ctypes.sizeof(ctypes.c_float)),
                          ctypes.POINTER(ctypes.c_float))
        update = feed(handle, pcm, min(packet_size, len(samples) - offset))
        if update is None or not update.startswith(previous):
            raise ValueError(f"Native encoder or decoder lost continuity at sample {offset}")
        previous = update
    final = finish(handle)
    if final is None or not final.startswith(previous):
        raise ValueError("Native recognizer lost the final part of the utterance")
    return final.decode("utf-8", errors="replace").replace("▁", " ").strip()


def normalized(text):
    # Allow punctuation and case differences between the FP32 reference and the
    # INT8/FP16 deployment. Retain boundaries between words and every spoken digit.
    return " ".join("".join(c if c.isalnum() else " " for c in
                            unicodedata.normalize("NFKC", text).casefold()).split())


def check(args):
    if args.wav:
        samples = read_speech(args.wav)
        if not samples or not all(math.isfinite(sample) for sample in samples):
            raise ValueError("The verification WAV has no usable audio")
    else:
        # Two complete 640 ms packets followed by a partial packet at EOF.
        samples = array("f", (0.02 * math.sin(i * 0.17) for i in range(23207)))
    pcm = (ctypes.c_float * len(samples)).from_buffer(samples)
    lib = ctypes.CDLL(str(args.library.resolve(strict=True)))
    ptr, string = ctypes.c_void_p, ctypes.c_char_p
    open_stream = bind(lib, "open", [string] * 5 + [ctypes.c_int, ctypes.c_bool], ptr)
    close = bind(lib, "close", [ptr], None)
    begin = bind(lib, "begin_with_language_mask", [ptr, ctypes.c_uint32], ctypes.c_bool)
    feed = bind(lib, "feed", [ptr, ctypes.POINTER(ctypes.c_float), ctypes.c_int], string)
    finish = bind(lib, "finish", [ptr], string)
    with TemporaryDirectory(prefix="keyboop-check-encoder-") as temp:
        directory = args.model.resolve(strict=True)
        encoder = directory / "encoder.onnx"
        if args.coreml:
            compile_model = bind(lib, "compile_encoder", [string, string], ctypes.c_bool)
            encoder = Path(temp) / "encoder.mlmodelc"
            if not compile_model(os.fsencode(directory / "encoder.mlpackage"), os.fsencode(encoder)):
                raise ValueError("Core ML could not compile the exported encoder")
        paths = [directory / "frontend.onnx", encoder, directory / "decoder.onnx",
                 directory / "joint.onnx", directory / "tokenizer.model"]
        handle = open_stream(*(os.fsencode(p) for p in paths), 3, not args.coreml)
        if not handle:
            raise ValueError("The shipped ASR library could not open the exported streaming graphs")
        try:
            actual = recognize(handle, begin, feed, finish, pcm, 3953)
            repeated = recognize(handle, begin, feed, finish, pcm, 10240)
        finally:
            close(handle)
    if actual != repeated:
        raise ValueError("The packaged model changed the transcript when audio packet sizes changed")
    if args.wav and not normalized(actual):
        raise ValueError("The packaged model produced empty text for the verification speech")
    if args.reference_text:
        reference = normalized(args.reference_text.read_text(encoding="utf-8"))
        candidate = normalized(actual)
        if not reference:
            raise ValueError("The PyTorch speech reference is empty")
        ratio = SequenceMatcher(None, reference, candidate, autojunk=False).ratio()
        length_ratio = min(len(reference), len(candidate)) / max(len(reference), len(candidate))
        if ratio < 0.70 or length_ratio < 0.70:
            raise ValueError(f"Native speech disagrees with the reference ({ratio:.0%} similarity, "
                             f"{length_ratio:.0%} length): {actual!r}")
    backend = "Core ML" if args.coreml else "ONNX Runtime"
    print(f"Packaged {backend} streaming verified ({len(samples)} samples, ru-en).", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", required=True, type=Path)
    parser.add_argument("--model", required=True, type=Path)
    parser.add_argument("--coreml", action="store_true")
    parser.add_argument("--wav", type=Path, help="Mono 16 kHz verification speech")
    parser.add_argument("--reference-text", type=Path, help="UTF-8 transcript from the FP32 streaming reference")
    args = parser.parse_args()
    if args.reference_text and not args.wav:
        parser.error("--reference-text requires --wav")
    try:
        check(args)
    except (AttributeError, ImportError, OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"Native streaming verification failed: {error}\n")


if __name__ == "__main__":
    main()
