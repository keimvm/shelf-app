#!/bin/sh
# Build with the same figurine as the shelf. No launch of Okineko is needed.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 6 -parse-as-library scripts/make-icon.swift Shelf/Cats/Coat.swift \
    Shelf/Views/CatDesign.swift Shelf/Views/CatFur.swift Shelf/Views/CatHead.swift Shelf/Views/CatPose.swift \
    Shelf/Views/CatStudio.swift Shelf/Views/MatteCat.swift Shelf/Views/Wool*.swift Shelf/Views/Crayon*.swift -o build/make-icon
build/make-icon
