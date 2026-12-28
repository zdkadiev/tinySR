#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination="$HOME/Applications/KeyMic.app"
if [[ -e "$destination" && "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist")" != local.keymic.dictation ]]; then
    echo "$destination belongs to another app." >&2
    exit 1
fi
require_idle_application() {
    if pgrep -x KeyMic >/dev/null; then
        echo "Quit KeyMic before installing an update." >&2
        exit 1
    fi
}
require_idle_application
mkdir -p "$HOME/Applications"
stage="$(mktemp -d "$HOME/Applications/.KeyMic-XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto dist/KeyMic.app "$stage/KeyMic.app"
codesign --verify --strict "$stage/KeyMic.app"
# Launch Services can reopen the old process while the new bundle is staged.
# Swapping a running app can leave old code in memory with new resources.
require_idle_application
if [[ -e "$destination" ]]; then
    mv "$destination" "$stage/old.app"
    if pgrep -x KeyMic >/dev/null; then
        mv "$stage/old.app" "$destination"
        echo "KeyMic reopened during the update. Quit it and retry." >&2
        exit 1
    fi
fi
if ! mv "$stage/KeyMic.app" "$destination"; then
    if [[ -d "$stage/old.app" ]]; then mv "$stage/old.app" "$destination"; fi
    exit 1
fi
echo "Installed $destination"
