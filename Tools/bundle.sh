#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" == --coreml ]]; then
    app=dist/gpu/KeyMic.app
    bin=.build/encoder/KeyMic
else
    app=dist/KeyMic.app
    bin="$(swift build -c release --show-bin-path)/KeyMic"
fi
resources="$app/Contents/Resources"
mkdir -p "$resources/Models" "$app/Contents/MacOS" .build/KeyMic.iconset
if [[ ! -e .build/KeyMic.icns || Tools/Icon.swift -nt .build/KeyMic.icns ]]; then
    swift Tools/Icon.swift .build/KeyMic.iconset
    iconutil -c icns .build/KeyMic.iconset -o .build/KeyMic.icns
fi
install -m 755 "$bin" "$app/Contents/MacOS/KeyMic"
strip -x "$app/Contents/MacOS/KeyMic"
cp Resources/Info.plist "$app/Contents/"
cp .build/KeyMic.icns Resources/*LICENSE.txt Resources/Notices.txt "$resources/"
cp .deps/models/{en-ru-uk.tzf,tinylid.bin,silero_vad.onnx} "$resources/Models/"
checksum="$PWD/Resources/Models.sha256"
(cd "$resources/Models" && shasum -c -a 256 "$checksum")
if [[ "${1:-}" == --coreml ]]; then
    rm -rf "$resources/Models/Encoder.mlmodelc"
    cp -R .build/encoder/Encoder.mlmodelc "$resources/Models/"
fi
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --strict --verbose "$app"
du -sh "$app" "$app/Contents/MacOS/KeyMic"
