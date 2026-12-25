#!/bin/sh
# Reconstruct the observed log-tail pattern, then isolate the status-only fix.
mode=$1
shift
swift "$@" > "$HOME/check.log" 2>&1
rc=$?
if [ "$mode" = preserve ]; then
    tail -n 12 "$HOME/check.log"
    exit "$rc"
fi
tail -n 12 "$HOME/check.log"
