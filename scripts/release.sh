#!/bin/sh
# Publishes the notarized Shelf.dmg as GitHub Release v<MARKETING_VERSION>.
# With --dry-run, build an ad hoc copy for local testing only.
set -eu
cd "$(dirname "$0")/.."

case "$#:${1-}" in
    0:) dry_run=false ;;
    1:--dry-run) dry_run=true ;;
    *) echo "usage: $0 [--dry-run]" >&2; exit 2 ;;
esac

if ! $dry_run; then
    case "${SHELF_SIGN_IDENTITY:-}" in
        "Developer ID Application: "?*) ;;
        *) echo "SHELF_SIGN_IDENTITY に Developer ID Application 証明書の名前を設定してください。" >&2; exit 1 ;;
    esac
    if [ -z "${SHELF_NOTARY_PROFILE:-}" ]; then
        echo "SHELF_NOTARY_PROFILE に notarytool のキーチェーンプロファイル名を設定してください。" >&2
        exit 1
    fi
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
if ! $dry_run; then
    if gh release view "$tag" >/dev/null 2>&1; then
        echo "$tag は公開済みです。MARKETING_VERSION を上げてから実行してください。" >&2
        exit 1
    fi
    notes="**[Shelf をダウンロード（DMG）](https://github.com/keimvm/shelf-app/releases/download/$tag/Shelf.dmg)**

$(cat docs/install.md)"
fi

work=$(mktemp -d "$PWD/build/release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
payload="$work/Shelf"
dmg="$work/Shelf.dmg"
mkdir -p "$payload/.background"
ditto "$app" "$payload/Shelf.app"
ln -s /Applications "$payload/Applications"
cp scripts/dmg/FinderLayout "$payload/.DS_Store"
swift scripts/dmg/background.swift "$payload/.background/install.png"

if ! $dry_run; then
    codesign --force --sign "$SHELF_SIGN_IDENTITY" --options runtime --timestamp \
        --entitlements Shelf/Resources/Shelf.entitlements "$payload/Shelf.app"
fi
codesign --verify --deep --strict "$payload/Shelf.app"
hdiutil create -quiet -volname Shelf -fs HFS+ -srcfolder "$payload" -format UDZO "$dmg"
hdiutil verify -quiet "$dmg"

if $dry_run; then
    mv -f "$dmg" build/Shelf.dmg
    echo "build/Shelf.dmg を作りました（${tag}、ローカル確認専用、アドホック署名、未公証・未公開）。"
    exit 0
fi

codesign --sign "$SHELF_SIGN_IDENTITY" --timestamp --identifier dev.keimvm.Shelf.dmg "$dmg"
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
gh release create "$tag" "$dmg" --target "$commit" --title "Shelf $version" \
    --notes "$notes" --generate-notes
