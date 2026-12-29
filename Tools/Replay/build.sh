#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=14.0
out=.build/replay
mkdir -p "$out"
git archive 1836aed Sources/TinySR | tar -xf - -C "$out"
for version in baseline current; do
    src=Sources/tinySR
    variant=CURRENT
    if [[ $version == baseline ]]; then src=$out/Sources/TinySR; variant=BASELINE; fi
    files=()
    for file in "$src"/*.swift "$src"/Indicator/*.swift; do
        [[ $file == */Main.swift ]] || files+=("$file")
    done
    swiftc -parse-as-library -O -whole-module-optimization -swift-version 6 -I Sources/CTinyASR \
        -L .build/encoder/static/target/release -import-objc-header Tools/CoreML/bridge.h \
        -D "$variant" -D TINYSR_COREML Tools/CoreML/GPU.swift "${files[@]}" Tools/Replay/Replay.swift -o "$out/$version"
done
