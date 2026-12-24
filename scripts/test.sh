#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

usage() {
    echo "usage: $0 [promises | [--repeat N] SuiteName[/testName] ...]" >&2
    exit 2
}

promises=.agents/skills/promise-lifetime/scripts/check.sh
result_lifetime=tests/result-lifetime/run.sh
appearance=tests/appearance/run.sh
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
    code=0
    xcodebuild test -project Shelf.xcodeproj -scheme Shelf \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData.noindex \
        -resultBundlePath "$result" -quiet "$@" || code=$?
    # A failed build leaves no tests to read.
    if ! xcrun xcresulttool get test-results tests --path "$result" > "$work/$group.json"; then
        rm "$work/$group.json"
        [ "$code" -ne 0 ] || code=1
    fi
    return "$code"
}

# DiagnosticLog takes no text made at run time, so nothing else may write to the log (N11).
if grep -rnE '\b(Logger|OSLog|NSLog|os_log|print|debugPrint|dump)\(' Shelf --include='*.swift' | grep -v '^Shelf/Items/DiagnosticLog\.swift:' >&2; then
    echo "ログの出力には DiagnosticLog を使ってください。" >&2
    exit 1
fi

mkdir -p build
work=$(mktemp -d build/tests.XXXXXXXX)
status=0
declared=0
promises_pid=
if [ "$#" -eq 0 ]; then
    tests/paste/build.sh > "$work/paste.log" 2>&1 &
    paste_pid=$!
    "$promises" &
    promises_pid=$!
    # Only build the apps; running them needs a drag by hand or the screen.
    "$result_lifetime" build &
    result_lifetime_pid=$!
    "$appearance" build &
    appearance_pid=$!
    # Check the Swift sources and the reporting rules. Measuring needs a quiet Mac.
    /usr/bin/python3 tests/performance/run.py check &
    performance_pid=$!
    # Builds the app and checks the counting. Shaking needs a hand.
    /usr/bin/python3 tests/shake/run.py check &
    shake_pid=$!
    declared=$(grep -rhE '^[^/"]*@Test' ShelfTests | wc -l)
    # Other suites can occupy the main thread past these tests' deadlines.
    set -- 'SettingsWindowTests/showingMinimizedSettingsRestoresThePanel()' \
        'ShelfControllerTests/reopeningDuringHideLeavesOneInteractiveShelf()' \
        'GeneratedFileTests/delayedCleanupLeavesANewFileAtTheOldPath()' \
        'HandedOutFilesTests' \
        'ShelfControllerTests/anEmptiedShelfOffersTheUndoAndHidesOnceThePointerLeaves()' \
        'ShelfControllerTests/expiredUndoDeletesOnlyTheGeneratedFiles()' \
        'ZIPSelectionTests/cancelledWorkCannotPublishEvenWhenTheSameSelectionReturns(_:)'
    run_tests Shelf skip "$@" || status=$?
    # Use the app build's Sparkle and generated asset symbols. Never run the instrumented copies here.
    /usr/bin/python3 tests/prepare.py check &
    probes_pid=$!
    run_tests MainRunLoop only "$@" || status=$?
else
    run_tests Shelf only "$@" || status=$?
fi

# xcodebuild can succeed even when some -only-testing selectors matched nothing or a test did not run.
/usr/bin/python3 - "$work" "$status" "$declared" "$repeat" "$@" <<'PY' || status=$?
import json
import os
import subprocess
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

def failures(nodes):
    for node in nodes:
        if node["nodeType"] == "Failure Message":
            yield node
        yield from failures(node.get("children", []))

def issue_lines(section):
    output = section.get("testDetails", {}).get("emittedOutput", "")
    yield from (line for line in output.splitlines() if line.startswith("✘"))
    for child in section.get("subsections", []):
        yield from issue_lines(child)

work, status, declared, repeat = Path(sys.argv[1]), *map(int, sys.argv[2:5])
selectors = set(sys.argv[5:])
expected = list(range(1, repeat + 1))
passed = set()
runs = 0
tests = []
for path in work.glob("*.json"):
    with path.open() as file:
        group = list(cases(json.load(file)["testNodes"]))
    if not group and not status:
        sys.exit(f"{path.stem} に実行されたテストがありません。")
    # Xcode can mark a parameterized test as failed but only log the issue from a detached task.
    unreported = [t["nodeIdentifier"] for t in group if t["result"] == "Failed" and not any(failures([t]))]
    if unreported:
        print("失敗したテスト " + ", ".join(unreported), file=sys.stderr)
        log = subprocess.run(["xcrun", "xcresulttool", "get", "log", "--type", "action",
                              "--path", path.with_suffix(".xcresult")], stdout=subprocess.PIPE)
        if log.returncode == 0:
            for line in dict.fromkeys(issue_lines(json.loads(log.stdout))):
                print(line, file=sys.stderr)
    tests.extend(group)
for test in tests:
    for failure in failures([test]):
        at = failure.get("sourceLocation")
        place = f'{os.path.relpath(at["filePath"])}:{at["lineNumber"]}: ' if at else ""
        print(f'{place}{test["nodeIdentifier"]}: {failure["name"]}', file=sys.stderr)
if status:
    sys.exit(status)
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
missing = selectors - passed - {name.partition("/")[0] for name in passed}
if missing:
    sys.exit("実行されなかったテスト " + ", ".join(sorted(missing)))
if declared and len(passed) != declared:
    sys.exit(f"ShelfTests に宣言した {declared} 件に対し、成功したテストは {len(passed)} 件です。")
print(f"ShelfTests {len(passed)} 件成功" + (f"（各 {repeat} 回、計 {runs} 回実行）" if repeat > 1 else ""))
PY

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
    if wait "$paste_pid"; then
        echo "専用ボードでペーストを確認しました。"
    else
        cat "$work/paste.log" >&2
        status=1
    fi
    wait_for "$promises_pid" "File Promise の検証"
    wait_for "$result_lifetime_pid" "HTML 転送の検証用アプリのビルド"
    wait_for "$appearance_pid" "表示の比較用アプリのビルド"
    wait_for "$performance_pid" "性能の計測コードの確認"
    wait_for "$shake_pid" "シェイクの計測ツールの確認"
    wait_for "$probes_pid" "検証コードの型検査"
fi
if [ "$status" -ne 0 ]; then
    echo "テストの記録は $work にあります。" >&2
    exit "$status"
fi
rm -rf "$work"
