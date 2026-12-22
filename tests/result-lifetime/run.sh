#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
src=tests/result-lifetime

usage() {
    echo "usage: $0 build | finder [1|10] | product | product-delayed | accept-only | receive" >&2
    exit 2
}

case "${1-}" in
    finder)
        count=${2-1}
        [ "$#" -le 2 ] && { [ "$count" = 1 ] || [ "$count" = 10 ]; } || usage
        ;;
    build|product|product-delayed|accept-only|receive) [ "$#" -eq 1 ] || usage ;;
    *) usage ;;
esac

mkdir -p "$src/build"
out=$(mktemp -d "$src/build/run.XXXXXXXX")
if [ "$1" = build ]; then trap 'rm -rf "$out"' EXIT; fi
app="$out/ResultLifetime.app"
bin="$app/Contents/MacOS/ResultLifetime"
mkdir -p "$app/Contents/MacOS"
sed "s/__RUN__/$(uuidgen)/" "$src/Info.plist" > "$app/Contents/Info.plist"
(
    cd "$out"
    "$root/scripts/build-check.sh" "$root/$bin" "$root/$src/run.sh" \
        -O -target "$(uname -m)-apple-macos14.0" -- \
        "$root"/Shelf/Items/*.swift "$root"/Shelf/Shelf/*.swift \
        "$root/Shelf/App/ResultTermination.swift" "$root/$src"/*.swift
)
codesign --sign - --entitlements tests/Local.entitlements "$app"
codesign --verify --strict "$app"
if [ "$1" = build ]; then
    echo "HTML 転送の検証用アプリをビルドできました。"
    exit
fi
echo "$bin"
case "$1" in
    finder)
        targets="$out/Finder-${out##*.}"
        mkdir "$targets"
        set --
        for i in $(seq 1 "$count"); do
            mkdir "$targets/Drop-$i"
            set -- "$@" "$targets/Drop-$i"
        done
        echo "各 Drop フォルダに index.html を 1 回ずつドラッグし、パネルの「終了」を押してください。"
        echo "保存先: $targets"
        open "$targets"
        "$bin" product > "$out/sender.log"
        exec sh "$src/check-finder.sh" "$out/sender.log" "$@"
        ;;
    *) exec "$bin" "$1" ;;
esac
