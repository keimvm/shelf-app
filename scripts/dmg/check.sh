#!/bin/sh
# Check the local DMG without launching Okineko or writing to /Applications.
set -eu
cd "$(dirname "$0")/../.."

work=$(mktemp -d "$PWD/build/check-dmg.XXXXXXXX")
volume="$work/volume"
copy="$work/Okineko.app"
cleanup() {
    if [ -d "$volume" ]; then hdiutil detach -quiet "$volume"; fi
    rm -rf "$copy"
    rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$volume" build/Okineko.dmg
cmp scripts/dmg/FinderLayout "$volume/.DS_Store"
if [ ! -s "$volume/.background/install.png" ]; then
    echo "DMG にインストール案内の背景がありません。" >&2
    exit 1
fi
if [ "$(readlink "$volume/Applications")" != /Applications ]; then
    echo "DMG の Applications が /Applications を指していません。" >&2
    exit 1
fi
ditto "$volume/Okineko.app" "$copy"
diff -qr build/DerivedData.noindex/Build/Products/Release/Okineko.app "$copy"
info="$copy/Contents/Info.plist"
if [ "$(plutil -extract CFBundleName raw "$info")" != Okineko ] ||
   [ "$(plutil -extract CFBundleIdentifier raw "$info")" != dev.keimvm.Shelf ]; then
    echo "アプリ名または旧版から引き継ぐ Bundle ID が異なります。" >&2
    exit 1
fi
codesign --verify --deep --strict "$copy"
service="$copy/Contents/Helpers/OkinekoFinderService.app"
if [ "$(plutil -extract CFBundleIdentifier raw "$service/Contents/Info.plist")" != dev.keimvm.Shelf.FinderService ]; then
    echo "Finder サービスの Bundle ID が異なります。" >&2
    exit 1
fi
for executable in "$copy/Contents/MacOS/Okineko" "$service/Contents/MacOS/OkinekoFinderService"; do
    archs=$(lipo -archs "$executable")
    case "$archs" in
        "arm64 x86_64"|"x86_64 arm64") ;;
        *) echo "${executable##*/} の対応アーキテクチャが想定と異なります（${archs}）。" >&2; exit 1 ;;
    esac
done
echo "Okineko.dmg の配置データ、コピー、本体と Finder サービスの署名を確認しました（${archs}）。"
