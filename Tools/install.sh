#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination="$HOME/Applications/TinySR.app"
bundle_id() {
    /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null
}
if [[ -e "$destination" && "$(bundle_id "$destination")" != local.tinysr.dictation ]]; then
    echo "$destination belongs to another app." >&2
    exit 1
fi
previous="$destination"
legacy="$HOME/Applications/KeyMic.app"
if [[ ! -e "$destination" && -d "$legacy" && "$(bundle_id "$legacy")" == local.keymic.dictation ]]; then
    previous="$legacy"
fi
is_running() {
    pgrep -x TinySR >/dev/null || { [[ "$previous" == "$legacy" ]] && pgrep -x KeyMic >/dev/null; }
}
require_idle_application() {
    if is_running; then
        echo "Quit $(basename "$previous" .app) before installing an update." >&2
        exit 1
    fi
}
require_idle_application
mkdir -p "$HOME/Applications"
stage="$(mktemp -d "$HOME/Applications/.TinySR-XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
source_app=dist/TinySR.app
if [[ "${1:-}" == --coreml ]]; then source_app=dist/gpu/TinySR.app; fi
ditto "$source_app" "$stage/TinySR.app"
codesign --verify --strict "$stage/TinySR.app"
if [[ "$(bundle_id "$stage/TinySR.app")" != local.tinysr.dictation ]]; then
    echo "Expected a TinySR build." >&2
    exit 1
fi
# Launch Services can reopen the old process while the new bundle is staged.
# Swapping a running app can leave old code in memory with new resources.
require_idle_application
permission_change=false
if [[ -e "$previous" ]]; then
    # macOS associates privacy decisions with the previous designated requirement.
    # An ad hoc build's requirement changes even if the bundle ID stays the same.
    old_requirement="$(codesign -d -r- "$previous" 2>&1 | sed -En 's/^(# )?designated => //p')" || old_requirement=""
    if [[ -z "$old_requirement" ]] || ! codesign --verify --strict --test-requirement="=$old_requirement" "$stage/TinySR.app" 2>/dev/null; then
        permission_change=true
    fi
    mv "$previous" "$stage/old.app"
    if is_running; then
        mv "$stage/old.app" "$previous"
        echo "The app reopened during the update. Quit it and retry." >&2
        exit 1
    fi
fi
if ! mv "$stage/TinySR.app" "$destination"; then
    if [[ -d "$stage/old.app" ]]; then mv "$stage/old.app" "$previous"; fi
    exit 1
fi
echo "Installed $destination"
if [[ "$permission_change" == true ]]; then
    echo "TinySR’s signing identity changed. macOS may still show the old permissions as enabled."
    echo "If Accessibility is unavailable, remove TinySR in Privacy & Security > Accessibility and add $destination."
    echo "In TinySR, click Allow beside Microphone if prompted. See Docs/Guide.md for permission recovery."
fi
