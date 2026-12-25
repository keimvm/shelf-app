#!/bin/sh
# Publishes Okineko.dmg and its signed Sparkle feed, notarized by default.
# --dry-run builds an ad hoc copy locally. --publish-ad-hoc publishes an ad hoc build.
# Publishing requires a successful CI run on HEAD.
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
    repo=keimvm/shelf-app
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
    # Newest run first. Until a run completes, it has no conclusion.
    ci=$(gh run list --repo "$repo" --workflow ci.yml --event workflow_dispatch --commit "$commit" --limit 1 \
        --json status,conclusion,url \
        --jq '.[] | (if .status == "completed" then .conclusion else "running" end) + " " + .url')
    case "$ci" in
        "success "*) reason= ;;
        "") reason="実行されていません。gh workflow run ci.yml --ref <ブランチ> で実行し、" ;;
        "running "*) reason="まだ終わっていません。" ;;
        "cancelled "*) reason="取り消されました。もう一度実行し、" ;;
        *) reason="成功していません（${ci%% *}）。原因を確かめ、" ;;
    esac
    if [ -n "$reason" ]; then
        echo "HEAD（$(git rev-parse --short HEAD)）の CI が${reason}成功してから公開してください。" >&2
        if [ -n "$ci" ]; then echo "${ci#* }" >&2; fi
        exit 1
    fi
fi

app=$(scripts/build.sh)
info="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$info")
tag="v$version"
if [ "$mode" = ad-hoc ] && [ "${version%%.*}" != 0 ]; then
    echo "未公証で公開できるのは試用版（0.x）だけです。正式版には Developer ID 署名と公証が必要です。" >&2
    exit 1
fi
if [ "$mode" != local ]; then
    releases="https://github.com/$repo/releases"
    tools=build/DerivedData.noindex/SourcePackages/artifacts/sparkle/Sparkle/bin
    account=dev.keimvm.Shelf
    if [ "$(gh repo view --json nameWithOwner --jq .nameWithOwner)" != "$repo" ] ||
       [ "$(plutil -extract SUFeedURL raw "$info")" != "$releases/latest/download/appcast.xml" ] ||
       [ "$(plutil -extract CFBundleIdentifier raw "$info")" != "$account" ]; then
        echo "公開先、更新情報の URL、Bundle ID を確認してください。" >&2
        exit 1
    fi
    public_key=$("$tools/generate_keys" --account "$account" -p)
    if [ -z "$public_key" ] || [ "$public_key" != "$(plutil -extract SUPublicEDKey raw "$info")" ]; then
        echo "キーチェーンの更新用署名鍵とアプリの公開鍵が一致しません。" >&2
        exit 1
    fi
    if gh release view "$tag" >/dev/null 2>&1; then
        echo "$tag は公開済みです。MARKETING_VERSION を上げてから実行してください。" >&2
        exit 1
    fi
    label="DMG・公証済み"
    install=$(cat docs/install.md)
    if [ "$mode" = ad-hoc ]; then
        label="試用版 DMG・未公証"
        install="$install

$(cat docs/install-ad-hoc.md)"
    fi
    notes="**[Okineko をダウンロード（${label}）]($releases/download/$tag/Okineko.dmg)**

$install"
fi

work=$(mktemp -d "$PWD/build/release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
payload="$work/Okineko"
updates="$work/updates"
dmg="$updates/Okineko.dmg"
mkdir -p "$payload/.background" "$updates"
if [ "$mode" != local ]; then
    latest=$(gh release view --json tagName --jq .tagName)
    gh release download "$latest" --pattern appcast.xml --dir "$work"
    "$tools/sign_update" --account "$account" --verify "$work/appcast.xml"
    previous=$(xmllint --nonet --xpath 'string(/rss/channel/item[1]/*[local-name()="version"])' "$work/appcast.xml")
    build=$(plutil -extract CFBundleVersion raw "$info")
    if ! [ "$build" -gt "$previous" ]; then
        echo "CURRENT_PROJECT_VERSION を公開済みの $previous より大きい整数にしてください。" >&2
        exit 1
    fi
fi
ditto "$app" "$payload/Okineko.app"
ln -s /Applications "$payload/Applications"
cp scripts/dmg/FinderLayout "$payload/.DS_Store"
swift scripts/dmg/background.swift "$payload/.background/install.png"

if [ "$mode" = notarized ]; then
    # Sign inside out. Xcode's ordinary build does not re-sign Sparkle's nested helpers.
    framework="$payload/Okineko.app/Contents/Frameworks/Sparkle.framework"
    for helper in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do
        codesign --force --sign "$SHELF_SIGN_IDENTITY" --options runtime --timestamp \
            --preserve-metadata=entitlements "$framework/Versions/Current/$helper"
    done
    codesign --force --sign "$SHELF_SIGN_IDENTITY" --options runtime --timestamp "$framework"
    # Keep Xcode's expanded Mach service names. Developer ID allows full library validation.
    codesign -d --entitlements - --xml "$app" > "$work/app.plist"
    /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.cs.disable-library-validation' "$work/app.plist"
    codesign --force --sign "$SHELF_SIGN_IDENTITY" --options runtime --timestamp \
        --entitlements "$work/app.plist" "$payload/Okineko.app"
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

# Sign the final bytes (including any stapled ticket). Pin each enclosure to its tag.
feed="$updates/appcast.xml"
"$tools/generate_appcast" --account "$account" --download-url-prefix "$releases/download/$tag/" "$updates"
"$tools/sign_update" --account "$account" --verify "$feed"
signature=$(xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")
"$tools/sign_update" --account "$account" --verify "$dmg" "$signature"
gh release create "$tag" "$dmg" "$feed" --latest --target "$commit" --title "Okineko $version" \
    --notes "$notes" --generate-notes
