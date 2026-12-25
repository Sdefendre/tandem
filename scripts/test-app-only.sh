#!/bin/bash
# Exercise both real packaging paths without replacing an installed bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
preview=$(mktemp -d)
trap 'rm -rf "$preview"' EXIT
export TANDEM_SIGN_IDENTITY=-
bin="$(swift build -c debug --show-bin-path)"
had_cli=false
if [[ -e "$bin/tandem" ]]; then had_cli=true; fi

TANDEM_OUTPUT_DIR="$preview/app" scripts/bundle-app.sh debug --app-only
if [[ "$had_cli" == false && -e "$bin/tandem" ]]; then
    echo 'The app-only build unexpectedly produced the CLI.' >&2
    exit 1
fi

TANDEM_OUTPUT_DIR="$preview/full" scripts/bundle-app.sh debug
test -x "$bin/tandem"
for variant in app full; do
    bundle="$preview/$variant/Tandem.app"
    test -x "$bundle/Contents/MacOS/TandemApp"
    test -x "$bundle/Contents/MacOS/TandemScript"
    codesign --verify --deep --strict "$bundle"
done
diff -qr "$preview/app/Tandem.app" "$preview/full/Tandem.app"
echo 'The signed debug previews match.'
