#!/usr/bin/python3
"""Quit and start the cats of the product in one disposable App Sandbox container, and change their originals in between."""
from contextlib import contextmanager
from pathlib import Path
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from probe import paused_probe, read_report

os.chdir(Path(__file__).resolve().parents[2])
root = Path.cwd()
Path("build/workspaces").mkdir(parents=True, exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="run.", dir=root / "build/workspaces")
work = Path(trial.name)
bundle_id = "dev.keimvm.WorkspaceTrial." + uuid.uuid4().hex
failures = []

(work / "bin").mkdir()
binary = work / "bin/Workspaces"
subprocess.run(["sh", root / "scripts/build-check.sh", binary, root / "tests/workspaces/run.py", "--cats", root / "Shelf",
                "-O", "-target", os.uname().machine + "-apple-macos26.0", "--", root / "tests/workspaces/Workspaces.swift"],
               cwd=work, check=True)
# Without entitlements it is another app.
subprocess.run(["codesign", "--force", "--sign", "-", binary], check=True)


def application(version):
    """An update has another signature, but the same identifier."""
    app = work / f"{version}.app"
    executable = app / "Contents/MacOS/Workspaces"
    executable.parent.mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=bundle_id, CFBundleExecutable="Workspaces", CFBundlePackageType="APPL", CFBundleVersion=version, LSUIElement=True)))
    executable.write_bytes(binary.read_bytes())
    executable.chmod(0o755)
    subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements", "tests/Local.entitlements", app], check=True)
    return executable


@contextmanager
def running(app, *command, crash=False):
    # Registering the two large groups can wait for settle() three times, up to 22 seconds each.
    with paused_probe(app, *command, crash=crash, timeout=120 if command[0] == "crowd" else 60) as (_, line):
        yield json.loads(line)


@contextmanager
def handing(board, *files):
    """Offers the files for as long as Finder would run."""
    with paused_probe(binary, "hand", board, *files) as (_, line):
        if line != "ready\n":
            raise SystemExit("原本を渡せませんでした")
        yield


def check(step, actual, expected):
    print(("  ok    " if actual == expected else "  FAIL  ") + step, flush=True)
    if actual != expected:
        failures.append(f"{step}: {expected!r} のはずが {actual!r}")


def contents(shown):
    return {cat["name"]: [(item["name"], item.get("problem"), item.get("text")) for item in cat["items"]] for cat in shown["cats"]}


originals = work / "originals"
originals.mkdir()
names = ["そのまま", "改名", "移動", "保存", "上書き", "削除", "差し替え"]
for name in names:
    (originals / f"{name}.txt").write_text(name)
(originals / "見積.txt").write_text("見積")
boards = {name: name + "-" + uuid.uuid4().hex for name in ("会社案内", "見積")}
first, second = boards.values()
note = [("メモ.txt", None, "メモ")]
app = application("1")
with handing(first, *(originals / f"{name}.txt" for name in names)), handing(second, originals / "見積.txt"), \
        running(app, "register", first, second) as shown:
    before = contents(shown)
    folders = {cat["name"]: Path(cat["path"]) for cat in shown["cats"]}
    check("登録すると手元から移る", (before[first], before[second]),
          ([(f"{name}.txt", None, name) for name in names] + note, [("見積.txt", None, "見積")] + note))
    check("手元に置いたもの", [name for name, _, _ in before["手元"]], ["手元.txt"])

with running(app, "show") as shown:
    check("開き直しても作業場だけが同じ中身で並ぶ", contents(shown), before | {"手元": []})
    check("最後に使った猫", shown["current"], second)

document = originals / "保存.txt"
with paused_probe(app, "copy-opened", document.name) as (child, ready):
    if ready != "ready\n":
        raise SystemExit("編集中の原本を手元に置けませんでした")
    old = document.stat().st_ino
    subprocess.run([binary, "save", document, "編集中"], check=True, timeout=30)
    edited = contents(json.loads(read_report(child.stdout)))
    saved = [(document.name, None, "編集中")]
    check("別プロセスの置き換え保存後に作業場と手元の両方から読める",
          (document.stat().st_ino != old, [item for item in edited[first] if item[0] == document.name], edited["手元"]),
          (True, saved, saved))

(originals / "改名.txt").rename(originals / "改名後.txt")
(originals / "別の場所").mkdir()
(originals / "移動.txt").rename(originals / "別の場所/移動.txt")
subprocess.run([binary, "save", originals / "保存.txt", "保存後"], check=True)
with open(originals / "上書き.txt", "r+") as file:
    file.write("上書き後")
(originals / "削除.txt").unlink()
(originals / "差し替え.txt").unlink()
(originals / "差し替え.txt").write_text("別のファイル")
available = [("そのまま.txt", None, "そのまま"), ("改名後.txt", None, "改名"), ("移動.txt", None, "移動"), ("保存.txt", None, "保存後"),
             ("上書き.txt", None, "上書き後")]
left = [("削除.txt", "missing", None), ("差し替え.txt", "unverified", None)]
after = available + left + note
with running(app, "show") as shown:
    check("終了中に変えた原本", contents(shown)[first], after)

update = application("2")
with running(update, "show", crash=True) as shown:
    check("更新した版でも読める", contents(shown)[first], after)
with running(update, "rest", originals / "そのまま.txt", crash=True) as shown:
    check("起動直後に箱に入れると遅れて届いた原本へのアクセス権も手放す", shown["couldReadWhileResting"], False)
    check("箱に入れる", (list(contents(shown)), shown["resting"]), (["手元", second], [first]))
with running(update, "wake") as shown:
    check("強制終了の後に箱から起こす", (list(contents(shown)), shown["resting"], shown["current"]), (["手元", second, first], [], first))
    check("起こした猫の中身", contents(shown)[first], after)
with running(update, "undo", originals / "そのまま.txt") as shown:
    check("取り消し待ちの原本も箱に入れると読めない", shown["couldReadWhileResting"], False)
    check("起こして元に戻すと原本を再び読める", contents(shown)[first], after)
with running(update, "copy", "別の猫", crash=True) as shown:
    check("同じ原本をもう一度置いても1枚のまま、元の猫を休ませても追加先だけで読める",
          (shown["resting"], contents(shown)["別の猫"]), ([first], available + note))
with running(update, "show") as shown:
    check("強制終了後も追加した猫で読める", contents(shown)["別の猫"], available + note)
with running(update, "finish-copy") as shown:
    check("元の猫を起こして追加先をなくしても原本とメモが残る", contents(shown), {"手元": [], second: before[second], first: after})
moved = [("見積.txt", None, "見積")] + note + available + [("メモ 2.txt", None, "メモ")]
with running(update, "move", crash=True) as shown:
    check("使えない原本を残して手元を経て別の作業場に移す", contents(shown), {"手元": [], second: moved, first: left})
    check("移した一時ファイルは元の作業場から消える", [file.name for file in folders[first].rglob("*") if file.is_file()], [])
with running(update, "show") as shown:
    check("移した直後に強制終了しても移した先で読める", contents(shown), {"手元": [], second: moved, first: left})
with running(update, "forget") as shown:
    check("なくす", list(contents(shown)), ["手元"])
check("なくした作業場のフォルダ", [str(folders[name]) for name in (first, second) if folders[name].exists()], [])
check("原本", {file.name: file.read_text() for file in originals.rglob("*.txt")},
      {"そのまま.txt": "そのまま", "改名後.txt": "改名", "移動.txt": "移動", "保存.txt": "保存後", "上書き.txt": "上書き後",
       "差し替え.txt": "別のファイル", "見積.txt": "見積"})

# More originals than macOS gives access to at a time (verification.md §64).
crowds = {}
for name in ("一組目", "二組目"):
    folder = work / name
    folder.mkdir()
    crowds[name + "-" + uuid.uuid4().hex] = [folder / f"{index:04}-{'x' * 120}.txt" for index in range(1000)]
for name, files in crowds.items():
    for file in files:
        file.write_text(file.name)


def readable(shown):
    return {cat["name"]: sum(item.get("text") == item["name"] for item in cat["items"]) for cat in shown["cats"]
            if cat["name"] in crowds}


one, two = crowds
with handing(one, *crowds[one]), handing(two, *crowds[two]), running(update, "crowd", one, two) as shown:
    print(f"  合わせて 2,000 件の作業場を起こすと読める件数 {list(readable(shown).values())}")
    check("合わせて上限まで読める", 1000 < sum(readable(shown).values()) < 2000, True)
with running(update, "show") as shown:
    check("起動し直しても上限まで読める", 1000 < sum(readable(shown).values()) < 2000, True)
with running(update, "relieve") as shown:
    check("一方を箱に入れると、もう一方はすべて読める", (shown["resting"], readable(shown)), ([one], {two: 1000}))
with running(update, "wake"):
    pass
with running(update, "forget") as shown:
    check("上限を試した作業場を片付ける", (list(contents(shown)), shown["resting"]), (["手元"], []))

# Give the two files the same creation time. FAT32 also reuses the file number.
volume = work / "volume"
volume.mkdir()
image = work / "trial.dmg"
subprocess.run(["hdiutil", "create", "-quiet", "-size", "64m", "-fs", "MS-DOS FAT32",
                "-volname", "OKN" + uuid.uuid4().hex[:6], image], check=True)
subprocess.run(["hdiutil", "attach", "-nobrowse", "-mountpoint", volume, image], check=True)
try:
    sample = volume / "sample.txt"
    sample.write_text("ORIGINAL")
    subprocess.run([binary, "date", sample], check=True)
    old = sample.stat()
    with handing(first, sample), running(update, "register", first) as shown:
        check("FAT32 の原本を登録", contents(shown)[first][0][2], "ORIGINAL")
    sample.unlink()
    sample.write_text("REPLACEMENT")
    subprocess.run([binary, "date", sample], check=True)
    new = sample.stat()
    check("FAT32 でファイル番号と作成日時が一致", (new.st_ino, new.st_birthtime), (old.st_ino, old.st_birthtime))
    with running(update, "show") as shown:
        check("FAT32 の別ファイルを読まず置き直しを求める", contents(shown)[first][0], ("sample.txt", "unverified", None))
    with running(update, "forget") as shown:
        check("試験用の作業場を片付ける", list(contents(shown)), ["手元"])
    check("差し替えたファイルの中身", sample.read_text(), "REPLACEMENT")
finally:
    subprocess.run(["hdiutil", "detach", volume], check=True)

if failures:
    raise SystemExit("\n".join(failures))
print("PASS")
