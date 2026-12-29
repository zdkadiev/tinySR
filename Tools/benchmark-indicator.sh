#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=.build/indicator-bench
mkdir -p "$dir"
export MACOSX_DEPLOYMENT_TARGET=14.0
flags=(-parse-as-library -O -swift-version 6)
tools=(Tools/SimulatedSpeech.swift Tools/MeasureIndicator.swift)
renderer=(Sources/TinySR/Indicator.swift Sources/TinySR/Indicator/*.swift)
if [[ "${1:-}" == --hidden ]]; then
    swiftc -parse-as-library -profile-generate -profile-coverage-mapping -swift-version 6 \
        "${renderer[@]}" Tools/CheckHidden.swift -o "$dir/hidden"
    LLVM_PROFILE_FILE="$dir/hidden.profraw" "$dir/hidden"
    xcrun llvm-profdata merge -sparse "$dir/hidden.profraw" -o "$dir/hidden.profdata"
    xcrun llvm-cov report "$dir/hidden" -instr-profile="$dir/hidden.profdata" "${renderer[@]}" \
        | tee "$dir/hidden.txt"
    awk '$1 == "TOTAL" { seen = 1; if ($5 != $6 || $8 != $9) exit 1 } END { if (!seen) exit 1 }' "$dir/hidden.txt"
    exit
fi
if [[ "${1:-}" == --stress ]]; then
    shift
    swiftc "${flags[@]}" -D STRESS -I Sources/CTinyASR -L .deps/tinyasr/target/release \
        Sources/TinySR/{Audio,Profiles,SpeechAnalyzer,Recognition,LiveRecognition,Caret,Insertion}.swift "${renderer[@]}" \
        "${tools[@]}" Tools/StressIndicator.swift -o "$dir/stress"
    say -v Samantha -r 165 -o "$dir/fixture.aiff" "Please open the project and run all the tests before the next release."
    "$dir/stress" "$dir/fixture.aiff" "$@"
    exit
fi
git show "${BASELINE:-a2cbd5c}:Sources/KeyMic/Indicator.swift" > "$dir/Indicator.swift"
swiftc "${flags[@]}" -D BASELINE "$dir/Indicator.swift" Sources/TinySR/Indicator/SpeechLevels.swift \
    "${tools[@]}" -o "$dir/baseline"
swiftc "${flags[@]}" "${renderer[@]}" "${tools[@]}" -o "$dir/sun"
for build in baseline sun; do
    echo "$build"
    "$dir/$build"
done
"$dir/sun" --frames
"$dir/sun" --passive
