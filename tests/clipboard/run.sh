#!/bin/sh
# Pastes from the general pasteboard into a copy of the product. Overwrites the clipboard and moves the pointer.
# With "build", only checks that the apps still build.
set -eu
cd "$(dirname "$0")"

case "$#:${1-}" in
    1:build) ;;
    1:--dedicated)
        for name in Okineko Shelf; do
            if pgrep -xq "$name"; then
                echo "$name が起動しています。利用中の Mac では実行できません。" >&2
                exit 2
            fi
        done
        ;;
    *)
        echo "一般クリップボードを上書きし、ポインタとキー入力を操作します。個人のデータがない専用の Mac だけで使ってください。" >&2
        echo "usage: run.sh build | --dedicated" >&2
        exit 2
        ;;
esac

mkdir -p build
work=$(mktemp -d "$PWD/build/run.XXXXXXXX")
if [ "$1" = build ]; then trap 'rm -rf "$work"' EXIT; fi
id=dev.keimvm.ShelfClipboard.${work##*.}
name=Okineko-${work##*.}
cp -R ../../Shelf ../../Shelf.xcodeproj "$work/"
/usr/bin/python3 ../prepare.py clipboard "$work/Shelf"

xcodebuild -project "$work/Shelf.xcodeproj" -scheme Shelf -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$work/dd" \
    -quiet build PRODUCT_BUNDLE_IDENTIFIER="$id" PRODUCT_NAME="$name"
app="$work/dd/Build/Products/Release/$name.app"
codesign --verify --strict "$app"
test "$(plutil -extract CFBundleName raw "$app/Contents/Info.plist")" = "$name"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$id"
../paste/build.sh Source
xcrun swiftc -swift-version 6 -parse-as-library Driver.swift -o "$work/driver"
[ "$1" = --dedicated ] || exit 0

echo "記録  $work/record"
status=0
"$work/driver" ../paste/build/Source.app "$app" "$work/record/default" || status=$?
# macOS up to 27.1 can be told to ask before a paste. Later versions ignore this.
defaults write -g EnablePasteboardPrivacyDeveloperPreview -bool yes
"$work/driver" ../paste/build/Source.app "$app" "$work/record/ask" --ask || status=$?
defaults delete -g EnablePasteboardPrivacyDeveloperPreview
exit "$status"
