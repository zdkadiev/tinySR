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
source_app=dist/KeyMic.app
if [[ "${1:-}" == --coreml ]]; then source_app=dist/gpu/KeyMic.app; fi
ditto "$source_app" "$stage/KeyMic.app"
codesign --verify --strict "$stage/KeyMic.app"
# Launch Services can reopen the old process while the new bundle is staged.
# Swapping a running app can leave old code in memory with new resources.
require_idle_application
permission_change=false
if [[ -e "$destination" ]]; then
    # macOS associates privacy decisions with the previous designated requirement.
    # An ad hoc build's requirement changes even if the bundle ID stays the same.
    old_requirement="$(codesign -d -r- "$destination" 2>&1 | sed -En 's/^(# )?designated => //p')" || old_requirement=""
    if [[ -z "$old_requirement" ]] || ! codesign --verify --strict --test-requirement="=$old_requirement" "$stage/KeyMic.app" 2>/dev/null; then
        permission_change=true
    fi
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
if [[ "$permission_change" == true ]]; then
    echo "KeyMic’s signing identity changed. macOS may still show the old permissions as enabled."
    echo "If Accessibility is unavailable, remove KeyMic in Privacy & Security > Accessibility and add $destination."
    echo "In KeyMic, click Allow beside Microphone if prompted. See README.md for a targeted reset."
fi
