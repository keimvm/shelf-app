#!/bin/sh
# Calls the shelf during real drags and in quick succession, in a copy of the product with its own bundle ID.
# "check" calls it without touching the pointer or the keyboard. "build" only builds.
set -eu
cd "$(dirname "$0")/../.."

usage() {
    echo "usage: $0 build | check | run [--real-shake | --cats | --box | --transfer]" >&2
    exit 2
}
case "$#:${1-}" in
    1:build | 1:check | 1:run) ;;
    2:run) [ "$2" = --real-shake ] || [ "$2" = --cats ] || [ "$2" = --box ] || [ "$2" = --transfer ] || usage ;;
    *) usage ;;
esac
if [ "${2-}" = --real-shake ]; then
    # An installed copy would answer the shake as well.
    for name in Okineko Shelf; do
        if pgrep -xq "$name"; then
            echo "$name が起動しています。本当に振る検証は、Okineko が起動していない Mac で実行してください。" >&2
            exit 2
        fi
    done
fi

. tests/input.sh
input_fixture shelf-window OkinekoShelfWindow Source Receiver
build_input_product
compile_input_tool tests/EventLog.swift "$here/Peer.swift" -o "$build/peer"
for role in $peers; do
    install_input_peer "$role" agent
    actual=$("$build/apps/$role.app/Contents/MacOS/$role" --check-role)
    if [ "$actual" != "$role" ]; then
        echo "$role.app が $actual として起動します。" >&2
        exit 1
    fi
done
compile_input_tool tests/InputDriver.swift "$here/Driver.swift" -o "$build/driver"
if [ "$1" = build ]; then
    unregister_input_apps
    exit 0
fi

mode=$1
start_input_run
set -- "$product" "$build/apps/Source.app" "$build/apps/Receiver.app" "$record" "${2-}"
if [ "$mode" = check ]; then set -- "$@" --without-input; fi
run_input_driver "$@"
