#!/bin/sh
set -eu
cd "$(dirname "$0")"
src=../../../Shelf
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

cp -R "$src/Items" "$work/"
sed -i '' -e 's/\.read(upToCount:/\.tracedRead(upToCount:/g' \
    -e 's/\.readToEnd()/\.tracedReadToEnd()/g' "$work"/Items/*.swift
grep -qF '.tracedRead(upToCount:' "$work"/Items/*.swift
grep -qF '.tracedReadToEnd()' "$work"/Items/*.swift
xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
    -O -whole-module-optimization "$work"/Items/*.swift "$src"/Shelf/*.swift Panel.swift \
    -o "$app/Contents/MacOS/Markdown"
codesign --force --sign - --entitlements "$src/Resources/Shelf.entitlements" "$app"
codesign --verify --strict "$app"
token=$(uuidgen)
"$app/Contents/MacOS/Markdown" seed "$token"
"$app/Contents/MacOS/Markdown" check "$token"
