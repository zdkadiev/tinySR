#!/bin/bash
# Exercise real signed bundles under a temporary home. No permission changes.
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
export HOME="$temp/home"
mkdir -p "$temp/Tools" "$temp/dist/KeyMic.app/Contents/MacOS" "$temp/bin"
cp Tools/install.sh "$temp/Tools/"
cp Resources/Info.plist "$temp/dist/KeyMic.app/Contents/"
# Ignore the developer's running app, which belongs to a different home.
printf '#!/bin/sh\nexit 1\n' > "$temp/bin/pgrep"
# Permission changes must always be user initiated, even in a throwaway home.
printf '#!/bin/sh\ntouch "$HOME/reset-attempt"\nexit 1\n' > "$temp/bin/tccutil"
chmod +x "$temp/bin/pgrep" "$temp/bin/tccutil"
export PATH="$temp/bin:$PATH"
cd "$temp"

make_fixture() {
    printf 'int main(void) { return %d; }\n' "$1" | xcrun clang -x c - -o dist/KeyMic.app/Contents/MacOS/KeyMic
    codesign --force --sign - --timestamp=none dist/KeyMic.app
}
install_fixture() {
    Tools/install.sh > install.log 2>&1 || { cat install.log; exit 1; }
    cmp dist/KeyMic.app/Contents/MacOS/KeyMic "$HOME/Applications/KeyMic.app/Contents/MacOS/KeyMic"
    [[ ! -e "$HOME/reset-attempt" ]] || { echo 'Unexpected privacy reset' >&2; exit 1; }
}

make_fixture 0
install_fixture
if grep -q Accessibility install.log; then echo 'Unexpected upgrade warning on first install' >&2; exit 1; fi
install_fixture
if grep -q Accessibility install.log; then echo 'Unexpected upgrade warning for unchanged code' >&2; exit 1; fi
make_fixture 1
install_fixture
if ! grep -q Microphone install.log || ! grep Accessibility install.log | grep -Fq "$HOME/Applications/KeyMic.app"; then
    cat install.log >&2
    echo 'Changed signing requirement did not report how to repair both permissions' >&2
    exit 1
fi
echo 'Installer privacy checks passed.'
