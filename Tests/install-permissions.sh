#!/bin/bash
# Exercise real signed bundles under a temporary home. No permission changes.
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
export HOME="$temp/home"
unset TINYSR_INSTALL_DIR
mkdir -p "$temp/Tools" "$temp/dist/tinySR.app/Contents/MacOS" "$temp/bin"
cp Tools/install.sh "$temp/Tools/"
cp Resources/Info.plist "$temp/dist/tinySR.app/Contents/"
# Ignore the developer's running app, which belongs to a different home.
printf '#!/bin/sh\nexit 1\n' > "$temp/bin/pgrep"
# Permission changes must always be user initiated, even in a throwaway home.
printf '#!/bin/sh\ntouch "$HOME/reset-attempt"\nexit 1\n' > "$temp/bin/tccutil"
chmod +x "$temp/bin/pgrep" "$temp/bin/tccutil"
export PATH="$temp/bin:$PATH"
cd "$temp"

make_fixture() {
    printf 'int main(void) { return %d; }\n' "$1" | xcrun clang -x c - -o dist/tinySR.app/Contents/MacOS/tinySR
    codesign --force --sign - --timestamp=none dist/tinySR.app
}
install_fixture() {
    Tools/install.sh > install.log 2>&1 || { cat install.log; exit 1; }
    ls -1 "$HOME/Applications" | grep -Fxq tinySR.app
    [[ "$(ls -1 "$HOME/Applications/tinySR.app/Contents/MacOS")" == tinySR ]]
    cmp dist/tinySR.app/Contents/MacOS/tinySR "$HOME/Applications/tinySR.app/Contents/MacOS/tinySR"
    [[ ! -e "$HOME/reset-attempt" ]] || { echo 'Unexpected privacy reset' >&2; exit 1; }
}

make_fixture 0
install_fixture
if grep -q Accessibility install.log; then echo 'Unexpected upgrade warning on first install' >&2; exit 1; fi
install_fixture
if grep -q Accessibility install.log; then echo 'Unexpected upgrade warning for unchanged code' >&2; exit 1; fi
make_fixture 1
install_fixture
if ! grep -q Microphone install.log || ! grep Accessibility install.log | grep -Fq "$HOME/Applications/tinySR.app"; then
    cat install.log >&2
    echo 'Changed signing requirement did not report how to repair both permissions' >&2
    exit 1
fi
# Exercise both historical spellings, including case-preserving APFS.
for old in TinySR "Tiny SR"; do
    mv "$HOME/Applications/tinySR.app" "$temp/old.app"
    previous="$HOME/Applications/$old.app"
    mv "$temp/old.app" "$previous"
    for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
        plutil -replace "$key" -string "$old" "$previous/Contents/Info.plist"
    done
    mv "$previous/Contents/MacOS/tinySR" "$temp/executable"
    mv "$temp/executable" "$previous/Contents/MacOS/$old"
    codesign --force --sign - --timestamp=none "$previous"
    install_fixture
    if ls -1 "$HOME/Applications" | grep -Fxq "$old.app"; then exit 1; fi
done

# Migrate only the verified predecessor. Leave unrelated bundles alone.
legacy="$HOME/Applications/KeyMic.app"
mv "$HOME/Applications/tinySR.app" "$legacy"
plist="$legacy/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier org.example.other' "$plist"
install_fixture
[[ -d "$legacy" ]] || { echo 'Unrelated bundle removed' >&2; exit 1; }
mv "$HOME/Applications/tinySR.app" "$temp/other.app"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.keymic.dictation' "$plist"
codesign --force --sign - --timestamp=none "$legacy"
install_fixture
[[ ! -e "$legacy" ]] || { echo 'The previous app was left installed' >&2; exit 1; }
# A developer may already have the app in /Applications. Simulate an
# explicit upgrade of that location without ever touching the system copy.
mkdir "$temp/Applications"
mv "$HOME/Applications/tinySR.app" "$temp/Applications/TinySR.app"
TINYSR_INSTALL_DIR="$temp/Applications" Tools/install.sh > install.log
ls -1 "$temp/Applications" | grep -Fxq tinySR.app
[[ ! -e "$HOME/Applications/tinySR.app" ]]
echo 'Installer privacy and migration checks passed.'
