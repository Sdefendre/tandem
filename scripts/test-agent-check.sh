#!/bin/bash
# No Swift invocation or signing. Exercise the wrapper with temporary stand-ins.
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
mkdir "$temp/scripts"
cp scripts/agent-check.py "$temp/scripts/"
cd "$temp"
cat >swift <<'STUB'
#!/bin/bash
set -eu
if env | grep -q '^TANDEM_'; then exit 10; fi
echo "$*" >>calls
if [[ "$1" == "${FAIL_ON:-}" ]]; then exit 31; fi
STUB
cat >scripts/bundle-app.sh <<'STUB'
#!/bin/bash
set -eu
[[ "$*" == "debug --skip-build" && -d "$TANDEM_OUTPUT_DIR" ]]
[[ "$(env | grep -c '^TANDEM_')" == 1 ]]
echo "$TANDEM_OUTPUT_DIR" >output
exit "${BUNDLE_STATUS:-0}"
STUB
chmod +x swift scripts/bundle-app.sh
export PATH="$temp:$PATH" TANDEM_LOCAL_E2E=1 TANDEM_VISUAL_PROBE=1 TANDEM_RENDER_EVIDENCE=fixture
export TANDEM_OUTPUT_DIR=fixture TANDEM_SIGN_IDENTITY=test TANDEM_REPLACE_ADHOC=1
result=0
FAIL_ON=test python3 scripts/agent-check.py verify || result=$?
[[ "$result" == 31 && ! -f output ]]
diff -u <(printf '%s\n' 'build --force-resolved-versions -j 2' 'test --force-resolved-versions -j 2') calls
BUNDLE_STATUS=17 python3 scripts/agent-check.py verify || result=$?
[[ "$result" == 17 && ! -e "$(cat output)" ]]
python3 scripts/agent-check.py verify
[[ ! -e "$(cat output)" ]]
echo 'Offline verification guards passed'
