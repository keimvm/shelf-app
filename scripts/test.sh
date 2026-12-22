#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

usage() {
    echo "usage: $0 [promises | [--repeat N] SuiteName[/testName] ...]" >&2
    exit 2
}

promises=.agents/skills/promise-lifetime/scripts/check.sh
result_lifetime=tests/result-lifetime/run.sh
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
    group=$1
    filter=$2
    shift 2
    for selector do
        shift
        set -- "$@" "-$filter-testing:ShelfTests/$selector"
    done
    if [ "$group" = MainRunLoop ]; then set -- "$@" -parallel-testing-enabled NO; fi
    if [ "$repeat" != 1 ]; then set -- "$@" -test-iterations "$repeat"; fi
    result="$work/$group.xcresult"
    xcodebuild test -project Shelf.xcodeproj -scheme Shelf \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData.noindex \
        -resultBundlePath "$result" -quiet "$@" &&
        xcrun xcresulttool get test-results tests --path "$result" > "$work/$group.json"
}

mkdir -p build
work=$(mktemp -d build/tests.XXXXXXXX)
status=0
promises_pid=
if [ "$#" -eq 0 ]; then
    "$promises" &
    promises_pid=$!
    # Only builds the app; running it needs a drag by hand.
    "$result_lifetime" build &
    result_lifetime_pid=$!
    # Other suites can occupy the main thread past these tests' deadlines.
    set -- 'SettingsWindowTests/showingMinimizedSettingsRestoresThePanel()' \
        'ShelfControllerTests/reopeningDuringHideLeavesOneInteractiveShelf()' \
        'GeneratedFileTests/delayedCleanupLeavesANewFileAtTheOldPath()'
    run_tests Shelf skip "$@" || status=$?
    run_tests MainRunLoop only "$@" || status=$?
else
    run_tests Shelf only "$@" || status=$?
fi

# xcodebuild can succeed even when some -only-testing selectors matched nothing.
if [ "$status" -eq 0 ]; then
    /usr/bin/python3 - "$work" "$repeat" "$@" <<'PY' || status=$?
import json
import sys
from pathlib import Path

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
tests = []
for path in Path(sys.argv[1]).glob("*.json"):
    with path.open() as file:
        group = list(cases(json.load(file)["testNodes"]))
    if not group:
        sys.exit(f"{path.stem} に実行されたテストがありません。")
    tests.extend(group)
for test in tests:
    name = test["nodeIdentifier"]
    if name in passed:
        sys.exit(f"{name} が重複して実行されました。")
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
fi

if [ "$status" -ne 0 ]; then
    echo "ShelfTests の検証に失敗しました（終了コード ${status}）。" >&2
fi
wait_for() {
    wait "$1" || {
        code=$?
        echo "$2に失敗しました（終了コード ${code}）。" >&2
        [ "$status" -ne 0 ] || status=$code
    }
}
if [ -n "$promises_pid" ]; then
    wait_for "$promises_pid" "File Promise の検証"
    wait_for "$result_lifetime_pid" "HTML 転送の検証用アプリのビルド"
fi
if [ "$status" -ne 0 ]; then
    echo "テストの記録は $work にあります。" >&2
    exit "$status"
fi
rm -rf "$work"
