"""Run one inventory of Swift tests and check the results against the exact selection."""
from collections import Counter
from difflib import get_close_matches
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

GROUPS = {"normal": "通常", "gui": "画面", "all": "全件", "focused": "指定分"}


def options(args):
    def usage():
        print("usage: scripts/test.sh [promises | [--repeat N] (normal | gui | all | SuiteName[/testName] ...)]\n"
              "       scripts/test.sh --plan [--repeat N] SuiteName ...",
              file=sys.stderr)
        sys.exit(2)

    repeat = 1
    if args[:1] == ["--repeat"]:
        if len(args) < 3 or not re.fullmatch("[1-9][0-9]*", args[1]):
            usage()
        repeat, args = int(args[1]), args[2:]
    if not args:
        desktop = os.getenv("MACVM") == "1" or os.getenv("GITHUB_ACTIONS") == "true"
        return "all" if desktop else "normal", repeat, []
    if len(args) == 1 and args[0] in ("normal", "gui", "all"):
        return args[0], repeat, []
    if any(not arg or arg.startswith("-") or arg in (*GROUPS, "promises") for arg in args):
        usage()
    return "focused", repeat, args


def source_suites(folder):
    declared = {}
    screen = {path.stem for path in (folder / "Screen").rglob("*.swift")}
    for path in folder.rglob("*.swift"):
        source = path.read_text()
        if not path.is_relative_to(folder / "Screen"):
            bases = re.findall(r'^[^/"\n]*\bclass\s+\w+\s*:\s*(\w+)', source, re.MULTILINE)
            if screen.intersection(bases):
                raise ValueError(f"画面を使うテストとその準備は ShelfTests/Screen に置いてください。{path}")
        count = len(re.findall(r'^[^/"\n]*@Test\b', source, re.MULTILINE))
        if not count:
            continue
        if path.stem in declared:
            raise ValueError(f"テストファイル名の重複 {path.stem}")
        declared[path.stem] = count
    return declared, screen


def plan_command(folder, args):
    """Check suite names and choose the host before queuing a VM or building."""
    group, _, names = options(args)
    if group != "focused" or any("/" in name for name in names):
        raise ValueError("--plan にはスイート名を指定してください。")
    declared, screen = source_suites(folder)
    for name in names:
        if name not in declared:
            matches = get_close_matches(name, declared, n=1)
            hint = f" 候補は {matches[0]} です。" if matches else ""
            raise ValueError(f"一致しないスイート {name}。{hint}")
    runner = ["macvm", "test"] if screen.intersection(names) else ["scripts/test.sh"]
    return shlex.join([*runner, *args])


def selection(inventory, folder, group, selectors):
    if inventory["errors"] or len(inventory["values"]) != 1:
        raise ValueError(f"テストプランを 1 つ列挙できませんでした。{inventory['errors']}")
    plan = inventory["values"][0]
    if plan["disabledTests"]:
        raise ValueError("無効なテスト " + ", ".join(t["identifier"] for t in plan["disabledTests"]))

    # One file per suite. Check each count, even when running just one method.
    declared, screen = source_suites(folder)
    tests = set()
    for test in plan["enabledTests"]:
        identifier = test["identifier"]
        name = identifier.removeprefix("ShelfTests/")
        if name == identifier or name in tests:
            raise ValueError(f"対象外または重複したテスト {identifier}")
        tests.add(name)
    found = Counter(name.partition("/")[0] for name in tests)
    if found != declared:
        raise ValueError("宣言と Xcode の件数が異なるスイート " + ", ".join(
            f"{s} ({declared.get(s, 0)} / {found[s]})" for s in sorted(set(declared) | set(found))
            if declared.get(s) != found[s]))

    gui = {name for name in tests if name.partition("/")[0] in screen}
    if not gui or gui == tests:
        raise ValueError("通常テストと画面テストのどちらかが 0 件です。")
    if group == "focused":
        missing = set(selectors) - tests - set(found)
        if missing:
            raise ValueError("一致しないテスト " + ", ".join(sorted(missing)))
        return {name for name in tests if name in selectors or name.partition("/")[0] in selectors}
    return {"normal": tests - gui, "gui": gui, "all": tests}[group]


def nodes(tree, kind):
    for node in tree:
        if node["nodeType"] == kind:
            yield node
        yield from nodes(node.get("children", []), kind)


def verify(tests, selected, repeat):
    passed = set()
    runs = 0
    expected = list(range(1, repeat + 1))
    for test in tests:
        name = test["nodeIdentifier"]
        if name in passed:
            raise ValueError(f"{name} が重複して実行されました。")
        if test["result"] != "Passed":
            raise ValueError(f"{name} が成功しませんでした。")
        passed.add(name)
        arguments = list(nodes(test.get("children", []), "Arguments"))
        if (":" in name) != bool(arguments):
            raise ValueError(f"{name} の引数別の実行結果を確認できませんでした。")
        seen = set()
        for case in arguments or [test]:
            repeats = list(nodes(case.get("children", []), "Repetition"))
            actual = sorted(int(r["nodeIdentifier"]) for r in repeats) or [1]
            if actual != expected or any(r["result"] != "Passed" for r in [case, *repeats]):
                label = name if case is test else f'{name} ({case["name"]})'
                raise ValueError(f"{label} が指定どおり {repeat} 回成功したことを確認できませんでした。")
            # With --repeat the URL identifying the arguments is on each repetition, not its parent.
            if arguments:
                for run in repeats or [case]:
                    if run["nodeIdentifierURL"] in seen:
                        raise ValueError(f"{name} の引数別の実行結果が重複しています。")
                    seen.add(run["nodeIdentifierURL"])
            runs += len(actual)
    if not passed:
        raise ValueError("成功したテストがありません。")
    if passed - selected:
        raise ValueError("指定外のテスト " + ", ".join(sorted(passed - selected)))
    if selected - passed:
        raise ValueError("実行されなかったテスト " + ", ".join(sorted(selected - passed)))
    return runs


def report_failures(tests, bundle):
    missing = []
    for test in tests:
        failures = list(nodes([test], "Failure Message"))
        if test["result"] == "Failed" and not failures:
            missing.append(test["nodeIdentifier"])
        for failure in failures:
            at = failure.get("sourceLocation")
            place = f'{os.path.relpath(at["filePath"])}:{at["lineNumber"]}: ' if at else ""
            print(f'{place}{test["nodeIdentifier"]}: {failure["name"]}', file=sys.stderr)
    # Detached tasks can leave the only explanation in the action log.
    if missing:
        print("失敗したテスト " + ", ".join(missing), file=sys.stderr)
        log = subprocess.run(["xcrun", "xcresulttool", "get", "log", "--type", "action", "--path", bundle],
                             stdout=subprocess.PIPE)
        if log.returncode == 0:
            for line in dict.fromkeys(issue_lines(json.loads(log.stdout))):
                print(line, file=sys.stderr)


def issue_lines(section):
    output = section.get("testDetails", {}).get("emittedOutput", "")
    yield from (line for line in output.splitlines() if line.startswith("✘"))
    for child in section.get("subsections", []):
        yield from issue_lines(child)


def swift_tests(work, group, repeat, selectors, jobs):
    xcode = ["xcodebuild", "-project", "Shelf.xcodeproj", "-scheme", "Shelf", "-destination",
             f"platform=macOS,arch={os.uname().machine}", "-derivedDataPath", "build/DerivedData.noindex", "-quiet"]
    subprocess.run([*xcode, "build-for-testing", "-resultBundlePath", work / "Build.xcresult"], check=True)
    if group in ("normal", "all"):
        # These probes use Sparkle and the asset symbols of the Debug build.
        jobs["検証コードの型検査"] = subprocess.Popen([sys.executable, "tests/prepare.py", "check"])

    inventory = work / "inventory.json"
    subprocess.run([*xcode, "test-without-building", "-enumerate-tests", "-test-enumeration-style", "flat",
                    "-test-enumeration-format", "json", "-test-enumeration-output-path", inventory], check=True)
    selected = selection(json.loads(inventory.read_text()), Path("ShelfTests"), group, selectors)
    path = work / "selected.txt"
    path.write_text("".join(f"ShelfTests/{name}\n" for name in sorted(selected)))
    bundle = work / "ShelfTests.xcresult"
    command = [*xcode, "test-without-building", "-resultBundlePath", bundle]
    if group != "all":
        command += ["-only-testing", f"@{path}"]
    if repeat > 1:
        command += ["-test-iterations", str(repeat)]
    result = subprocess.run(command)
    output = work / "tests.json"
    with output.open("w") as file:
        read = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle], stdout=file)
    if read.returncode:
        result.check_returncode()
        read.check_returncode()
    tests = list(nodes(json.loads(output.read_text())["testNodes"], "Test Case"))
    report_failures(tests, bundle)
    result.check_returncode()
    runs = verify(tests, selected, repeat)
    print(f"ShelfTests {GROUPS[group]} {len(selected)} 件成功（引数別、各 {repeat} 回、計 {runs} 回実行）")


def main():
    if sys.argv[1:2] == ["--plan"]:
        try:
            print(plan_command(Path("ShelfTests"), sys.argv[2:]))
        except (OSError, ValueError) as error:
            print(error, file=sys.stderr)
            sys.exit(2)
        return
    group, repeat, selectors = options(sys.argv[1:])
    Path("build").mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="tests.", dir="build"))
    jobs = {}
    status = 0
    try:
        if group in ("normal", "all"):
            with (work / "paste.log").open("w") as log:
                jobs["専用ボードでのペースト"] = subprocess.Popen(["tests/paste/build.sh"], stdout=log, stderr=subprocess.STDOUT)
            jobs["File Promise の検証"] = subprocess.Popen([".agents/skills/promise-lifetime/scripts/check.sh"])
            jobs["HTML 転送の検証用アプリのビルド"] = subprocess.Popen(["tests/result-lifetime/run.sh", "build"])
            jobs["表示の比較用アプリのビルド"] = subprocess.Popen(["tests/appearance/run.sh", "build"])
            jobs["性能の計測コードの確認"] = subprocess.Popen([sys.executable, "tests/performance/run.py", "check"])
            jobs["シェイクの計測ツールの確認"] = subprocess.Popen([sys.executable, "tests/shake/run.py", "check"])
            jobs["テストの実行と集計の検査"] = subprocess.Popen([sys.executable, "-B", "tests/test_execution.py"])
        swift_tests(work, group, repeat, selectors, jobs)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        status = getattr(error, "returncode", 1)
        print(f"ShelfTests の検証に失敗しました。{error}", file=sys.stderr)
    finally:
        for name, process in jobs.items():
            code = process.wait()
            if code:
                if name == "専用ボードでのペースト":
                    print((work / "paste.log").read_text(), file=sys.stderr)
                print(f"{name}に失敗しました（終了コード {code}）。", file=sys.stderr)
                status = status or code
    if status:
        print(f"テストの記録は {work} にあります。", file=sys.stderr)
        sys.exit(status)
    if jobs:
        print("専用ボードでペーストを確認しました。")
    shutil.rmtree(work)


if __name__ == "__main__":
    main()
