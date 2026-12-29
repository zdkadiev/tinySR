#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" == --coreml ]]; then
    app=dist/gpu/tinySR.app
    bin=.build/encoder/tinySR
else
    app=dist/tinySR.app
    bin="$(swift build -c release --show-bin-path)/tinySR"
fi
# Stage from scratch so a case-only upgrade cannot retain an old
# executable, icon or bundle name on case-insensitive APFS.
destination="$app"
mkdir -p "$(dirname "$destination")"
stage="$(mktemp -d "$(dirname "$destination")/.bundle-XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/tinySR.app"
resources="$app/Contents/Resources"
mkdir -p "$resources/Models" "$app/Contents/MacOS" .build/tinySR.iconset
if [[ ! -e .build/tinySR.icns || Tools/Icon.swift -nt .build/tinySR.icns ]]; then
    swift Tools/Icon.swift .build/tinySR.iconset
    iconutil -c icns .build/tinySR.iconset -o .build/tinySR.icns
fi
install -m 755 "$bin" "$app/Contents/MacOS/tinySR"
strip -x "$app/Contents/MacOS/tinySR"
cp Resources/Info.plist "$app/Contents/"
cp .build/tinySR.icns "$resources/tinySR.icns"
cp Resources/*LICENSE.txt Resources/Notices.txt "$resources/"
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
if [[ -e "$destination" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" == local.tinysr.dictation ]]
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
    exit 1
fi
du -sh "$destination" "$destination/Contents/MacOS/tinySR"
