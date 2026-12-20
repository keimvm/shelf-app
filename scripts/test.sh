#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

usage() {
    echo "usage: $0 [promises | [--repeat N] SuiteName[/testName] ...]" >&2
    exit 2
}

promises=.agents/skills/promise-lifetime/scripts/check.sh
repeat=1
case "$#:${1-}" in
    1:promises) exec "$promises" ;;
    *:--repeat)
        [ "$#" -ge 3 ] || usage
        case "$2" in ''|0*|*[!0-9]*) usage ;; esac
        repeat=$2
        shift 2
        ;;
esac
for selector do
    case "$selector" in ''|-*|promises) usage ;; esac
done

run_tests() {
    for selector do
        shift
        set -- "$@" "-only-testing:ShelfTests/$selector"
    done
    if [ "$repeat" != 1 ]; then set -- "$@" -test-iterations "$repeat"; fi
    xcodebuild test -project Shelf.xcodeproj -scheme Shelf \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData.noindex \
        -resultBundlePath "$result" -quiet EXCLUDED_SOURCE_FILE_NAMES=OkinekoFinderService.app "$@"
}

mkdir -p build
work=$(mktemp -d build/tests.XXXXXXXX)
result="$work/Shelf.xcresult"
if [ "$#" -eq 0 ]; then
    "$promises" &
    promises_pid=$!
fi

# xcodebuild can succeed even when some -only-testing selectors matched nothing.
status=0
run_tests "$@" &&
    xcrun xcresulttool get test-results tests --path "$result" > "$work/tests.json" &&
    /usr/bin/python3 - "$work/tests.json" "$repeat" "$@" <<'PY' || status=$?
import json
import sys

def cases(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node
        else:
            yield from cases(node.get("children", []))

def children(node, kind):
    return [n for n in node.get("children", []) if n["nodeType"] == kind]

repeat = int(sys.argv[2])
expected = list(range(1, repeat + 1))
passed = set()
runs = 0
with open(sys.argv[1]) as file:
    tests = json.load(file)["testNodes"]
for test in cases(tests):
    name = test["nodeIdentifier"]
    if test["result"] != "Passed":
        sys.exit(f"{name} が成功しませんでした。")
    passed.add(name)
    for case in children(test, "Arguments") or [test]:
        repetitions = children(case, "Repetition")
        actual = sorted(int(r["nodeIdentifier"]) for r in repetitions) or [1]
        if actual != expected or any(n["result"] != "Passed" for n in [case, *repetitions]):
            label = name if case is test else f'{name} ({case["name"]})'
            sys.exit(f"{label} が指定どおり {repeat} 回成功したことを確認できませんでした。")
        runs += len(actual)

if not passed:
    sys.exit("成功したテストがありません。テスト名を確認してください。")
missing = set(sys.argv[3:]) - passed - {name.partition("/")[0] for name in passed}
if missing:
    sys.exit("実行されなかったテスト " + ", ".join(sorted(missing)))
print(f"ShelfTests {len(passed)} 件成功" + (f"（各 {repeat} 回、計 {runs} 回実行）" if repeat > 1 else ""))
PY

if [ "$status" -ne 0 ]; then
    echo "ShelfTests の検証に失敗しました（終了コード ${status}）。" >&2
fi
if [ "$#" -eq 0 ]; then
    wait "$promises_pid" || {
        promises_status=$?
        echo "File Promise の検証に失敗しました（終了コード ${promises_status}）。" >&2
        [ "$status" -ne 0 ] || status=$promises_status
    }
fi
if [ "$status" -ne 0 ]; then
    echo "テストの記録は $work にあります。" >&2
    exit "$status"
fi
rm -rf "$work"
