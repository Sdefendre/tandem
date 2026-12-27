#!/bin/sh
# macOS 15+, Apple Silicon. No live input, screen capture or credentials required.
set -eu
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=15.0
out=../.build
mkdir -p "$out/tmp"
export TMPDIR="$(cd "$out/tmp" && pwd)"
blood --version
blood pkg lock
blood check --all-errors
blood lint
blood test
blood build
blood build --release
blood test --engine native --release
./build-app.sh
echo 'PASS bundled app hidden startup'
python3 tests/stdio.py "$out/tandem-blood"
python3 tests/loopback.py "$out/tandem-blood"
python3 tests/signals.py "$out/tandem-blood"
clang -std=c23 -fobjc-arc -framework Carbon -framework Foundation -framework AppKit \
    -framework ApplicationServices -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo -framework Speech \
    -framework AVFoundation -framework EventKit -framework Security -framework LocalAuthentication \
    native/bridge.m native/accessibility.m tests/blackout.m -o "$out/blackout"
clang -std=c23 -fobjc-arc -framework Carbon -framework Foundation -framework AppKit \
    -framework ApplicationServices -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo -framework Speech \
    -framework AVFoundation -framework EventKit -framework Security -framework LocalAuthentication \
    native/bridge.m native/transport.m native/overlay.m tests/probes.m -o "$out/blood-probes"
"$out/blood-probes"
python3 tests/prefetch.py "$out/blood-probes"
"$out/blackout"
answer="$(printf 'return 6 * 7' | "$out/TandemScriptBlood")"
test "$answer" = '42'
echo 'PASS AppleScript helper arithmetic'
"$out/tandem-blood" --permissions | python3 -c '
import json, sys
fields = set(json.load(sys.stdin))
assert fields == {"bundle", "AXIsProcessTrusted", "CGPreflightScreenCaptureAccess", "microphone", "speech", "calendar"}
print("PASS permission status fields")
'
clang -std=c23 -fobjc-arc -framework Carbon -framework Foundation -framework AppKit \
    -framework ApplicationServices -framework Speech -framework AVFoundation -framework EventKit \
    native/bridge.m native/transport.m native/speech.m tests/panel.m -o "$out/panel-test"
"$out/panel-test"
if [ -x "$out/debug/tandem" ]; then
    python3 tests/reference.py "$out/debug/tandem" "$out/tandem-blood"
else
    echo "SKIP Swift metadata comparison (build the Swift CLI first)"
fi
