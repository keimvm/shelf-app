#!/bin/sh
set -eu
cd "$(dirname "$0")"
exe=build/Selection.app/Contents/MacOS/Selection
token=$(uuidgen)
uptime
sysctl -n hw.logicalcpu
"$exe" seed "$token"
if [ "${1-}" = profile ]; then
    "$exe" profile "$token" &
    pid=$!
    sample "$pid" 2 -file build/profile.txt
    wait "$pid"
else
    "$exe" bench "$token"
fi
