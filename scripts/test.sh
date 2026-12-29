#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

if [ "$#" = 1 ] && [ "$1" = promises ]; then
    exec scripts/with-xcode.sh .agents/skills/promise-lifetime/scripts/check.sh
fi
if [ "${1-}" = --plan ]; then
    exec /usr/bin/python3 -B scripts/test_runner.py "$@"
fi

# DiagnosticLog accepts no text made at run time (N11).
if grep -rnE '\b(Logger|OSLog|NSLog|os_log|print|debugPrint|dump)[[:space:]]*\(' Shelf --include='*.swift' | grep -v '^Shelf/Items/DiagnosticLog\.swift:' >&2; then
    echo "ログの出力には DiagnosticLog を使ってください。" >&2
    exit 1
fi

exec scripts/with-xcode.sh /usr/bin/python3 -B scripts/test_runner.py "$@"
