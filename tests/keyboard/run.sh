#!/bin/sh
# Presses real keys in a copy of the product with its own bundle ID, and looks where they arrive.
# Only "run" takes the pointer, the keyboard and the clipboard. It does not build, so that nobody is surprised by its start.
set -eu
cd "$(dirname "$0")/../.."

usage() {
    cat >&2 <<'USAGE'
usage: tests/keyboard/run.sh build | check | run
  build  ビルドだけを行う
  check  始められる状態かを調べる。ポインタ、キー入力、クリップボード、前面のアプリには触れない
  run    最長 5 分間、ポインタ、キー入力、クリップボードを占有して検証する
USAGE
    exit 2
}
[ "$#" = 1 ] || usage
mode=$1
case "$mode" in build | check | run) ;; *) usage ;; esac

here=tests/keyboard
build=$PWD/build/keyboard
id=dev.keimvm.OkinekoKeyboard
name=OkinekoKeyboard
product=$build/dd/Build/Products/Release/$name.app
field=$build/apps/Field.app

sources() {
    find Shelf Shelf.xcodeproj "$here" -type f ! -name .DS_Store ! -name README.md ! -path '*/xcuserdata/*' -print0 | sort -z | xargs -0 shasum | shasum
}
# Building registers the product and the updater inside it, opening registers the other one.
unregister() {
    for app in "$product" "$product/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" "$field"; do
        # Fails for an app that is not registered.
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
            -u "$app" >/dev/null 2>&1 || true
    done
}

if [ "$mode" = build ]; then
    rm -rf "$build/source" "$build/apps" "$build/built"
    mkdir -p "$build/source" "$field/Contents/MacOS"
    before=$(sources)
    cp -R Shelf Shelf.xcodeproj "$build/source/"
    cp "$here/Report.swift" "$build/source/Shelf/App/"
    /usr/bin/python3 - "$build/source/Shelf" <<'PY'
import sys
from pathlib import Path

def add(path, *lines):
    """Adds each second line after the first one, which must be there once."""
    path = Path(sys.argv[1], path)
    text = path.read_text()
    for anchor, line in lines:
        if text.count(anchor) != 1:
            sys.exit(f"{path.name} に記録を入れる箇所がありません: {anchor}")
        text = text.replace(anchor, anchor + line)
    path.write_text(text)

controller = Path(sys.argv[1], "Shelf/ShelfViewController.swift")
text = controller.read_text()
if text.count("private var selection: ") != 1:
    sys.exit("選択の状態を読み取れません。")
controller.write_text(text.replace("private var selection: ", "var selection: "))
add("App/AppDelegate.swift",
    ("        self.statusItemController = statusItemController\n", "        Report.start(shelf, [shelfHotKey, keyboardHotKey])\n"),
    ("    func applicationWillTerminate(_ notification: Notification) {\n        shelf?.finishWorkspaces()\n        storage?.removeAll()\n    }\n",
     "\n    func application(_ application: NSApplication, open urls: [URL]) { Report.open(urls) }\n"))
add("Shelf/OverlayPanel.swift",
    ("        canTakeKeyboard = false\n", "        if Report.keepsKeyboard { return }\n"))
add("Shelf/ShelfKeyboard.swift",
    ("    override func showContextMenuForSelection(_ sender: Any?) {\n",
     '        Report.line("menuKey", ["route": "showContextMenuForSelection"])\n'),
    ("        case .menu:\n", '            Report.line("menuKey", ["route": "keyDown"])\n'))
PY
    xcodebuild -project "$build/source/Shelf.xcodeproj" -scheme Shelf -configuration Release \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build/dd" -clonedSourcePackagesDirPath "$build/packages" \
        -quiet build ONLY_ACTIVE_ARCH=YES PRODUCT_BUNDLE_IDENTIFIER="$id" PRODUCT_NAME="$name"
    test "$(plutil -extract CFBundleIdentifier raw "$product/Contents/Info.plist")" = "$id"

    target=$(uname -m)-apple-macos14.0
    xcrun swiftc -swift-version 6 -parse-as-library -target "$target" "$here/Field.swift" -o "$field/Contents/MacOS/Field"
    plutil -create xml1 "$field/Contents/Info.plist"
    for pair in CFBundleExecutable:Field CFBundleIdentifier:$id.Field CFBundleName:Field CFBundlePackageType:APPL \
        CFBundleVersion:1 LSMinimumSystemVersion:14.0; do
        plutil -insert "${pair%%:*}" -string "${pair#*:}" "$field/Contents/Info.plist"
    done
    codesign --force --sign - "$field"
    xcrun swiftc -swift-version 6 -parse-as-library -target "$target" "$here/Driver.swift" "$here/Safety.swift" -o "$build/driver"
    unregister
    echo "$before" >"$build/built"
    exit 0
fi

if [ ! -f "$build/built" ] || [ "$(cat "$build/built")" != "$(sources)" ]; then
    echo "今のソースのビルドがありません。先に $here/run.sh build を実行してください。" >&2
    exit 2
fi

driver_pid=
record=
clean_up() {
    trap - EXIT
    # The driver puts back the clipboard and the input source by itself.
    if [ -n "$driver_pid" ] && kill -TERM "$driver_pid" 2>/dev/null; then wait "$driver_pid" || true; fi
    if [ -n "$record" ] && [ -f "$record/held" ]; then "$build/driver" release "$record" || true; fi
    for app in "$product" "$field"; do
        pkill -f "^$app/Contents/MacOS/" || true
    done
    unregister
}
trap clean_up EXIT
trap 'exit 130' INT TERM HUP

mkdir -p "$build/results"
record=$(mktemp -d "$build/results/$(date +%Y%m%d-%H%M%S).XXXXXXXX")
echo "記録  $record"
"$build/driver" "$mode" "$record" "$product" "$field" &
driver_pid=$!
status=0
wait "$driver_pid" || status=$?
driver_pid=
exit "$status"
