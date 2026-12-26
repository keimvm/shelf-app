#!/bin/sh
# Check that scripts/dmg/check.sh rejects broken copies of build/Okineko.dmg, each for its own reason.
set -eu
cd "$(dirname "$0")/../.."
release=build/DerivedData.noindex/Build/Products/Release/Okineko.app
sparkle=Okineko.app/Contents/Frameworks/Sparkle.framework
scripts/dmg/check.sh

trials=$(mktemp -d "$PWD/build/dmg-trials.XXXXXXXX")
# A second interrupt must not abort cleanup while the running trials finish.
trap 'trap "" HUP INT TERM; wait; rm -rf "$trials"' EXIT
trap 'exit 1' HUP INT TERM
codesign -d --entitlements - --xml "$release" > "$trials/app.plist" 2>/dev/null

# Signs the outer code only, after a change inside the app.
sign() {
    codesign --force --sign - --options "${1-runtime}" --entitlements "$work/app.plist" Okineko.app
}

# An app changed by COMMAND also stands in for the build, so that the checks after the comparison run.
check_trial() {
    expected=$1
    work="$trials/$count"
    mkdir -p "$work/disk/.background"
    ditto "$release" "$work/disk/Okineko.app"
    ln -s /Applications "$work/disk/Applications"
    cp scripts/dmg/FinderLayout "$work/disk/.DS_Store"
    echo background > "$work/disk/.background/install.png"
    cp "$trials/app.plist" "$work/app.plist"
    (cd "$work/disk" && eval "$2") 2> "$work/setup.log" || { cat "$work/setup.log" >&2; exit 1; }
    built="$work/disk/Okineko.app"
    if [ "${3-}" = differs ] || [ ! -d "$built" ]; then built=$release; fi
    # Only the test images omit the partition map. The release image was checked above.
    hdiutil create -quiet -volname Okineko -fs HFS+ -layout NONE -srcfolder "$work/disk" -format UDRO "$work/trial.dmg" || {
        code=$?
        echo "「$2」の試験用 DMG を作成できません（終了コード ${code}）。" >&2
        exit "$code"
    }
    code=0
    scripts/dmg/check.sh "$work/trial.dmg" "$built" > "$work/check.log" 2>&1 || code=$?
    rm -rf "$work/disk" "$work/trial.dmg"
    if [ -n "$expected" ] && [ "$code" -eq 1 ] && [ "$(tail -1 "$work/check.log")" = "$expected" ]; then return; fi
    if [ -z "$expected" ] && [ "$code" -eq 0 ]; then return; fi
    echo "「$2」の結果が想定と異なります（終了コード ${code}、想定「${expected:-成功}」）。" >&2
    cat "$work/check.log" >&2
    exit 1
}

count=0
pids=
wait_for_trials() {
    status=0
    for pid in $pids; do
        wait "$pid" || status=$?
    done
    pids=
    return "$status"
}

# trial MESSAGE COMMAND: runs COMMAND in its own copy and expects MESSAGE from the check.
trial() {
    count=$((count + 1))
    check_trial "$@" &
    pids="$pids $!"
    if [ "$((count % 4))" -eq 0 ]; then wait_for_trials; fi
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
    'plutil -insert "com\.apple\.security\.device\.camera" -bool YES ../app.plist && sign'
trial 'アプリの権限が Shelf/Resources/Shelf.entitlements と異なります。' \
    'plutil -remove "com\.apple\.security\.app-sandbox" ../app.plist && sign'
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
wait_for_trials
echo "scripts/dmg/check.sh が正常な DMG を通し、壊した $((count - 1)) 通りをそれぞれの理由で拒否しました。"
