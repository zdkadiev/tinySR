#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=.build/encoder
python="$out/venv/bin/python"
if [[ ! -x "$python" ]]; then
    uv venv --python 3.12 "$out/venv"
fi
uv pip install --python "$python" coremltools==9.0 numpy==2.3.5
"$python" Tools/CoreML/build_bridge.py
"$python" Tools/CoreML/export.py
rm -rf "$out/Encoder.mlmodelc"
swift Tools/CoreML/Compile.swift "$out/Encoder.mlpackage" "$out/Encoder.mlmodelc"
Tools/CoreML/swift.sh
Tools/bundle.sh --coreml
TINYSR_APP="$PWD/dist/gpu/tinySR.app" Tools/smoke.sh
