"""Prepare Keyboop's 640 ms GigaAM Multilingual v2 streaming bundle on this Mac."""

import argparse
from contextlib import ExitStack
from difflib import SequenceMatcher
import gc
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
from urllib.request import Request, urlopen
from unittest.mock import patch


# Official MIT-licensed Sber release. Pin the revision for config and all weights.
MODEL = "multilingual_v2_rnnt"
SOURCE = "https://huggingface.co/ai-sage/GigaAM-Multilingual-v2/resolve/c21483b5e185ff32f6fb2e2c801f92f4e7fbfee8"
DIGESTS = {
    "model.safetensors": "1ea6b24faa308791b02e6916450a63b2a2ff401a7d890e08deaf34fc2acfe869",
    "raw_tokenizer.model": "c51fe228b747218891e3facdaeda12957065f4238452c377f38f76d3c2d4c423",
    "e2e_tokenizer.model": "3b049685e51a893350452f31613b47f4bd7640857f53facdf32266de82df3c0a",
}
CONTEXT_MS = 640


def progress(value):
    print(f"KEYBOOP_PROGRESS {value:.3f}", flush=True)


def get_source(directory, local):
    for name in ("config.json", *DIGESTS):
        path = (local or directory) / name
        if not local:
            request = Request(f"{SOURCE}/{name}", headers={"User-Agent": "Keyboop-GigaAM-export"})
            with urlopen(request, timeout=90) as response, path.open("wb") as sink:
                size = int(response.headers.get("Content-Length") or 0)
                last = 0
                while block := response.read(4 << 20):
                    sink.write(block)
                    if name == "model.safetensors" and size and sink.tell() - last >= 64 << 20:
                        last = sink.tell()
                        progress(0.02 + 0.23 * min(1, last / size))
        if name in DIGESTS:
            with path.open("rb") as file:
                if hashlib.file_digest(file, "sha256").hexdigest() != DIGESTS[name]:
                    raise ValueError(f"Unexpected SHA-256 for {name}")
    return local or directory


def load_reference(directory):
    from gigaam.model import GigaAMDualASR
    from omegaconf import OmegaConf
    from safetensors import safe_open

    config = json.loads((directory / "config.json").read_text())["cfg"]
    config["model_name"] = MODEL
    for head in ("raw", "e2e"):
        config["decodings"][head]["model_path"] = str(directory / f"{head}_tokenizer.model")
    model = GigaAMDualASR(OmegaConf.create(config))
    with safe_open(directory / "model.safetensors", framework="pt", device="cpu") as weights:
        state = {key.removeprefix("model."): weights.get_tensor(key) for key in weights.keys()}
        model.load_state_dict(state, strict=True)
    return model.float().eval()


def export_components(model, work, bundle, coreml):
    import gigaam.utils as upstream
    import torch

    original = upstream.onnx_converter

    def convert(name, module, directory, inputs=None, input_names=None,
                output_names=None, dynamic_axes=None, **options):
        if name.endswith("_stream_step"):
            if coreml:
                from gigaam_stream_coreml import export_coreml

                export_coreml(module, inputs, input_names, output_names, bundle)
                return
        elif not name.endswith(("_stream_frontend", "_e2e_decoder", "_e2e_joint")):
            return
        original(name, module, directory, inputs, input_names, output_names,
                 dynamic_axes, **options)

    # Delegate state layout, scalar order, cache examples and language conditioning
    # to the pinned official streaming exporter. Its whole-file/raw graphs are unused.
    with ExitStack() as stack:
        stack.enter_context(patch.object(upstream, "onnx_converter", new=convert))
        stack.enter_context(patch.object(upstream, "_export_advance", new=lambda *args: None))
        prefix = model._to_onnx(work, torch.float32, CONTEXT_MS, True, False)
    return prefix


def quantize_step(source, destination):
    import onnx
    from onnxruntime.quantization import QuantType, quantize_dynamic

    # The float graph exceeds Protobuf's 2 GiB limit. Allow external initializers
    # until after quantization, then embed all INT8 weights in the installed file.
    intermediate = source.with_name("quantized.onnx")
    quantize_dynamic(str(source), str(intermediate), op_types_to_quantize=["MatMul"],
                     weight_type=QuantType.QInt8, per_channel=True,
                     use_external_data_format=True)
    graph = onnx.load(intermediate)
    if graph.ByteSize() >= (1 << 31) - 1:
        raise ValueError("Quantized encoder exceeds the maximum single-file ONNX size")
    onnx.save_model(graph, destination)
    del graph
    gc.collect()
    onnx.checker.check_model(str(destination))


def embed_component(source, target):
    import onnx

    # Even for small graphs the PyTorch exporter may choose external storage.
    onnx.save_model(onnx.load(source), target)
    onnx.checker.check_model(str(target))


def test_samples(wav):
    import numpy as np
    import soundfile
    import torch

    if wav:
        samples, rate = soundfile.read(wav, dtype="float32")
        if rate != 16000 or samples.ndim != 1 or samples.size == 0:
            raise ValueError("--verify-wav needs nonempty 16 kHz mono audio")
    else:
        samples = np.random.default_rng(41).normal(0, 0.015, 28079).astype(np.float32)
    return torch.from_numpy(samples)


def transcript(stream, waveform, packet):
    stream.reset_state()
    fragments = [stream.transcribe_partial(part)["e2e"].text for part in waveform.split(packet)]
    fragments.append(stream.flush()["e2e"].text)
    return "".join(fragments).strip()


def verify_cpu(bundle, config, manifest, waveform, reference, real_audio):
    import onnxruntime as ort
    from gigaam.onnx_utils import OnnxGigaAMStreaming
    from omegaconf import OmegaConf

    options = ort.SessionOptions()
    options.intra_op_num_threads = 3
    options.inter_op_num_threads = 1

    def load(name):
        return ort.InferenceSession(str(bundle / (name + ".onnx")), options,
                                    providers=["CPUExecutionProvider"])

    cfg = OmegaConf.load(config)
    cfg.decodings.e2e.model_path = str(bundle / "tokenizer.model")
    del cfg.decodings["raw"]
    del cfg.heads["raw"]
    sessions = {"encoder": load("encoder"), "frontend": load("frontend"),
                "heads": {"e2e": (load("decoder"), load("joint"))}, "manifest": manifest}
    shape = next(node.shape for node in sessions["encoder"].get_inputs()
                 if node.name == "language_vector")
    if shape[-1] != cfg.language_conditioning.num_slots:
        raise ValueError(f"Invalid language-vector shape: {shape}")
    stream = OnnxGigaAMStreaming(cfg, sessions, language="ru-en")
    actual = transcript(stream, waveform, 3713)
    if actual != transcript(stream, waveform, 10240):
        raise ValueError("Changing PCM packet boundaries changed the transcription")
    if real_audio:
        print(f"PyTorch: {reference}\nONNX INT8: {actual}", flush=True)
        if not actual or not reference or SequenceMatcher(None, actual.casefold(),
                                                          reference.casefold()).ratio() < 0.70:
            raise ValueError("ONNX transcription disagrees with the PyTorch streaming reference")


def prepare(args, work, bundle):
    import torch
    from gigaam.streaming import GigaAMStreaming

    torch.set_num_threads(3)
    torch.set_num_interop_threads(1)
    source = get_source(work, args.source_dir)
    progress(0.26)
    model = load_reference(source)
    waveform = test_samples(args.verify_wav)
    reference = None
    if args.verify_wav:
        reference = transcript(GigaAMStreaming(model, CONTEXT_MS, language="ru-en"),
                               waveform, 3713)
        if not reference:
            raise ValueError("PyTorch streaming reference produced no speech on --verify-wav")
        print(f"Reference: {reference}", flush=True)
        if args.reference_text:
            args.reference_text.write_text(reference + "\n", encoding="utf-8")
    progress(0.32)
    prefix = export_components(model, work, bundle, args.coreml)
    del model
    gc.collect()
    manifest = json.loads((work / "streaming.json").read_text())
    progress(0.65)
    if not args.coreml:
        quantize_step(work / manifest["step"]["file"], bundle / "encoder.onnx")
    for suffix, name in [("_stream_frontend", "frontend"), ("_e2e_decoder", "decoder"),
                         ("_e2e_joint", "joint")]:
        embed_component(work / f"{prefix}{suffix}.onnx", bundle / f"{name}.onnx")
    shutil.copyfile(source / "e2e_tokenizer.model", bundle / "tokenizer.model")
    progress(0.85)
    if not args.coreml:
        verify_cpu(bundle, work / f"{prefix}.yaml", manifest, waveform, reference,
                   bool(args.verify_wav))
    elif not (bundle / "encoder.mlpackage" / "Manifest.json").is_file():
        raise ValueError("Core ML conversion did not produce encoder.mlpackage")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--coreml", action="store_true")
    parser.add_argument("--source-dir", type=Path, help="Use a local copy of the official release")
    parser.add_argument("--verify-wav", type=Path, help="Compare real mono 16 kHz speech to PyTorch")
    parser.add_argument("--reference-text-out", "--reference-text", dest="reference_text",
                        type=Path, help="Write PyTorch text for the native verifier")
    args = parser.parse_args()
    args.output = args.output.resolve()
    if args.reference_text and (not args.verify_wav or
                                args.reference_text.resolve().is_relative_to(args.output)):
        parser.error("--reference-text requires --verify-wav and a path outside --output")
    if args.source_dir:
        args.source_dir = args.source_dir.resolve()
    args.output.mkdir(exist_ok=True, parents=True)
    if any(args.output.iterdir()):
        parser.error("--output must be an empty staging directory")
    progress(0.01)
    with tempfile.TemporaryDirectory(dir=args.output, prefix=".export-") as temporary:
        work = Path(temporary)
        bundle = work / "bundle"
        bundle.mkdir()
        prepare(args, work, bundle)
        for artifact in bundle.iterdir():
            artifact.rename(args.output / artifact.name)
    progress(1.0)


if __name__ == "__main__":
    main()
