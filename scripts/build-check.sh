#!/bin/sh
set -eu
cache_dir=..
output=$1
caller=$2
name=${output##*/}
shift 2
set -- -swift-version 6 -parse-as-library -whole-module-optimization -o "$name" "$@"

inputs() {
    uname -m
    compiler=$(xcrun -f swiftc)
    stat -Lf '%N %i %m %z' "$compiler"
    xcrun --show-sdk-build-version
    printf '%s\0' "${MACOSX_DEPLOYMENT_TARGET-}" "$@"
    while [ "$1" != -- ]; do shift; done
    shift
    shasum -a 256 "$0" "$caller" "$@"
}

inputs "$@" > inputs
key=$(shasum -a 256 inputs)
cached="$cache_dir/$name-${key%% *}"
if [ ! -x "$cached" ]; then
    xcrun swiftc "$@"
    inputs "$@" > compiled
    cmp inputs compiled
    mv "$name" "$cached"
fi
cp "$cached" "$output"
