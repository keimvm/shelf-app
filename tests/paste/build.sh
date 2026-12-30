#!/bin/sh
set -eu
cd "$(dirname "$0")"

here=$PWD
root=$(cd ../.. && pwd)
mkdir -p build
work=$(mktemp -d build/run.XXXXXXXX)
trap 'rm -rf "$work"' EXIT

build() {
    name="$1"
    shift
    app="build/$name.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    printf 'Shelf sample\n' > "$app/Contents/Resources/sample.txt"
    cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>dev.keimvm.ShelfPaste.$name</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
    (
        cd "$work"
        set -- "$@" --main -target "$(uname -m)-apple-macosx26.0" -O -- "$here/Samples.swift" "$here/$name/main.swift"
        if [ "$name" = Paste ]; then set -- "$@" "$here/Probe.swift" "$here/Tests.swift"; fi
        "$root/scripts/build-check.sh" "$here/$app/Contents/MacOS/$name" "$here/build.sh" "$@"
    )
    codesign --force --sign - --entitlements ../Local.entitlements "$app"
    codesign --verify --strict "$app"
}

build Source
[ "${1-}" != Source ] || exit 0
build Paste --shelf "$root/Shelf"
build/Paste.app/Contents/MacOS/Paste test
for sample in text web empty unsupported mixed promise missing sibling missingWeb separate image; do
    id=$(uuidgen)
    build/Source.app/Contents/MacOS/Source exchange "$sample" "$id"
    build/Paste.app/Contents/MacOS/Paste exchange "$sample" "$id"
done
