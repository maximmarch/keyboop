"""Convert the upstream fixed-context, cache-aware PyTorch step for Core ML."""

from pathlib import Path


def export_coreml(step, inputs, input_names, output_names, output_dir):
    """Emit an FP16 ML Program with FP32 features/caches and Int32 counters."""
    import coremltools as ct
    import numpy as np
    import torch
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch.ops import _get_inputs, logical_or, maximum
    from coremltools.converters.mil.frontend.torch.torch_op_registry import register_torch_op

    # In Core ML Tools 9 the built-in floor_divide unconditionally returns
    # FP32. These divisions operate on integer position and RoPE index tensors.
    @register_torch_op(torch_alias=["floordiv"], override=True)
    def floor_divide(context, node):
        x, y = _get_inputs(context, node, expected=2)
        context.add(mb.floor_div(x=x, y=y, name=node.name))

    # The masked convolution divides by clamp_min(sum(mask), 1). Core ML
    # represents the mask sum as a float, so promote the scalar limit as well.
    @register_torch_op(override=True)
    def clamp_min(context, node):
        maximum(context, node)

    # The multilingual dual-mode attention combines boolean window masks.
    @register_torch_op(torch_alias=["or"], override=True)
    def bitwise_or(context, node):
        logical_or(context, node)

    counters = {"feature_lengths", "position", "cache_valid"}
    output_counters = {"encoded_lengths", "next_position", "next_cache_valid"}
    expected = ["features", "feature_lengths", "position", "cache_valid", "language_vector"]
    cache_count = len(input_names) - len(expected)
    caches = [f"cache_{i}" for i in range(cache_count)]
    if list(input_names) != expected + caches or cache_count < 1:
        raise ValueError("Expected the multilingual fixed-context streaming step")
    if list(output_names) != ["encoded", "encoded_lengths", "next_position", "next_cache_valid",
                              *[f"next_{name}" for name in caches]]:
        raise ValueError("Unexpected multilingual streaming step outputs")
    if len(inputs) != len(input_names) or inputs[0].shape[:2] != (1, 16) or inputs[4].shape != (1, 32):
        raise ValueError("Expected 16 encoder frames, one stream and 32 language slots")

    input_types = [
        ct.TensorType(name=name, shape=tuple(tensor.shape),
                      dtype=np.int32 if name in counters else np.float32)
        for name, tensor in zip(input_names, inputs)
    ]
    output_types = [
        ct.TensorType(name=name, dtype=np.int32 if name in output_counters else np.float32)
        for name in output_names
    ]
    with torch.no_grad():
        # Upstream returns feature_lengths verbatim as encoded_lengths. Give both
        # sides distinct values so Core ML preserves both public feature names.
        class ExportStep(torch.nn.Module):
            def __init__(self, model):
                super().__init__()
                self.model = model

            def forward(self, *args):
                encoded, lengths, *state = self.model(*args)
                return encoded, lengths + 0, *state

        # Use upstream's explicit attention path. It avoids SDPA's boolean
        # mask operator, which the TorchScript Core ML converter cannot lower.
        with step.encoder.onnx_export_mode():
            traced = torch.jit.trace(ExportStep(step).eval(), tuple(inputs), check_trace=False)
        program = ct.convert(
            traced,
            inputs=input_types,
            outputs=output_types,
            convert_to="mlprogram",
            minimum_deployment_target=ct.target.macOS15,
            compute_precision=ct.precision.FLOAT16,
            skip_model_load=True,
        )
    target = Path(output_dir) / "encoder.mlpackage"
    program.save(str(target))
    return target
