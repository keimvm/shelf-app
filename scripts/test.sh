#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

promises=.agents/skills/promise-lifetime/scripts/check.sh
case "$#:${1-}" in
    0:) ;;
    1:promises) exec "$promises" ;;
    1:?*) set -- "-only-testing:ShelfTests/$1" ;;
    *) echo "usage: $0 [SuiteName[/testName] | promises]" >&2; exit 2 ;;
esac

mkdir -p build
work=$(mktemp -d build/tests.XXXXXXXX)
result="$work/Shelf.xcresult"
xcodebuild test -project Shelf.xcodeproj -scheme Shelf \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData.noindex \
    -resultBundlePath "$result" -quiet "$@" || {
    status=$?
    echo "テストの記録は $work にあります。" >&2
    exit "$status"
}

# xcodebuild succeeds even when -only-testing matches nothing.
xcrun xcresulttool get test-results summary --path "$result" > "$work/summary.json"
passed=$(plutil -extract passedTests raw "$work/summary.json")
if [ "$passed" -eq 0 ]; then
    echo "成功したテストがありません。テスト名と $result を確認してください。" >&2
    exit 1
fi
echo "ShelfTests $passed 件成功"
rm -rf "$work"
if [ "$#" -eq 0 ]; then "$promises"; fi
