#!/bin/sh
# Usage: render.sh SOURCE_ROOT approval|choice|crowded OUT.png [CHOICE.png [CROWDED.png [LONG_END.png]]]
set -eu
[ $# -ge 3 ] && [ $# -le 6 ] || { echo "usage: $0 SOURCE_ROOT LABEL OUT.png" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$1" && pwd)
label=$2
out=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/app"
cp "$root"/Sources/TandemApp/*.swift "$work/app/"
sed -i '' 's/^@main$//' "$work/app/TandemApp.swift"
sed -i '' 's/private(set) var /var /g' "$work/app/AppModel.swift"
flags=""
if [ -f "$root/Sources/TandemCore/TargetChoice.swift" ]; then flags="-DCHOICE"; fi
swiftc -package-name Tandem -swift-version 6 -parse-as-library -enable-testing -module-name TandemCore \
    -emit-module -emit-module-path "$work/TandemCore.swiftmodule" \
    -emit-library -static -o "$work/libTandemCore.a" "$root"/Sources/TandemCore/*.swift
swiftc -package-name Tandem -swift-version 6 -parse-as-library -module-name TandemApp -I "$work" -L "$work" -lTandemCore \
    "$work"/app/*.swift "$here/PanelEvidence.swift" $flags -o "$work/render"
"$work/render" "$label" "$out"
echo "Wrote $out"
if [ $# -ge 4 ]; then
    "$work/render" choice "$4"
fi
if [ $# -ge 5 ]; then
    "$work/render" crowded "$5"
fi
if [ $# -eq 6 ]; then
    "$work/render" long "$6"
fi
