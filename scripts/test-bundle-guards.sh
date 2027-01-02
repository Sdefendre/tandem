#!/bin/bash
# Use disposable source and build directories for negative checks.
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp"/{scripts,.build/debug,Sources/{TandemApp,TandemCore,TandemScript}}
cp scripts/bundle-app.sh "$temp/scripts/"
cd "$temp"
export TANDEM_OUTPUT_DIR="$temp/out"
touch Package.swift Package.resolved Sources/{TandemApp,TandemCore,TandemScript}/Sample.swift
expect_failure() {
    local code="$1" reason="$2" result=0
    shift 2
    scripts/bundle-app.sh "$@" >log 2>&1 || result=$?
    [[ "$code" == "$result" && ! -e "$TANDEM_OUTPUT_DIR" ]]
    grep -Fq -- "$reason" log
}
expect_failure 2 'Expected debug' other
expect_failure 2 'Usage' debug --skip
expect_failure 2 'Usage' debug --skip-build --app-only
expect_failure 2 'requires debug' release --skip-build
expect_failure 1 'Missing' debug --skip-build
touch .build/debug/TandemApp
chmod +x .build/debug/TandemApp
expect_failure 1 'Missing' debug --skip-build
touch .build/debug/TandemScript
chmod +x .build/debug/TandemScript
for input in Sources/{TandemApp,TandemCore,TandemScript}/Sample.swift Package.swift Package.resolved; do
    touch -t 200001010000 Package.swift Package.resolved Sources/{TandemApp,TandemCore,TandemScript}{,/Sample.swift}
    touch -t 200101010000 .build/debug/{TandemApp,TandemScript}
    touch -t 200201010000 "$input"
    product=TandemApp
    if [[ "$input" == *TandemScript* ]]; then product=TandemScript; fi
    expect_failure 1 "newer than $product" debug --skip-build
done
echo '11 guard cases passed'

# Exercise publication with disposable binaries, without signing or opening apps.
touch .build/debug/{TandemApp,TandemScript}
mkdir bin
cat >bin/codesign <<'STUB'
#!/bin/bash
if [[ "$1" == --verify && "$4" == "$TANDEM_OUTPUT_DIR/Tandem.app" ]]; then
    exit "${FAIL_EXISTING_SIGNATURE:-0}"
fi
STUB
chmod +x bin/codesign
export PATH="$temp/bin:$PATH" TANDEM_SIGN_IDENTITY=- TANDEM_REPLACE_ADHOC=0
target="$TANDEM_OUTPUT_DIR/Tandem.app"
lock="$TANDEM_OUTPUT_DIR/.Tandem.app.lock"
mkdir -p "$lock"
if scripts/bundle-app.sh debug --skip-build >log 2>&1; then exit 1; fi
grep -Fq 'Cannot acquire' log
[[ ! -e "$target" ]]
rmdir "$lock"
scripts/bundle-app.sh debug --skip-build
scripts/bundle-app.sh debug --skip-build | grep -F '(unchanged)'
if FAIL_EXISTING_SIGNATURE=1 scripts/bundle-app.sh debug --skip-build >log 2>&1; then exit 1; fi
grep -Fq 'Keeping' log
for name in TandemApp TandemScript; do
    chmod -x "$target/Contents/MacOS/$name"
    if scripts/bundle-app.sh debug --skip-build >log 2>&1; then exit 1; fi
    grep -Fq 'Keeping' log
    TANDEM_REPLACE_ADHOC=1 scripts/bundle-app.sh debug --skip-build
    [[ -x "$target/Contents/MacOS/$name" && ! -e "$target/Tandem.app" && ! -e "$lock" ]]
done
echo 'Publication guards passed'
