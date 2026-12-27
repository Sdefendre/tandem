#!/bin/sh
set -eu
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=15.0
out=../.build
app="$out/Tandem Blood.app/Contents"
mkdir -p "$app/MacOS"
plutil -lint Info.plist
cp Info.plist "$app/"
blood build --release -o "$out/tandem-blood"
blood build tandem.script.main --release -o "$out/TandemScriptBlood"
cp "$out/TandemScriptBlood" "$app/MacOS/"
blood build tandem.app.main --release -o "$app/MacOS/TandemBlood"
"$app/MacOS/TandemBlood" --smoke
