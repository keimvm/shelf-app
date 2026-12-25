#!/bin/sh
# Check that scripts/dmg/check.sh rejects broken copies of build/Okineko.dmg, each for its own reason.
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
release=build/DerivedData.noindex/Build/Products/Release/Okineko.app
sparkle=Okineko.app/Contents/Frameworks/Sparkle.framework
scripts/dmg/check.sh

work=$(mktemp -d "$root/build/dmg-trials.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/payload"
ditto "$release" "$work/payload/Okineko.app"
ln -s /Applications "$work/payload/Applications"
cp scripts/dmg/FinderLayout "$work/payload/.DS_Store"
mkdir "$work/payload/.background"
echo background > "$work/payload/.background/install.png"
codesign -d --entitlements - --xml "$release" > "$work/app.plist" 2>/dev/null

# Signs the outer code only, after a change inside the app.
sign() {
    codesign --force --sign - --options "${1-runtime}" --entitlements "$work/app.plist" Okineko.app
}

count=0
# trial MESSAGE COMMAND: runs COMMAND in a copy of the disk contents and expects MESSAGE from the check.
# An app changed by COMMAND also stands in for the build, so that the checks after the comparison run.
trial() {
    expected=$1
    count=$((count + 1))
    rm -rf "$work/disk" "$work/trial.dmg"
    ditto "$work/payload" "$work/disk"
    (cd "$work/disk" && eval "$2") 2> "$work/setup.log" || { cat "$work/setup.log" >&2; exit 1; }
    built="$work/disk/Okineko.app"
    if [ "${3-}" = differs ] || [ ! -d "$built" ]; then built=$release; fi
    hdiutil create -quiet -volname Okineko -fs HFS+ -srcfolder "$work/disk" -format UDRO "$work/trial.dmg"
    code=0
    scripts/dmg/check.sh "$work/trial.dmg" "$built" > "$work/check.log" 2>&1 || code=$?
    if [ -n "$expected" ] && [ "$code" -eq 1 ] && [ "$(tail -1 "$work/check.log")" = "$expected" ]; then return; fi
    if [ -z "$expected" ] && [ "$code" -eq 0 ]; then return; fi
    echo "「$2」の結果が想定と異なります（終了コード ${code}、想定「${expected:-成功}」）。" >&2
    cat "$work/check.log" >&2
    exit 1
}

trial '' true
trial 'DMG の配置データが scripts/dmg/FinderLayout と異なります。' 'rm .DS_Store'
trial 'DMG の配置データが scripts/dmg/FinderLayout と異なります。' 'echo x >> .DS_Store'
trial 'DMG にインストール案内の背景がありません。' 'rm -r .background'
trial 'DMG の Applications が /Applications を指していません。' 'rm Applications'
trial 'DMG の Applications が /Applications を指していません。' 'ln -sfn /tmp Applications'
trial 'DMG に Okineko.app がありません。' 'rm -r Okineko.app'
trial 'DMG のアプリがビルド元と異なります。' 'echo x >> Okineko.app/Contents/Resources/Sparkle-LICENSE.txt' differs
trial 'アプリ名または旧版から引き継ぐ Bundle ID が異なります。' \
    'plutil -replace CFBundleIdentifier -string dev.keimvm.Other Okineko.app/Contents/Info.plist && sign'
trial 'アプリの署名が無効です。' 'echo x >> Okineko.app/Contents/Resources/Sparkle-LICENSE.txt'
trial 'アプリの権限が Shelf/Resources/Shelf.entitlements と異なります。' \
    'cp ../app.plist ../saved.plist && plutil -insert "com\.apple\.security\.device\.camera" -bool YES ../app.plist &&
     sign && mv ../saved.plist ../app.plist'
trial 'アプリの権限が Shelf/Resources/Shelf.entitlements と異なります。' \
    'cp ../app.plist ../saved.plist && plutil -remove "com\.apple\.security\.app-sandbox" ../app.plist &&
     sign && mv ../saved.plist ../app.plist'
trial 'アプリに権限が設定されていません。' 'codesign --force --sign - --options runtime Okineko.app'
trial 'Sparkle のライセンスがありません。' 'rm Okineko.app/Contents/Resources/Sparkle-LICENSE.txt && sign'
trial 'Okineko のライセンスが LICENSE と異なります。' 'echo x >> Okineko.app/Contents/Resources/Okineko-LICENSE.txt && sign'
trial 'Sparkle の版が Package.resolved と異なります。' \
    "plutil -replace CFBundleShortVersionString -string 1.0 $sparkle/Versions/B/Resources/Info.plist &&
     codesign --force --sign - --options runtime $sparkle && sign"
trial 'Contents/Frameworks/Sparkle.framework/XPCServices/Installer.xpc/Contents/MacOS/Installer がありません。' \
    "rm -r $sparkle/Versions/B/XPCServices/Installer.xpc &&
     codesign --force --sign - --options runtime $sparkle && sign"
trial 'Contents/MacOS/Okineko に arm64 以外が入っています。' \
    "lipo $sparkle/Versions/B/Autoupdate -thin x86_64 -output ../thin &&
     lipo -create Okineko.app/Contents/MacOS/Okineko ../thin -output ../both && mv ../both Okineko.app/Contents/MacOS/Okineko && sign"
trial 'Contents/Frameworks/Sparkle.framework/Autoupdate に arm64 が入っていません。' \
    "lipo $sparkle/Versions/B/Autoupdate -thin x86_64 -output ../thin && mv ../thin $sparkle/Versions/B/Autoupdate &&
     codesign --force --sign - --options runtime $sparkle && sign"
trial 'Contents/MacOS/Okineko の Hardened Runtime が無効です。' 'sign 0'
echo "scripts/dmg/check.sh が正常な DMG を通し、壊した $((count - 1)) 通りをそれぞれの理由で拒否しました。"
