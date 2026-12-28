#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# The standalone Apple Command Line Tools ship Swift Testing outside SwiftPM's search path.
developer="$(xcode-select -p)/Library/Developer"
extra=()
if [[ -d "$developer/Frameworks/Testing.framework" ]]; then
    extra=(-Xswiftc "-F$developer/Frameworks" -Xlinker "-F$developer/Frameworks"
           -Xlinker -rpath -Xlinker "$developer/Frameworks"
           -Xlinker -rpath -Xlinker "$developer/usr/lib")
fi
swift test --disable-xctest --enable-swift-testing ${extra[@]+"${extra[@]}"} "$@"
