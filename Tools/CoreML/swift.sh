#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=14.0
out=.build/encoder
flags=(-parse-as-library -O -whole-module-optimization -swift-version 6 -I Sources/CTinyASR
       -L "$out/static/target/release" -import-objc-header Tools/CoreML/bridge.h
       -D TINYSR_COREML Tools/CoreML/GPU.swift)
if [[ "${1:-}" == measure ]]; then
    swiftc "${flags[@]}" Sources/TinySR/{Audio,Profiles,Recognition,LiveRecognition,SpeechAnalyzer,Indicator/SpeechLevels}.swift \
        Tools/CoreML/Measure.swift -o "$out/measure"
else
    swiftc "${flags[@]}" Sources/TinySR/*.swift Sources/TinySR/Indicator/*.swift -o "$out/TinySR"
fi
