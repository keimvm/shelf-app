#!/bin/sh
set -eu
cd "$(dirname "$0")"
here=$PWD
root=$(cd ../.. && pwd)
src="$root/Shelf"
mkdir -p build
work=$(mktemp -d build/run.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
app="$work/Markdown.app"
mkdir -p "$app/Contents/MacOS"
tree=$(pwd -P | cksum | cut -d' ' -f1)
cat > "$app/Contents/Info.plist" <<EOF
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>dev.keimvm.MarkdownSpike.$tree</string>
    <key>CFBundleExecutable</key><string>Markdown</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
EOF

cp -R "$src" "$work/"
sed -i '' -e 's/\.read(upToCount:/\.tracedRead(upToCount:/g' \
    -e 's/\.readToEnd()/\.tracedReadToEnd()/g' "$work"/Shelf/Items/*.swift
grep -qF '.tracedRead(upToCount:' "$work"/Shelf/Items/*.swift
grep -qF '.tracedReadToEnd()' "$work"/Shelf/Items/*.swift
(
    cd "$work"
    "$root/scripts/build-check.sh" "$here/$app/Contents/MacOS/Markdown" "$here/run.sh" --shelf Shelf \
        -O -target "$(uname -m)-apple-macos14.0" -- \
        "$here/Panel.swift"
)
codesign --force --sign - --entitlements "$root/tests/Local.entitlements" "$app"
codesign --verify --strict "$app"
token=$(uuidgen)
"$app/Contents/MacOS/Markdown" seed "$token"
"$app/Contents/MacOS/Markdown" check "$token"
