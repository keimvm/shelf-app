#!/bin/sh
set -eu
# Compile a probe in a scratch directory and reuse the binary while its inputs match.
# --typecheck uses the same source groups without building or running a program.
if [ "$1" = --typecheck ]; then
    shift
    mode=check
else
    mode=build
    output=$1
    caller=$2
    name=${output##*/}
    shift 2
fi

# All probe-specific files and options already follow the group and the source root.
case "$1" in
    --items|--drag|--cats|--shelf|--comparison)
        group=$1
        src=$2
        shift 2
        case "$group" in
            --items) set -- "$@" "$src"/Items/*.swift ;;
            --drag) set -- "$@" "$src/Items/DiagnosticLog.swift" "$src"/Drag/*.swift ;;
            --cats) set -- "$@" "$src"/Items/*.swift "$src"/Cats/*.swift ;;
            --shelf|--comparison)
                # Comparisons build both today's product and an earlier checkout.
                for file in "$src"/*/*.swift; do
                    case "${file%/*}" in "$src/App"|"$src/Drag") continue ;; esac
                    set -- "$@" "$file"
                done
                if [ "$group" = --comparison ] && [ -d "$src/Cats" ]; then
                    set -- "$@" "$(dirname "$0")/../tests/Comparison.swift"
                fi
                ;;
        esac
        ;;
esac
if [ "$1" = --main ]; then shift; else set -- -parse-as-library "$@"; fi
set -- -swift-version 6 -whole-module-optimization "$@"
if [ "$mode" = check ]; then exec xcrun swiftc -typecheck "$@"; fi
set -- -o "$name" "$@"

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
cached="../$name-${key%% *}"
if [ ! -x "$cached" ]; then
    xcrun swiftc "$@"
    inputs "$@" > compiled
    cmp inputs compiled
    mv "$name" "$cached"
fi
cp "$cached" "$output"
