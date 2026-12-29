#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" == --coreml ]]; then
    app=dist/gpu/TinySR.app
    bin=.build/encoder/TinySR
else
    app=dist/TinySR.app
    bin="$(swift build -c release --show-bin-path)/TinySR"
fi
resources="$app/Contents/Resources"
mkdir -p "$resources/Models" "$app/Contents/MacOS" .build/TinySR.iconset
if [[ ! -e .build/TinySR.icns || Tools/Icon.swift -nt .build/TinySR.icns ]]; then
    swift Tools/Icon.swift .build/TinySR.iconset
    iconutil -c icns .build/TinySR.iconset -o .build/TinySR.icns
fi
install -m 755 "$bin" "$app/Contents/MacOS/TinySR"
strip -x "$app/Contents/MacOS/TinySR"
cp Resources/Info.plist "$app/Contents/"
cp .build/TinySR.icns Resources/*LICENSE.txt Resources/Notices.txt "$resources/"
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
du -sh "$app" "$app/Contents/MacOS/TinySR"
