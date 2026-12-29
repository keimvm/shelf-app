#!/bin/sh
# Builds Okineko (Release) into build/DerivedData.noindex and prints the path of Okineko.app.
set -eu
cd "$(dirname "$0")/.."

scripts/with-xcode.sh xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData.noindex -quiet build >&2
echo "$PWD/build/DerivedData.noindex/Build/Products/Release/Okineko.app"
