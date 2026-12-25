#!/bin/sh
# Check a local DMG without launching Okineko or writing to /Applications.
set -eu
cd "$(dirname "$0")/../.."

case "$#" in
    0) dmg=build/Okineko.dmg; built=build/DerivedData.noindex/Build/Products/Release/Okineko.app ;;
    2) dmg=$1; built=$2 ;;
    *) echo "usage: $0 [DMG BUILT_APP]" >&2; exit 2 ;;
esac
id=dev.keimvm.Shelf

fail() {
    echo "$1" >&2
    exit 1
}

mkdir -p build
work=$(mktemp -d "$PWD/build/check-dmg.XXXXXXXX")
volume="$work/volume"
copy="$work/Okineko.app"
cleanup() {
    if [ -d "$volume" ]; then hdiutil detach -quiet "$volume"; fi
    rm -rf "$copy" "$work"/*.plist
    rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$volume" "$dmg" || fail "DMG を開けません。"
cmp -s scripts/dmg/FinderLayout "$volume/.DS_Store" || fail "DMG の配置データが scripts/dmg/FinderLayout と異なります。"
[ -s "$volume/.background/install.png" ] || fail "DMG にインストール案内の背景がありません。"
[ "$(readlink "$volume/Applications")" = /Applications ] || fail "DMG の Applications が /Applications を指していません。"
[ -d "$volume/Okineko.app" ] || fail "DMG に Okineko.app がありません。"

ditto "$volume/Okineko.app" "$copy"
# Compare the framework's symlinks themselves instead of traversing each version twice.
diff --no-dereference -qr "$built" "$copy" >&2 || fail "DMG のアプリがビルド元と異なります。"
info="$copy/Contents/Info.plist"
if [ "$(plutil -extract CFBundleName raw "$info")" != Okineko ] ||
   [ "$(plutil -extract CFBundleIdentifier raw "$info")" != "$id" ]; then
    fail "アプリ名または旧版から引き継ぐ Bundle ID が異なります。"
fi
codesign --verify --deep --strict "$copy" || fail "アプリの署名が無効です。"
sed "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$id/" Shelf/Resources/Shelf.entitlements |
    plutil -convert xml1 -o "$work/expected.plist" -
codesign -d --entitlements - --xml "$copy" 2>/dev/null | plutil -convert xml1 -o "$work/actual.plist" - ||
    fail "アプリに権限が設定されていません。"
diff "$work/expected.plist" "$work/actual.plist" >&2 ||
    fail "アプリの権限が Shelf/Resources/Shelf.entitlements と異なります。"

[ -s "$copy/Contents/Resources/Sparkle-LICENSE.txt" ] || fail "Sparkle のライセンスがありません。"
cmp -s LICENSE "$copy/Contents/Resources/Okineko-LICENSE.txt" || fail "Okineko のライセンスが LICENSE と異なります。"
sparkle=Contents/Frameworks/Sparkle.framework
resolved=Shelf.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
[ "$(plutil -extract CFBundleShortVersionString raw "$copy/$sparkle/Resources/Info.plist")" = \
    "$(plutil -extract pins.0.state.version raw "$resolved")" ] || fail "Sparkle の版が Package.resolved と異なります。"
for binary in Contents/MacOS/Okineko "$sparkle/Sparkle" "$sparkle/Autoupdate" \
    "$sparkle/Updater.app/Contents/MacOS/Updater" \
    "$sparkle/XPCServices/Installer.xpc/Contents/MacOS/Installer" \
    "$sparkle/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"; do
    [ -x "$copy/$binary" ] || fail "$binary がありません。"
    lipo "$copy/$binary" -verify_arch arm64 || fail "$binary に arm64 が入っていません。"
    case "$(codesign -dv "$copy/$binary" 2>&1)" in
        *"flags="*runtime*) ;;
        *) fail "$binary の Hardened Runtime が無効です。" ;;
    esac
done
# generate_appcast offers the update only to Apple silicon when the app has no other architecture.
[ "$(lipo -archs "$copy/Contents/MacOS/Okineko")" = arm64 ] || fail "Contents/MacOS/Okineko に arm64 以外が入っています。"
echo "$dmg の配置データ、ビルド元との一致、署名、権限、Sparkle、arm64 の収録を確認しました。"
