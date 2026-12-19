#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
src=spikes/result-lifetime
if [ "${1-}" = finder ]; then
    count=${2-1}
    if [ "$#" -gt 2 ] || { [ "$count" != 1 ] && [ "$count" != 10 ]; }; then
        echo "usage: $0 finder [1|10]" >&2
        exit 2
    fi
fi
mkdir -p "$src/build"
out=$(mktemp -d "$src/build/run.XXXXXXXX")
app="$out/ResultLifetime.app"
bin="$app/Contents/MacOS/ResultLifetime"
mkdir -p "$app/Contents/MacOS"
sed "s/__RUN__/$(uuidgen)/" "$src/Info.plist" > "$app/Contents/Info.plist"
git archive 6490eb0 Shelf/Items Shelf/Shelf ShelfTests/DeferredPromiseReceiver.swift Shelf/Resources/Shelf.entitlements | tar -x -C "$out"
(
    cd "$out"
    "$root/scripts/build-check.sh" "$root/$bin" "$root/$src/run.sh" \
        -O -target "$(uname -m)-apple-macos14.0" -- \
        Shelf/Items/*.swift Shelf/Shelf/*.swift ShelfTests/DeferredPromiseReceiver.swift \
        "$root/Shelf/Items/ResultTransfers.swift" "$root/Shelf/App/ResultTermination.swift" "$root/$src"/*.swift
)
codesign --sign - --entitlements "$out/Shelf/Resources/Shelf.entitlements" "$app"
codesign --verify "$app"
echo "$bin"
case "${1:-test}" in
    build) ;;
    finder)
        targets="$out/Finder-${out##*.}"
        mkdir "$targets"
        set --
        for i in $(seq 1 "$count"); do
            mkdir "$targets/Drop-$i"
            set -- "$@" "$targets/Drop-$i"
        done
        echo "各 Drop フォルダに index.html を 1 回ずつドラッグし、パネルの「終了」を押してください。"
        echo "保存先: $targets"
        open "$targets"
        "$bin" product > "$out/sender.log"
        exec sh "$src/check-finder.sh" "$out/sender.log" "$@"
        ;;
    drag|promise|delayed|early|product|product-delayed|accept-only|receive) exec "$bin" "$1" ;;
    test)
        "$bin" destinations
        trap 'kill $(jobs -p) 2>/dev/null || :; wait; exit 1' HUP INT TERM
        "$bin" current > "$out/current.log" 2>&1 &
        current_pid=$!
        "$bin" compare > "$out/compare.log" 2>&1 &
        compare_pid=$!
        current_status=0
        compare_status=0
        wait "$current_pid" || current_status=$?
        wait "$compare_pid" || compare_status=$?
        trap - HUP INT TERM
        cat "$out/current.log" "$out/compare.log"
        if [ "$current_status" -ne 0 ] || [ "$compare_status" -ne 0 ]; then
            echo "current exited $current_status, compare exited $compare_status" >&2
            exit 1
        fi
        run=$(uuidgen)
        status=0
        "$bin" interrupt "$run" || status=$?
        if [ "$status" != 86 ]; then echo "unexpected exit $status" >&2; exit 1; fi
        "$bin" recover "$run"
        ;;
    *) echo "usage: $0 [test|build|finder [1|10]|drag|promise|delayed|early|product|product-delayed|accept-only|receive]" >&2; exit 2 ;;
esac
