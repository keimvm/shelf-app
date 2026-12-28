#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

# Respect an explicit choice (including CI's) without changing the system selection.
if [ -z "${DEVELOPER_DIR:-}" ] && [ "$(xcode-select -p)" = /Library/Developer/CommandLineTools ] &&
    [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if [ "$#" = 1 ] && [ "$1" = promises ]; then exec .agents/skills/promise-lifetime/scripts/check.sh; fi

# DiagnosticLog accepts no text made at run time (N11).
if grep -rnE '\b(Logger|OSLog|NSLog|os_log|print|debugPrint|dump)[[:space:]]*\(' Shelf --include='*.swift' | grep -v '^Shelf/Items/DiagnosticLog\.swift:' >&2; then
    echo "ログの出力には DiagnosticLog を使ってください。" >&2
    exit 1
fi

exec /usr/bin/python3 -B scripts/test_runner.py "$@"
