#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${TINYSR_APP:-$PWD/dist/TinySR.app}"
binary="$app/Contents/MacOS/TinySR"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
codesign --verify --strict "$app"
file "$binary"
otool -L "$binary" | awk 'NR > 1 && $1 !~ "^/(usr/lib|System/Library)/" { print "Unexpected dependency:", $1; exit 1 }'
checksum="$PWD/Resources/Models.sha256"
(cd "$app/Contents/Resources/Models" && shasum -c -a 256 "$checksum")
check_language() {
    local code="$1" voice="$2" phrase="$3" keyword="$4"
    local auto fixed
    say -v "$voice" -r 165 -o "$dir/$code.aiff" "$phrase"
    afconvert -f WAVE -d LEI16@48000 -c 2 "$dir/$code.aiff" "$dir/$code.wav"
    auto="$("$binary" --transcribe "$dir/$code.wav")"
    fixed="$("$binary" --transcribe "$dir/$code.wav" "$code")"
    printf '%s  %s\n' "$code" "$auto"
    [[ "$auto" == *"$keyword"* && "$auto" == "$fixed" ]]
}
check_language en Samantha "Please open the project and run all the tests before the next release." project
check_language ru Milena "Привет, как дела? Проверь, пожалуйста, последние изменения в проекте и запусти все тесты." проект
if "$binary" --transcribe "$dir/ru.wav" uk >/dev/null 2>&1; then
    echo "Unsupported language unexpectedly accepted" >&2
    exit 1
fi
if "$binary" --transcribe "$dir/missing.wav" >/dev/null 2>&1; then
    echo "Missing file unexpectedly accepted" >&2
    exit 1
fi
echo "Native transcription and bundle checks passed."
if [[ "${1:-}" == --measure ]]; then
    swiftc -parse-as-library -O -swift-version 6 -I Sources/CTinyASR -L .deps/tinyasr/target/release \
        Sources/TinySR/{Audio,Profiles,Recognition,LiveRecognition,SpeechAnalyzer,Indicator/SpeechLevels}.swift Tools/Measure.swift -o "$dir/measure"
    "$dir/measure" "$app/Contents/Resources/Models" "$dir"/{en,ru}.wav
fi
