#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
src=spikes/result-lifetime
mkdir -p "$src/build"
out=$(mktemp -d "$src/build/run.XXXXXXXX")
app="$out/ResultLifetime.app"
bin="$app/Contents/MacOS/ResultLifetime"
mkdir -p "$app/Contents/MacOS"
sed "s/__RUN__/$(uuidgen)/" "$src/Info.plist" > "$app/Contents/Info.plist"
git archive 6490eb0 Shelf/Items Shelf/Shelf ShelfTests/DeferredPromiseReceiver.swift Shelf/Resources/Shelf.entitlements | tar -x -C "$out"
xcrun swiftc -swift-version 6 -parse-as-library -O -whole-module-optimization \
    -target "$(uname -m)-apple-macos14.0" "$out"/Shelf/Items/*.swift "$out"/Shelf/Shelf/*.swift \
    "$out"/ShelfTests/DeferredPromiseReceiver.swift Shelf/Items/ResultTransfers.swift \
    Shelf/App/ResultTermination.swift "$src"/*.swift -o "$bin"
codesign --sign - --entitlements "$out/Shelf/Resources/Shelf.entitlements" "$app"
codesign --verify "$app"
echo "$bin"
case "${1:-test}" in
    build) ;;
    drag|promise|delayed|early|product|product-delayed|accept-only|receive) exec "$bin" "$1" ;;
    test)
        "$bin" destinations
        "$bin" current
        "$bin" compare
        run=$(uuidgen)
        status=0
        "$bin" interrupt "$run" || status=$?
        if [ "$status" != 86 ]; then echo "unexpected exit $status" >&2; exit 1; fi
        "$bin" recover "$run"
        ;;
    *) echo "usage: $0 [test|build|drag|promise|delayed|early|product|product-delayed|accept-only|receive]" >&2; exit 2 ;;
esac
