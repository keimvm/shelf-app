#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=build/Selection.app
mkdir -p "$app/Contents/MacOS"
tree=$(pwd -P | cksum | cut -d' ' -f1)
sed "s/__TREE__/$tree/" Info.plist > "$app/Contents/Info.plist"
base=build/6490eb0
mkdir -p "$base"
git -C ../.. archive 6490eb0 Shelf/Shelf Shelf/Items ShelfTests/DeferredPromiseReceiver.swift Shelf/Resources/Shelf.entitlements | tar -x -C "$base"
patch -s -F 0 -d "$base/Shelf/Shelf" -p0 < Selection.patch
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" -O -whole-module-optimization \
    "$base"/Shelf/Items/*.swift "$base"/ShelfTests/DeferredPromiseReceiver.swift "$base"/Shelf/Shelf/*.swift *.swift \
    -o "$app/Contents/MacOS/Selection"
codesign --force --sign - --entitlements "$base/Shelf/Resources/Shelf.entitlements" "$app"
codesign --verify --strict "$app"
