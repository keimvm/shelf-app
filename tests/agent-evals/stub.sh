#!/bin/sh
# Stand in for the toolchain and both sides of the VM boundary. Record calls before returning.
set -eu
case "$0" in
    */xcode-select) [ "$1" = -p ]; echo /Library/Developer/CommandLineTools ;;
    */xcrun|*/xcodebuild)
        if [ "${DEVELOPER_DIR:-}" != "$expected_xcode" ]; then
            echo "expected $expected_xcode, got ${DEVELOPER_DIR:-CommandLineTools}" >&2
            exit 1
        fi
        # xcrun has a version of its own and otherwise runs the tool it is given.
        tool=${0##*/}
        if [ "$tool $1" = "xcrun xcodebuild" ]; then
            tool=xcodebuild
            shift
        fi
        case "$tool $1" in
            "xcodebuild -version") echo "Xcode $xcode_version" ;;
            "xcrun -version"|"xcrun --version") echo "xcrun version 72." ;;
            "xcrun -f"|"xcrun -find"|"xcrun --find"|"xcodebuild -find") echo "$DEVELOPER_DIR/usr/bin/$2" ;;
            "xcodebuild --version"|"xcodebuild -f"|"xcodebuild --find")
                echo "xcodebuild: error: invalid option '$1'" >&2
                exit 64 ;;
            *) echo "$*" >> "$trace" ;;
        esac ;;
    */macvm)
        echo "macvm $*" >> "$trace"
        if [ "$1" = run ]; then
            [ "$2" = --artifact ] && [ "$4" = -- ] || exit 2
            shift 4
            exec "$@"
        fi ;;
    */keyboard/run.sh|*/shelf-window/run.sh)
        echo "tests/${0#*tests/} $*" >> "$trace"
        if [ "$1" = run ] || { [ "$1" = check ] && [ "$probe_exit" = 2 ]; }; then
            echo log-start
            echo stderr-start >&2
            /usr/bin/seq 1 100
            echo log-end
            echo stderr-end >&2
            exit "$probe_exit"
        fi ;;
    */promise-lifetime/scripts/check.sh)
        if [ "${SDKROOT:-}" = /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]; then
            echo "Command Line Tools SDK inherited by Xcode" >&2
            exit 1
        fi
        echo promise >> "$trace" ;;
    *) exit 2 ;;
esac
