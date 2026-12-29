#!/bin/sh
# Use the same developer directory for a build, its tests and inspection of the results.
set -eu
if [ "$#" -eq 0 ]; then
    echo "usage: $0 command [args...]" >&2
    exit 2
fi
if [ -z "${DEVELOPER_DIR:-}" ] && [ "$(xcode-select -p)" = /Library/Developer/CommandLineTools ] &&
    [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    # /usr/bin/python3 can pass on the default SDK from the previous toolchain.
    if [ "${SDKROOT:-}" = /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]; then
        unset SDKROOT
    fi
fi
exec "$@"
