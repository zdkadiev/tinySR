#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination="$HOME/Applications/KeyMic.app"
if [[ -e "$destination" && "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")" != local.keymic.dictation ]]; then
    echo "$destination belongs to another app." >&2
    exit 1
fi
if pgrep -x KeyMic >/dev/null; then
    echo "Quit KeyMic before installing an update." >&2
    exit 1
fi
mkdir -p "$HOME/Applications"
stage="$(mktemp -d "$HOME/Applications/.KeyMic-XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto dist/KeyMic.app "$stage/KeyMic.app"
codesign --verify --strict "$stage/KeyMic.app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/old.app"; fi
if ! mv "$stage/KeyMic.app" "$destination"; then
    if [[ -d "$stage/old.app" ]]; then mv "$stage/old.app" "$destination"; fi
    exit 1
fi
echo "Installed $destination"
