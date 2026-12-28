# Shared by the keyboard and shelf-window drivers. Source this after checking the command line.
# Each driver keeps its own bundle IDs, apps, result directories and input safety checks.
input_fixture() {
    here=tests/$1
    build=$PWD/build/$1
    name=$2
    id=dev.keimvm.$name
    product=$build/dd/Build/Products/Release/$name.app
    shift 2
    peers="$*"
}

compile_input_tool() {
    xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos26.0" "$@"
}

build_input_product() {
    rm -rf "$build/source" "$build/apps"
    mkdir -p "$build/source" "$build/apps"
    cp -R Shelf Shelf.xcodeproj "$build/source/"
    /usr/bin/python3 tests/prepare.py "${here#tests/}" "$build/source/Shelf"
    xcodebuild -project "$build/source/Shelf.xcodeproj" -scheme Shelf -configuration Release \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build/dd" -clonedSourcePackagesDirPath "$build/packages" \
        -quiet build ONLY_ACTIVE_ARCH=YES PRODUCT_BUNDLE_IDENTIFIER="$id" PRODUCT_NAME="$name"
    codesign --verify --strict "$product"
    test "$(plutil -extract CFBundleIdentifier raw "$product/Contents/Info.plist")" = "$id"
}

install_input_peer() (
    role=$1
    app=$build/apps/$role.app
    mkdir -p "$app/Contents/MacOS"
    cp "$build/peer" "$app/Contents/MacOS/$role"
    plutil -create xml1 "$app/Contents/Info.plist"
    for pair in CFBundleExecutable:$role CFBundleIdentifier:$id.$role CFBundleName:$role CFBundlePackageType:APPL \
        CFBundleVersion:1 LSMinimumSystemVersion:26.0; do
        plutil -insert "${pair%%:*}" -string "${pair#*:}" "$app/Contents/Info.plist"
    done
    if [ "$2" = agent ]; then plutil -insert LSUIElement -bool true "$app/Contents/Info.plist"; fi
    codesign --force --sign - "$app"
)

# Building registers the product and the updater inside it, opening registers the peers.
unregister_input_apps() {
    stop=${1-}
    set -- "$product"
    for role in $peers; do set -- "$@" "$build/apps/$role.app"; done
    if [ "$stop" = stop ]; then
        for app do pkill -f "^$app/Contents/MacOS/" || true; done
    fi
    for app in "$@" "$product/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"; do
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
            -u "$app" >/dev/null 2>&1 || true
    done
}

finish_input_run() {
    trap - EXIT
    # Let the driver restore input first. Release any held keys or mouse button if it could not finish.
    if [ -n "$driver_pid" ] && kill -TERM "$driver_pid" 2>/dev/null; then wait "$driver_pid" || true; fi
    if [ "$mode" = run ] && { [ -f "$record/held" ] || [ -f "$record/left-button-down" ]; }; then
        "$build/driver" release "$record" || echo "入力の解放を確認できませんでした。" >&2
    fi
    unregister_input_apps stop
}

start_input_run() {
    mkdir -p "$build/results"
    record=$(mktemp -d "$build/results/$(date +%Y%m%d-%H%M%S).XXXXXXXX")
    echo "記録  $record"
    driver_pid=
    trap finish_input_run EXIT
    trap 'exit 130' INT TERM HUP
}

run_input_driver() {
    "$build/driver" "$@" &
    driver_pid=$!
    status=0
    wait "$driver_pid" || status=$?
    driver_pid=
    exit "$status"
}
