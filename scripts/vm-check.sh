#!/bin/sh
# Keep the full VM log, including the artifact location, even on failure.
set -eu
cd "$(dirname "$0")/.."

case "$#:${1-}" in
    1:cats|1:drag|1:transfer)
        mode=$1
        set -- run --artifact build/shelf-window/results -- tests/shelf-window/run.sh run
        if [ "$mode" != drag ]; then set -- "$@" "--$mode"; fi ;;
    1:keyboard)
        set -- run --artifact build/keyboard/results -- /bin/sh -ec \
            'tests/keyboard/run.sh build && tests/keyboard/run.sh check && tests/keyboard/run.sh run' ;;
    *:test|*:run) ;;
    *) echo "usage: $0 cats | drag | transfer | keyboard | test [args...] | run [args...]" >&2; exit 2 ;;
esac

vm=$(command -v macvm || echo "$HOME/.local/bin/macvm")
mkdir -p build
log=$(mktemp build/macvm.XXXXXXXX)
echo "VM のログ $log" >&2
rc=0
"$vm" "$@" >"$log" 2>&1 || rc=$?
tail -n 20 "$log"
exit "$rc"
