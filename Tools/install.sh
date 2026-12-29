#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
directory="${TINYSR_INSTALL_DIR:-$HOME/Applications}"
destination="$directory/tinySR.app"
bundle_id() {
    /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null
}
if [[ -e "$destination" && "$(bundle_id "$destination")" != local.tinysr.dictation ]]; then
    echo "$destination belongs to another app." >&2
    exit 1
fi
previous="$destination"
# Enumerate the actual directory entries. A case-insensitive lookup alone
# cannot tell which spelling to restore if an update fails.
for candidate in "$directory"/*.app; do
    case "${candidate##*/}" in
        tinySR.app) previous="$candidate"; break ;;
        TinySR.app|"Tiny SR.app")
            if [[ "$(bundle_id "$candidate")" == local.tinysr.dictation ]]; then previous="$candidate"; fi ;;
    esac
done
legacy="$directory/KeyMic.app"
if [[ ! -e "$previous" && -d "$legacy" && "$(bundle_id "$legacy")" == local.keymic.dictation ]]; then
    previous="$legacy"
fi
is_running() {
    pgrep -x tinySR >/dev/null || pgrep -x TinySR >/dev/null || pgrep -x "Tiny SR" >/dev/null || { [[ "$previous" == "$legacy" ]] && pgrep -x KeyMic >/dev/null; }
}
require_idle_application() {
    if is_running; then
        echo "Quit $(basename "$previous" .app) before installing an update." >&2
        exit 1
    fi
}
require_idle_application
mkdir -p "$directory"
stage="$(mktemp -d "$directory/.tinySR-XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
source_app=dist/tinySR.app
if [[ "${1:-}" == --coreml ]]; then source_app=dist/gpu/tinySR.app; fi
ditto "$source_app" "$stage/tinySR.app"
codesign --verify --strict "$stage/tinySR.app"
if [[ "$(bundle_id "$stage/tinySR.app")" != local.tinysr.dictation ]]; then
    echo "Expected a tinySR build." >&2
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
    if [[ -z "$old_requirement" ]] || ! codesign --verify --strict --test-requirement="=$old_requirement" "$stage/tinySR.app" 2>/dev/null; then
        permission_change=true
    fi
    mv "$previous" "$stage/old.app"
    if is_running; then
        mv "$stage/old.app" "$previous"
        echo "The app reopened during the update. Quit it and retry." >&2
        exit 1
    fi
fi
if ! mv "$stage/tinySR.app" "$destination"; then
    if [[ -d "$stage/old.app" ]]; then mv "$stage/old.app" "$previous"; fi
    exit 1
fi
echo "Installed $destination"
if [[ "$permission_change" == true ]]; then
    echo "tinySR’s signing identity changed. macOS may still show the old permissions as enabled."
    echo "If Accessibility is unavailable, remove tinySR in Privacy & Security > Accessibility and add $destination."
    echo "In tinySR, click Allow beside Microphone if prompted. See Docs/Guide.md for permission recovery."
fi
