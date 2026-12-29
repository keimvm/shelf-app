#!/bin/sh
# Presses real keys in a copy of the product with its own bundle ID, and looks where they arrive.
# Only "run" takes the pointer, the keyboard and the clipboard. It does not build, so that nobody is surprised by its start.
set -eu
cd "$(dirname "$0")/../.."

usage() {
    cat >&2 <<'USAGE'
usage: tests/keyboard/run.sh build | check | run
  build  ビルドだけを行う
  check  始められる状態かを調べる。ポインタ、キー入力、クリップボード、前面のアプリには触れない
  run    最長 5 分間、ポインタ、キー入力、クリップボードを占有して検証する
USAGE
    exit 2
}
[ "$#" = 1 ] || usage
mode=$1
case "$mode" in build | check | run) ;; *) usage ;; esac

. tests/input.sh
input_fixture keyboard OkinekoKeyboard Field
field=$build/apps/Field.app

sources() {
    find Shelf Shelf.xcodeproj "$here" tests/prepare.py tests/input.sh tests/EventLog.swift tests/InputDriver.swift \
        -type f ! -name .DS_Store ! -name README.md ! -path '*/xcuserdata/*' -print0 | sort -z | xargs -0 shasum | shasum
}

if [ "$mode" = build ]; then
    rm -f "$build/built"
    before=$(sources)
    build_input_product
    compile_input_tool tests/EventLog.swift "$here/Field.swift" -o "$build/peer"
    install_input_peer Field regular
    compile_input_tool tests/InputDriver.swift "$here/Driver.swift" "$here/Safety.swift" -o "$build/driver"
    unregister_input_apps
    echo "$before" >"$build/built"
    exit 0
fi

if [ ! -f "$build/built" ] || [ "$(cat "$build/built")" != "$(sources)" ]; then
    echo "今のソースのビルドがありません。先に $here/run.sh build を実行してください。" >&2
    exit 2
fi

start_input_run
run_input_driver "$mode" "$record" "$product" "$field"
