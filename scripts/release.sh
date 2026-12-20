#!/bin/sh
# Publishes Okineko.dmg as GitHub Release v<MARKETING_VERSION>, notarized by default.
# --dry-run builds an ad hoc copy locally. --publish-ad-hoc publishes an ad hoc build.
set -eu
cd "$(dirname "$0")/.."

case "$#:${1-}" in
    0:) mode=notarized ;;
    1:--dry-run) mode=local ;;
    1:--publish-ad-hoc) mode=ad-hoc ;;
    *) echo "usage: $0 [--dry-run | --publish-ad-hoc]" >&2; exit 2 ;;
esac

if [ "$mode" = notarized ]; then
    case "${SHELF_SIGN_IDENTITY:-}" in
        "Developer ID Application: "?*) ;;
        *) echo "SHELF_SIGN_IDENTITY に Developer ID Application 証明書の名前を設定してください。" >&2; exit 1 ;;
    esac
    if [ -z "${SHELF_NOTARY_PROFILE:-}" ]; then
        echo "SHELF_NOTARY_PROFILE に notarytool のキーチェーンプロファイル名を設定してください。" >&2
        exit 1
    fi
fi

if [ "$mode" != local ]; then
    commit=$(git rev-parse HEAD)
    if [ -n "$(git status --porcelain)" ]; then
        echo "未コミットの変更があります。コミットしてから実行してください。" >&2
        exit 1
    fi
    git fetch --quiet origin
    if [ -z "$(git branch -r --contains "$commit")" ]; then
        echo "HEAD が GitHub に push されていません。git push してから実行してください。" >&2
        exit 1
    fi
fi

app=$(scripts/build.sh)
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
tag="v$version"
if [ "$mode" != local ]; then
    if gh release view "$tag" >/dev/null 2>&1; then
        echo "$tag は公開済みです。MARKETING_VERSION を上げてから実行してください。" >&2
        exit 1
    fi
    label=DMG
    install=$(cat docs/install.md)
    if [ "$mode" = ad-hoc ]; then
        label="DMG・未公証"
        install="$install

$(cat docs/install-ad-hoc.md)"
    fi
    notes="**[Okineko をダウンロード（${label}）](https://github.com/keimvm/shelf-app/releases/download/$tag/Okineko.dmg)**

$install"
fi

work=$(mktemp -d "$PWD/build/release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
payload="$work/Okineko"
dmg="$work/Okineko.dmg"
mkdir -p "$payload/.background"
ditto "$app" "$payload/Okineko.app"
ln -s /Applications "$payload/Applications"
cp scripts/dmg/FinderLayout "$payload/.DS_Store"
swift scripts/dmg/background.swift "$payload/.background/install.png"

if [ "$mode" = notarized ]; then
    codesign --force --sign "$SHELF_SIGN_IDENTITY" --options runtime --timestamp \
        --entitlements OkinekoFinderService/Service.entitlements "$payload/Okineko.app/Contents/Helpers/OkinekoFinderService.app"
    codesign --force --sign "$SHELF_SIGN_IDENTITY" --options runtime --timestamp \
        --entitlements Shelf/Resources/Shelf.entitlements "$payload/Okineko.app"
fi
codesign --verify --deep --strict "$payload/Okineko.app"
hdiutil create -quiet -volname Okineko -fs HFS+ -srcfolder "$payload" -format UDZO "$dmg"
hdiutil verify -quiet "$dmg"

if [ "$mode" = local ]; then
    mv -f "$dmg" build/Okineko.dmg
    echo "build/Okineko.dmg を作りました（${tag}、アドホック署名、未公証・未公開）。"
    exit 0
fi

if [ "$mode" = notarized ]; then
    codesign --sign "$SHELF_SIGN_IDENTITY" --timestamp --identifier dev.keimvm.Okineko.dmg "$dmg"
    codesign --verify --strict "$dmg"
    if ! xcrun notarytool submit "$dmg" --keychain-profile "$SHELF_NOTARY_PROFILE" \
        --wait --output-format json > "$work/notary.json" ||
        [ "$(plutil -extract status raw -o - "$work/notary.json")" != Accepted ]; then
        cat "$work/notary.json" >&2
        echo "Apple の公証に失敗しました。公開を中止します。" >&2
        exit 1
    fi
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
fi

gh release create "$tag" "$dmg" --target "$commit" --title "Okineko $version" \
    --notes "$notes" --generate-notes
