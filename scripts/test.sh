#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

usage() {
    echo "usage: $0 [promises | [--repeat N] (normal | gui | all | SuiteName[/testName] ...)]" >&2
    echo "引数なしでは通常テスト、macvm と GitHub Actions では全件を実行します。" >&2
    exit 2
}

# Respect an explicit choice (including CI's) without changing the system selection.
if [ -z "${DEVELOPER_DIR:-}" ] && [ "$(xcode-select -p)" = /Library/Developer/CommandLineTools ] &&
    [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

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
case "$#:${1-}" in
    0:)
        # Both macvm and the GitHub Actions runner have a logged-in desktop.
        group=normal
        if [ "${MACVM:-}" = 1 ] || [ "${GITHUB_ACTIONS:-}" = true ]; then group=all; fi
        ;;
    1:normal|1:gui|1:all) group=$1 ;;
    *)
        group=focused
        for selector do
            case "$selector" in ''|-*|promises|normal|gui|all) usage ;; esac
        done
        ;;
esac

xcodebuild_shelf() {
    xcodebuild -project Shelf.xcodeproj -scheme Shelf \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData.noindex \
        -quiet "$@"
}

run_tests() {
    if [ "$group" = focused ]; then
        for selector do
            shift
            set -- "$@" "-only-testing:ShelfTests/$selector"
        done
        set -- test "$@"
    else
        xcodebuild_shelf test-without-building -enumerate-tests -test-enumeration-style flat \
            -test-enumeration-format json -test-enumeration-output-path "$work/inventory.json" || return $?
        /usr/bin/python3 scripts/select-tests.py "$work/inventory.json" "$group" \
            > "$work/selected.txt" || return $?
        set -- test-without-building
        if [ "$group" != all ]; then set -- "$@" -only-testing "@$work/selected.txt"; fi
    fi
    if [ "$repeat" != 1 ]; then set -- "$@" -test-iterations "$repeat"; fi
    code=0
    xcodebuild_shelf "$@" -resultBundlePath "$work/ShelfTests.xcresult" || code=$?
    # A failed build leaves no tests to read.
    if ! xcrun xcresulttool get test-results tests --path "$work/ShelfTests.xcresult" > "$work/tests.json"; then
        rm "$work/tests.json"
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
paste_pid=
probes_pid=
if [ "$group" = normal ] || [ "$group" = all ]; then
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
fi
if [ "$group" = focused ]; then
    run_tests "$@" || status=$?
elif xcodebuild_shelf build-for-testing -resultBundlePath "$work/Build.xcresult"; then
    if [ -n "$paste_pid" ]; then
        # The probes only need Sparkle and the generated asset symbols from this build.
        /usr/bin/python3 tests/prepare.py check &
        probes_pid=$!
    fi
    run_tests || status=$?
else
    status=$?
fi

# xcodebuild can succeed even when some -only-testing selectors matched nothing or a test did not run.
/usr/bin/python3 - "$work" "$status" "$group" "$repeat" "$@" <<'PY' || status=$?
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

work, status, group, repeat = Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3], int(sys.argv[4])
expected = list(range(1, repeat + 1))
passed = set()
runs = 0
tests = []
path = work / "tests.json"
if path.exists():
    with path.open() as file:
        tests = list(cases(json.load(file)["testNodes"]))
    # Xcode can mark a parameterized test as failed but only log the issue from a detached task.
    unreported = [t["nodeIdentifier"] for t in tests if t["result"] == "Failed" and not any(failures([t]))]
    if unreported:
        print("失敗したテスト " + ", ".join(unreported), file=sys.stderr)
        log = subprocess.run(["xcrun", "xcresulttool", "get", "log", "--type", "action",
                              "--path", work / "ShelfTests.xcresult"], stdout=subprocess.PIPE)
        if log.returncode == 0:
            for line in dict.fromkeys(issue_lines(json.loads(log.stdout))):
                print(line, file=sys.stderr)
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
if group == "focused":
    missing = set(sys.argv[5:]) - passed - {name.partition("/")[0] for name in passed}
else:
    selected = {name.split("/", 1)[1] for name in (work / "selected.txt").read_text().splitlines()}
    missing = selected - passed
    if passed - selected:
        sys.exit("指定外のテスト " + ", ".join(sorted(passed - selected)))
if missing:
    sys.exit("実行されなかったテスト " + ", ".join(sorted(missing)))
label = {"normal": "通常", "gui": "画面", "all": "全件", "focused": "指定分"}[group]
print(f"ShelfTests {label} {len(passed)} 件成功" + (f"（各 {repeat} 回、計 {runs} 回実行）" if repeat > 1 else ""))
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
if [ -n "$paste_pid" ]; then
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
    if [ -n "$probes_pid" ]; then wait_for "$probes_pid" "検証コードの型検査"; fi
fi
if [ "$status" -ne 0 ]; then
    echo "テストの記録は $work にあります。" >&2
    exit "$status"
fi
rm -rf "$work"
