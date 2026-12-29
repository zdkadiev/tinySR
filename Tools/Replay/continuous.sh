#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=14.0
out=.build/replay
mkdir -p "$out"
swiftc -parse-as-library -O -whole-module-optimization -swift-version 6 -I Sources/CTinyASR \
    -L .build/encoder/static/target/release -import-objc-header Tools/CoreML/bridge.h \
    -D TINYSR_COREML Tools/CoreML/GPU.swift Sources/TinySR/{Audio,Profiles,Recognition,LiveRecognition,SpeechAnalyzer,Indicator/SpeechLevels}.swift \
    Tools/Replay/Continuous.swift -o "$out/continuous"
models=dist/gpu/TinySR.app/Contents/Resources/Models
say -v Samantha -r 165 -o "$out/loop.aiff" "Please open the project and run the tests before the next release and make sure you check all the changes in the editor again"
if [[ "${2:-}" == "build" ]]; then exit; fi
"$out/continuous" "$models" silence 60
"$out/continuous" "$models" "$out/loop.aiff" "${1:-60}"
