#!/bin/sh
# Check the local DMG without launching Shelf or writing to /Applications.
set -eu
cd "$(dirname "$0")/../.."

work=$(mktemp -d "$PWD/build/check-dmg.XXXXXXXX")
volume="$work/volume"
copy="$work/Shelf.app"
cleanup() {
    if [ -d "$volume" ]; then hdiutil detach -quiet "$volume"; fi
    rm -rf "$copy"
    rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$volume" build/Shelf.dmg
cmp scripts/dmg/FinderLayout "$volume/.DS_Store"
if [ ! -s "$volume/.background/install.png" ]; then
    echo "DMG にインストール案内の背景がありません。" >&2
    exit 1
fi
if [ "$(readlink "$volume/Applications")" != /Applications ]; then
    echo "DMG の Applications が /Applications を指していません。" >&2
    exit 1
fi
ditto "$volume/Shelf.app" "$copy"
diff -qr build/DerivedData.noindex/Build/Products/Release/Shelf.app "$copy"
codesign --verify --deep --strict "$copy"
archs=$(lipo -archs "$copy/Contents/MacOS/Shelf")
case "$archs" in
    "arm64 x86_64"|"x86_64 arm64") echo "Shelf.dmg の配置データ、コピー、署名を確認しました（${archs}）。" ;;
    *) echo "対応アーキテクチャが想定と異なります（${archs}）。" >&2; exit 1 ;;
esac
