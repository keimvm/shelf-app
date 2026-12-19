#!/bin/sh
set -eu
cd "$(dirname "$0")/../../../.."

root=$PWD
scripts="$root/.agents/skills/promise-lifetime/scripts"
cache=build/promise-lifetime
mkdir -p "$cache"
work=$(mktemp -d "$cache/run.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
(
    cd "$work"
    "$root/scripts/build-check.sh" check "$scripts/check.sh" -- \
        "$root"/Shelf/Items/*.swift "$root"/Shelf/Shelf/*.swift \
        "$root/ShelfTests/DeferredPromiseReceiver.swift" "$scripts/PromiseLifetime.swift"
)
"$work/check" "$work"
