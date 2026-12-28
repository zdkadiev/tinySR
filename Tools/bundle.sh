#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/KeyMic.app
resources="$app/Contents/Resources"
bin="$(swift build -c release --show-bin-path)/KeyMic"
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
(cd "$resources/Models" && shasum -c -a 256 ../../../../../Resources/Models.sha256)
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --strict --verbose "$app"
du -sh "$app" "$app/Contents/MacOS/KeyMic"
