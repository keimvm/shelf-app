#!/bin/sh
# Saves images of the shelf of the product over different backgrounds. "build" only checks that the app still builds.
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
src=tests/appearance

case "$#:${1-}" in
    1:build|1:draw|1:screen|1:actual) ;;
    *) echo "usage: $0 build | draw | screen | actual" >&2; exit 2 ;;
esac

mkdir -p "$src/build"
# The app is built apart from the images, which stay.
work=$(mktemp -d "$src/build/app.XXXXXXXX")
app="$root/$work/Appearance.app"
bin="$app/Contents/MacOS/Appearance"
finish() {
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" 2>/dev/null || :
    rm -rf "${root:?}/${work:?}"
}
trap finish EXIT
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>dev.keimvm.ShelfAppearance.${work##*.}</string>
    <key>CFBundleExecutable</key><string>Appearance</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
(
    cd "$work"
    # Capturing the windows of the own process without asking needs macOS 14.4.
    "$root/scripts/build-check.sh" "$bin" "$root/$src/run.sh" \
        -O -target "$(uname -m)-apple-macos14.4" -- \
        "$root"/Shelf/Items/*.swift "$root"/Shelf/Shelf/*.swift \
        "$root"/ShelfTests/ShelfStates.swift "$root"/ShelfTests/DeferredPromiseReceiver.swift "$root"/ShelfTests/Legibility.swift \
        "$root/$src/Gallery.swift"
)
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [ "$1" = build ]; then
    echo "表示の比較用アプリをビルドできました。"
    exit
fi
images=$(mktemp -d "$root/$src/build/$1.XXXXXXXX")
echo "画像  $images/index.html"
"$bin" "$1" "$images" -AppleShowScrollBars WhenScrolling
