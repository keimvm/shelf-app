#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
work=$(mktemp -d "$PWD/build/run.XXXXXXXX")
id=dev.keimvm.ShelfIntegration.${work##*.}
cp -R ../../Shelf ../../Shelf.xcodeproj "$work/"
cd "$work"

view=Shelf/Shelf/ShelfViewController.swift
grep -qF 'suppliedClipboard ?? NSPasteboard.general' "$view"
sed -i '' 's/NSPasteboard\.general/NSPasteboard(name: .init(Bundle.main.bundleIdentifier!))/' "$view"
grep -qF 'NSPasteboard(name: .init(Bundle.main.bundleIdentifier!))' "$view"
if grep -rF 'NSPasteboard.general' Shelf; then exit 1; fi
sed -i '' 's/statusItem.button?.title = .*/statusItem.button?.title = "検証"/' Shelf/App/StatusItemController.swift
grep -qF 'title = "検証"' Shelf/App/StatusItemController.swift
sed -i '' '/let shelf = ShelfController(/a\
        shelf.show(near: NSEvent.mouseLocation)\
        shelf.open()
' Shelf/App/AppDelegate.swift
grep -qF 'shelf.show(near: NSEvent.mouseLocation)' Shelf/App/AppDelegate.swift
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/dd" \
    -quiet build PRODUCT_BUNDLE_IDENTIFIER="$id"
app="$work/dd/Build/Products/Release/Okineko.app"
codesign --verify --strict "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$id"

mkdir A B
printf '資料の引用\n二行目\n' > Quote.txt
printf '<p>原本</p>\n' > Page.html
for key in A B; do
    printf '<!doctype html>\r\n<meta charset="utf-8"><title>Shelf17 %s</title><h1>回答 %s ☕️</h1>\r\n<p id="t"></p><script>document.getElementById("t").textContent="Loaded "+Date.now()</script>\r\n' "$key" "$key" > "$key.txt"
done
shasum -a 256 Quote.txt Page.html A.txt B.txt > originals.sha
xcrun swiftc ../../Board.swift -o board
./board A
echo "検証用フォルダ  $work"
echo "検証用 Bundle ID  $id"
open "$work"
exec "$app/Contents/MacOS/Okineko" -shakeEnabled NO -newShelfHotKey '{}'
