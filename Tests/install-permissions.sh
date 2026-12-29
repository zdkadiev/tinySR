#!/bin/bash
# Exercise real signed bundles under a temporary home. No permission changes.
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
export HOME="$temp/home"
mkdir -p "$temp/Tools" "$temp/dist/TinySR.app/Contents/MacOS" "$temp/bin"
cp Tools/install.sh "$temp/Tools/"
cp Resources/Info.plist "$temp/dist/TinySR.app/Contents/"
# Ignore the developer's running app, which belongs to a different home.
printf '#!/bin/sh\nexit 1\n' > "$temp/bin/pgrep"
# Permission changes must always be user initiated, even in a throwaway home.
printf '#!/bin/sh\ntouch "$HOME/reset-attempt"\nexit 1\n' > "$temp/bin/tccutil"
chmod +x "$temp/bin/pgrep" "$temp/bin/tccutil"
export PATH="$temp/bin:$PATH"
cd "$temp"

make_fixture() {
    printf 'int main(void) { return %d; }\n' "$1" | xcrun clang -x c - -o dist/TinySR.app/Contents/MacOS/TinySR
    codesign --force --sign - --timestamp=none dist/TinySR.app
}
install_fixture() {
    Tools/install.sh > install.log 2>&1 || { cat install.log; exit 1; }
    cmp dist/TinySR.app/Contents/MacOS/TinySR "$HOME/Applications/TinySR.app/Contents/MacOS/TinySR"
    [[ ! -e "$HOME/reset-attempt" ]] || { echo 'Unexpected privacy reset' >&2; exit 1; }
}

make_fixture 0
install_fixture
if grep -q Accessibility install.log; then echo 'Unexpected upgrade warning on first install' >&2; exit 1; fi
install_fixture
if grep -q Accessibility install.log; then echo 'Unexpected upgrade warning for unchanged code' >&2; exit 1; fi
make_fixture 1
install_fixture
if ! grep -q Microphone install.log || ! grep Accessibility install.log | grep -Fq "$HOME/Applications/TinySR.app"; then
    cat install.log >&2
    echo 'Changed signing requirement did not report how to repair both permissions' >&2
    exit 1
fi
# Migrate only the verified predecessor. Leave unrelated bundles alone.
legacy="$HOME/Applications/KeyMic.app"
mv "$HOME/Applications/TinySR.app" "$legacy"
plist="$legacy/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier org.example.other' "$plist"
install_fixture
[[ -d "$legacy" ]] || { echo 'Unrelated bundle removed' >&2; exit 1; }
mv "$HOME/Applications/TinySR.app" "$temp/other.app"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.keymic.dictation' "$plist"
codesign --force --sign - --timestamp=none "$legacy"
install_fixture
[[ ! -e "$legacy" ]] || { echo 'The previous app was left installed' >&2; exit 1; }
echo 'Installer privacy and migration checks passed.'
