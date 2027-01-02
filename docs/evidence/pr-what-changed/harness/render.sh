#!/bin/sh
# Renders Tandem's real PanelView after a scripted type_text + Tab run to a 1440x900 PNG.
# Usage: render.sh SOURCE_ROOT LABEL OUT.png
#   SOURCE_ROOT  a Tandem checkout to build from (this branch, or main at cecefc2)
#   LABEL        caption for the picture, e.g. Before or After
# Builds into a temporary directory and removes it afterwards. Nothing is posted to the desktop.
set -eu
[ $# -eq 3 ] || { echo "usage: $0 SOURCE_ROOT LABEL OUT.png" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$1" && pwd)
label=$2
out=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Without the change check (main), the executor ends UI actions with a fixed message: main/Responder.swift.
responder=$here/Responder.swift
[ -f "$root/Sources/TandemCore/UIDiff.swift" ] || responder=$here/main/Responder.swift

# Shim, applied to a temporary copy only: drop the menu bar app's @main, and let the harness set the
# goal row and feed AgentLoop events through AppModel's real trail plumbing.
mkdir "$work/app"
cp "$root"/Sources/TandemApp/*.swift "$work/app/"
sed -i '' 's/^@main$//' "$work/app/TandemApp.swift"
sed -i '' -e 's/private func record(_ event: AgentEvent)/func record(_ event: AgentEvent)/' \
          -e 's/private(set) var trail:/var trail:/' "$work/app/AppModel.swift"
grep -q '^    func record(_ event: AgentEvent)' "$work/app/AppModel.swift"
grep -q '^    var trail:' "$work/app/AppModel.swift"

swiftc -j 2 -swift-version 6 -package-name Tandem -parse-as-library -enable-testing -module-name TandemCore \
    -emit-module -emit-module-path "$work/TandemCore.swiftmodule" \
    -emit-library -static -o "$work/libTandemCore.a" "$root"/Sources/TandemCore/*.swift
swiftc -j 2 -swift-version 6 -package-name Tandem -parse-as-library -module-name TandemApp -I "$work" -L "$work" -lTandemCore \
    "$work"/app/*.swift "$here/PanelEvidence.swift" "$responder" -o "$work/render"
"$work/render" "$label" "$out"
echo "Wrote $out"
