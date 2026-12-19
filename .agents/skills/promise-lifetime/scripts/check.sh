#!/bin/sh
set -eu
cd "$(dirname "$0")/../../../.."

scripts=.agents/skills/promise-lifetime/scripts
cache=build/promise-lifetime
mkdir -p "$cache"
work=$(mktemp -d "$cache/run.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
set -- Shelf/Items/*.swift Shelf/Shelf/*.swift ShelfTests/DeferredPromiseReceiver.swift "$scripts/PromiseLifetime.swift"

inputs() {
    uname -m
    compiler=$(xcrun -f swiftc)
    stat -Lf '%N %i %m %z' "$compiler"
    xcrun --show-sdk-build-version
    shasum -a 256 "$scripts/check.sh" "$@"
}

inputs "$@" > "$work/inputs"
key=$(shasum -a 256 "$work/inputs")
check="$cache/check-${key%% *}"
if [ ! -x "$check" ]; then
    xcrun swiftc -swift-version 6 -parse-as-library -whole-module-optimization "$@" -o "$work/check"
    inputs "$@" > "$work/compiled"
    cmp "$work/inputs" "$work/compiled"
    mv "$work/check" "$check"
fi
"$check" "$work"
