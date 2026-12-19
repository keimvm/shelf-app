#!/bin/sh
set -eu
cd "$(dirname "$0")/../../../.."

work=$(mktemp -d "${TMPDIR:-/tmp}/shelf-promises.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
    Shelf/Items/*.swift Shelf/Shelf/*.swift \
    .agents/skills/promise-lifetime/scripts/PromiseLifetime.swift -o "$work/check"
"$work/check" "$work"
