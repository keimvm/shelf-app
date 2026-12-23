#!/bin/sh
# Calls the shelf during real drags and in quick succession, in a copy of the product with its own bundle ID.
# "check" calls it without touching the pointer or the keyboard. "build" only builds.
set -eu
cd "$(dirname "$0")/../.."

usage() {
    echo "usage: $0 build | check | run [--real-shake]" >&2
    exit 2
}
case "$#:${1-}" in
    1:build | 1:check | 1:run) ;;
    2:run) [ "$2" = --real-shake ] || usage ;;
    *) usage ;;
esac
if [ "${2-}" = --real-shake ]; then
    # An installed copy would answer the shake as well.
    for name in Okineko Shelf; do
        if pgrep -xq "$name"; then
            echo "$name が起動しています。本当に振る検証は、Okineko が起動していない Mac で実行してください。" >&2
            exit 2
        fi
    done
fi

here=tests/shelf-window
build=$PWD/build/shelf-window
id=dev.keimvm.OkinekoShelfWindow
name=OkinekoShelfWindow
rm -rf "$build/source" "$build/apps"
mkdir -p "$build/source" "$build/apps"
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

add("App/AppDelegate.swift",
    ("        if preferences.isShakeEnabled { dragMonitor.start() }\n", "        Report.start(shelf)\n"))
add("Drag/ShakeDetector.swift",
    ("        guard !hasFired else { return false }\n",
     "        if Report.takeShake() {\n            hasFired = true\n            return true\n        }\n"))
add("Drag/GlobalDragMonitor.swift",
    ("        case .down:\n            begin(inThisApp: inThisApp)\n", '            Report.pointer("press", point, time, inThisApp: inThisApp)\n'),
    ("        case .dragged:\n", '            Report.pointer("dragged", point, time, inThisApp: inThisApp)\n'),
    ("            press?.source = .external\n", '            Report.pointer("external", point, time)\n'),
    ("              let detector = press?.detector else { return }\n", '        Report.pointer("shake", point, time)\n'),
    ("        case .up:\n", '            Report.pointer("release", point, time, inThisApp: inThisApp)\n'))
add("Shelf/ShelfDropView.swift",
    ("    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {\n", '        Report.drag("entered", sender, self)\n'),
    ("    override func draggingExited(_ sender: NSDraggingInfo?) {\n", '        Report.drag("exited", sender, self)\n'),
    ("    override func draggingEnded(_ sender: NSDraggingInfo) {\n", '        Report.drag("ended", sender, self)\n'),
    ("    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {\n", '        Report.drag("perform", sender, self)\n'))
PY
xcodebuild -project "$build/source/Shelf.xcodeproj" -scheme Shelf -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build/dd" -clonedSourcePackagesDirPath "$build/packages" \
    -quiet build ONLY_ACTIVE_ARCH=YES PRODUCT_BUNDLE_IDENTIFIER="$id" PRODUCT_NAME="$name"
product=$build/dd/Build/Products/Release/$name.app
test "$(plutil -extract CFBundleIdentifier raw "$product/Contents/Info.plist")" = "$id"

target=$(uname -m)-apple-macos14.0
xcrun swiftc -swift-version 6 -parse-as-library -target "$target" "$here/Peer.swift" -o "$build/peer"
for role in Source Receiver; do
    app=$build/apps/$role.app
    mkdir -p "$app/Contents/MacOS"
    cp "$build/peer" "$app/Contents/MacOS/$role"
    plutil -create xml1 "$app/Contents/Info.plist"
    for pair in CFBundleExecutable:$role CFBundleIdentifier:$id.$role CFBundleName:$role CFBundlePackageType:APPL \
        CFBundleVersion:1 LSMinimumSystemVersion:14.0; do
        plutil -insert "${pair%%:*}" -string "${pair#*:}" "$app/Contents/Info.plist"
    done
    plutil -insert LSUIElement -bool true "$app/Contents/Info.plist"
    codesign --force --sign - "$app"
    actual=$("$app/Contents/MacOS/$role" --check-role)
    if [ "$actual" != "$role" ]; then
        echo "$role.app が $actual として起動します。" >&2
        exit 1
    fi
done
xcrun swiftc -swift-version 6 -parse-as-library -target "$target" "$here/Driver.swift" -o "$build/driver"

# Building registers the product and the updater inside it, opening registers the other two.
unregister() {
    for app in "$product" "$product/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app" \
        "$build/apps/Source.app" "$build/apps/Receiver.app"; do
        # Fails for an app that is not registered.
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
            -u "$app" >/dev/null 2>&1 || true
    done
}
if [ "$1" = build ]; then
    unregister
    exit 0
fi

driver_pid=
record=
clean_up() {
    trap - EXIT
    if [ -n "$driver_pid" ] && kill -TERM "$driver_pid" 2>/dev/null; then wait "$driver_pid" || true; fi
    if [ "$mode" = run ] && [ -n "$record" ] && [ -f "$record/left-button-down" ]; then
        "$build/driver" release "$record" || echo "左ボタンの解放を確認できませんでした。" >&2
    fi
    for app in "$product" "$build/apps/Source.app" "$build/apps/Receiver.app"; do
        pkill -f "^$app/Contents/MacOS/" || true
    done
    unregister
}
mode=$1
trap clean_up EXIT
trap 'exit 130' INT TERM HUP

mkdir -p "$build/results"
record=$(mktemp -d "$build/results/$(date +%Y%m%d-%H%M%S).XXXXXXXX")
echo "記録  $record"
set -- "$build/driver" "$product" "$build/apps/Source.app" "$build/apps/Receiver.app" "$record" "${2-}"
if [ "$mode" = check ]; then set -- "$@" --without-input; fi
"$@" &
driver_pid=$!
status=0
wait "$driver_pid" || status=$?
driver_pid=
exit "$status"
