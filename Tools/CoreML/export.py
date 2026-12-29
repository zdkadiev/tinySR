"""Compile three input sizes with shared weights where Core ML supports it."""

import platform
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory

import coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types
from coremltools.models.compute_plan import MLComputePlan
from encoder import Encoder
from ops import CoreML
from weights import ROOT

PACKAGE = ROOT / ".build/encoder/Encoder.mlpackage"
CAPACITY = 1607
SHORT_CAPACITY = 1007
COMPACT_CAPACITY = 647


def export(capacity, destination):
    encoder = Encoder(CoreML())
    specs = [
        mb.TensorSpec(shape=(capacity, 80)),
        mb.TensorSpec(shape=(1, 3)),
        mb.TensorSpec(shape=(1,), dtype=types.int32),
    ]

    @mb.program(input_specs=specs, opset_version=ct.target.macOS14)
    def program(features, language, valid):
        return mb.identity(x=encoder(features, language, valid), name="encoded")

    model = ct.convert(
        program,
        source="milinternal",
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS14,
        skip_model_load=True,
        compute_precision=ct.precision.FLOAT16,
    )
    model.save(str(destination))


def build():
    PACKAGE.parent.mkdir(parents=True, exist_ok=True)
    if int(platform.mac_ver()[0].split(".")[0]) < 15:
        export(CAPACITY, PACKAGE)
        return
    with TemporaryDirectory(dir=PACKAGE.parent) as tmp:
        full = Path(tmp) / "Full.mlpackage"
        short = Path(tmp) / "Short.mlpackage"
        compact = Path(tmp) / "Compact.mlpackage"
        export(CAPACITY, full)
        export(SHORT_CAPACITY, short)
        export(COMPACT_CAPACITY, compact)
        spec = ct.utils.MultiFunctionDescriptor(str(full))
        spec.add_function(str(short), "main", "short")
        spec.add_function(str(compact), "main", "compact")
        spec.default_function_name = "main"
        ct.utils.save_multifunction(spec, str(PACKAGE))


def devices():
    compute = ct.ComputeUnit.CPU_AND_GPU
    model = ct.models.MLModel(str(PACKAGE), compute_units=compute)
    plan = MLComputePlan.load_from_path(
        model.get_compiled_model_path(), compute_units=compute
    )
    counts = Counter()
    for op in plan.model_structure.program.functions["main"].block.operations:
        usage = plan.get_compute_device_usage_for_mlprogram_operation(op)
        if usage:
            counts[type(usage.preferred_compute_device).__name__] += 1
    print("Preferred compute devices", dict(counts))


if __name__ == "__main__":
    build()
    devices()
