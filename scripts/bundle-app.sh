#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo 'Expected debug or release' >&2; exit 2 ;; esac
swift build -c "$configuration" -j 2
bin="$(swift build -c "$configuration" --show-bin-path)"
app="$PWD/dist/Tandem.app"
mkdir -p "$app/Contents/MacOS"
for name in TandemApp TandemScript; do
    install -m 755 "$bin/$name" "$app/Contents/MacOS/$name"
done
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>TandemApp</string>
  <key>CFBundleIdentifier</key><string>com.sdefendre.Tandem</string>
  <key>CFBundleName</key><string>Tandem</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Dictate a task to Tandem.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcribe your spoken task. Apple may process audio if on-device recognition is unavailable.</string>
  <key>NSAppleEventsUsageDescription</key><string>Control another app with a script you approve.</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/TandemScript"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "$app"
