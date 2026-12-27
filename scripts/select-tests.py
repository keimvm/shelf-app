"""Select Swift tests from Xcode's inventory, before running any of them."""

import json
import re
import sys
from pathlib import Path


def declarations(folder):
    """Count @Test declarations and find suites whose setup needs a screen."""
    declared = 0
    classes = []
    for path in folder.rglob("*.swift"):
        source = path.read_text()
        declared += len(re.findall(r'^[^/"\n]*@Test\b', source, re.MULTILINE))
        classes.extend(re.findall(r'^[^/\n]*\bclass\s+(\w+)\s*:\s*(\w+)', source, re.MULTILINE))

    # A fixture can itself be a subclass, as CatsFixture is of ShelfControllerFixture.
    suites = {"AppFixture", "ShelfControllerFixture"}
    while derived := {name for name, base in classes if base in suites} - suites:
        suites.update(derived)
    return declared, suites


def select(inventory, declared, group, selectors, screen_suites):
    if inventory["errors"]:
        sys.exit(f"テスト一覧を取得できませんでした。{inventory['errors']}")
    if len(inventory["values"]) != 1:
        sys.exit("Shelf のテストプランを 1 つだけ指定してください。")
    plan = inventory["values"][0]
    if plan["disabledTests"]:
        sys.exit("無効なテスト " + ", ".join(t["identifier"] for t in plan["disabledTests"]))
    tests = set()
    for test in plan["enabledTests"]:
        name = test["identifier"]
        if not name.startswith("ShelfTests/"):
            sys.exit(f"ShelfTests 以外のテストが含まれています。{name}")
        if name in tests:
            sys.exit(f"Xcode のテスト一覧に重複があります。{name}")
        tests.add(name)
    if len(tests) != declared:
        sys.exit(f"ShelfTests に宣言した {declared} 件に対し、Xcode のテスト一覧は {len(tests)} 件です。")

    gui = {test for test in tests if test.split("/")[1] in screen_suites}
    for line in selectors:
        selector = line.strip()
        if not selector or selector.startswith("#"):
            continue
        name = "ShelfTests/" + selector
        matches = {test for test in tests if test == name or test.startswith(name + "/")}
        if not matches:
            sys.exit(f"画面テストの指定に一致するテストがありません。{selector}")
        if gui & matches:
            sys.exit(f"画面テストの指定が重複しています。{selector}")
        gui.update(matches)
    if not gui or gui == tests:
        sys.exit("通常テストと画面テストのどちらかが 0 件です。tests/gui-tests.txt を確認してください。")
    return {"normal": tests - gui, "gui": gui, "all": tests}[group]


if __name__ == "__main__":
    path, group = sys.argv[1:]
    declared, suites = declarations(Path("ShelfTests"))
    inventory = json.loads(Path(path).read_text())
    selectors = Path("tests/gui-tests.txt").read_text().splitlines()
    for name in sorted(select(inventory, declared, group, selectors, suites)):
        print(name)
