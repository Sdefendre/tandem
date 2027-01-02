#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo 'Expected debug or release' >&2; exit 2 ;; esac
products=(TandemApp TandemScript)
if [[ $# -gt 2 || ( $# -eq 2 && "$2" != --app-only && "$2" != --skip-build ) ]]; then
    echo 'Usage: scripts/bundle-app.sh [debug|release [--app-only|--skip-build]]' >&2
    exit 2
fi
if [[ "${2:-}" == --skip-build ]]; then
    # Reuse SwiftPM's local products only after an unchanged debug build.
    if [[ "$configuration" != debug ]]; then
        echo '--skip-build requires debug' >&2
        exit 2
    fi
    bin="$PWD/.build/debug"
    for name in "${products[@]}"; do
        inputs=(Package.swift Package.resolved "Sources/$name")
        if [[ "$name" == TandemApp ]]; then inputs+=(Sources/TandemCore); fi
        if [[ ! -x "$bin/$name" ]]; then
            echo "Missing $bin/$name. Build debug first." >&2
            exit 1
        fi
        newer=$(find "${inputs[@]}" -newer "$bin/$name" -print -quit)
        if [[ -n "$newer" ]]; then
            echo "$newer is newer than $name. Rebuild without --skip-build." >&2
            exit 1
        fi
    done
else
    if [[ "${2:-}" == --app-only ]]; then
        # SwiftPM selects just the last --product if the option is repeated.
        for name in "${products[@]}"; do
            swift build -c "$configuration" -j 2 --product "$name"
        done
    else
        swift build -c "$configuration" -j 2
    fi
    bin="$(swift build -c "$configuration" --show-bin-path)"
fi
destination="${TANDEM_OUTPUT_DIR:-$PWD/dist}"
identity="${TANDEM_SIGN_IDENTITY:--}"
mkdir -p "$destination"
stage=$(mktemp -d "$destination/.stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Tandem.app"
mkdir -p "$app/Contents/MacOS"
for name in "${products[@]}"; do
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
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Dictate a task to Tandem.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcribe your spoken task. Apple may process audio if on-device recognition is unavailable.</string>
  <key>NSAppleEventsUsageDescription</key><string>Control another app with a script you approve.</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "$identity" "$app/Contents/MacOS/TandemScript"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
target="$destination/Tandem.app"
# Serialize inspection, backup and replacement. Otherwise a concurrent mv
# can succeed by moving a staged app *inside* a just-published Tandem.app.
lock="$destination/.Tandem.app.lock"
if ! mkdir "$lock"; then
    echo "Cannot acquire $lock. Check for another packaging process." >&2
    exit 1
fi
trap 'rmdir "$lock"; rm -rf "$stage"' EXIT
if [[ -e "$target" ]]; then
    if [[ -x "$target/Contents/MacOS/TandemApp" && -x "$target/Contents/MacOS/TandemScript" ]] &&
        diff -qr "$target" "$app" >/dev/null &&
        codesign --verify --deep --strict "$target"; then
        echo "$target (unchanged)"
        exit 0
    fi
    if [[ "$identity" == - && "${TANDEM_REPLACE_ADHOC:-0}" != 1 ]]; then
        echo "A changed ad-hoc build can invalidate macOS permissions. Keeping $target." >&2
        echo "Set TANDEM_OUTPUT_DIR to a fresh folder or TANDEM_REPLACE_ADHOC=1 to replace and back up the existing build." >&2
        exit 1
    fi
    backup=$(mktemp -d "$destination/.previous.XXXXXXXX")
    mv "$target" "$backup/Tandem.app"
    echo "Previous app saved in $backup"
fi
if ! mv "$app" "$target"; then
    if [[ -n "${backup:-}" ]]; then mv "$backup/Tandem.app" "$target"; fi
    exit 1
fi
echo "$target"
