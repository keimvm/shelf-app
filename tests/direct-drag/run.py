#!/usr/bin/python3
"""Read directly dragged temporary files in another sandboxed process, at the pace of slow receivers."""
from pathlib import Path
import argparse
import os
import plistlib
import subprocess
import tempfile
import threading
import time
import uuid

os.chdir(Path(__file__).resolve().parents[2])
root = Path.cwd()
source = root / "tests/direct-drag"

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--revision", help="比較するために、このコミットの製品コードで動かす")
options = parser.parse_args()

Path("build/direct-drag").mkdir(parents=True, exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="run.", dir=root / "build/direct-drag")
work = Path(trial.name)
product = root
if options.revision:
    product = work / "product"
    product.mkdir()
    archive = subprocess.run(["git", "archive", options.revision, "Shelf/Items", "Shelf/Shelf"], check=True, stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", product], input=archive.stdout, check=True)

(work / "bin").mkdir()
binary = work / "bin/DirectDrag"
sources = sorted(product.glob("Shelf/Items/*.swift")) + sorted(product.glob("Shelf/Shelf/*.swift"))
build = subprocess.run(["sh", root / "scripts/build-check.sh", binary, source / "run.py",
                        "-O", "-target", os.uname().machine + "-apple-macos14.0", "--", *sources, source / "DirectDrag.swift"],
                       cwd=work)
if build.returncode:
    raise SystemExit("ビルドできませんでした")


def application(role):
    """The sender and the receivers must not share a sandbox container."""
    app = work / (role + ".app")
    executable = app / "Contents/MacOS/DirectDrag"
    executable.parent.mkdir(parents=True)
    info = plistlib.loads((source / "Info.plist").read_bytes())
    info["CFBundleIdentifier"] = f"dev.keimvm.DirectDrag.{role}.{uuid.uuid4().hex}"
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    executable.write_bytes(binary.read_bytes())
    executable.chmod(0o755)
    subprocess.run(["codesign", "--sign", "-", "--entitlements", "tests/Local.entitlements", app], check=True)
    return executable


run = "DirectDrag." + uuid.uuid4().hex
expected, gone, left = {}, {}, {}
quit_with = None
ready = threading.Event()
sender = subprocess.Popen([application("Sender"), "send", run], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def listen():
    global quit_with
    for line in sender.stdout:
        kind, *fields = line.split()
        if kind == "sent":
            expected[fields[0]] = fields[1:]
        elif kind == "ready":
            ready.set()
        elif kind == "gone":
            gone.setdefault(fields[0], []).append(int(fields[1]))
        elif kind == "left":
            left[fields[0]] = tuple(int(field.partition("=")[2]) for field in fields[1:])
        elif kind == "quit":
            quit_with = int(fields[0])
    ready.set()


listener = threading.Thread(target=listen)
listener.start()
receiver = application("Receiver")
ready.wait(60)
try:
    names = list(expected)
    if sender.poll() is not None or not names:
        raise SystemExit("送信側を起動できませんでした")
    # Each receiver counts its time from here.
    start = time.monotonic()
    receivers = {name: subprocess.Popen([receiver, "receive", run, name], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                 for name in names}
    print(f"{len(names)} 通りの受け取りを同時に進めています（約 5 分）", flush=True)
    time.sleep(12)
    receivers["killed"].kill()
    results = {}
    for name, process in receivers.items():
        out, err = process.communicate(timeout=240)
        copies = out.split()
        if name == "killed":
            results[name] = "途中で終了"
        elif process.returncode:
            results[name] = "失敗 " + (err.splitlines() or ["?"])[-1]
        elif not copies:
            results[name] = "読まない"
        else:
            results[name] = "一致" if copies == expected[name] else "不一致"
    # A file first read after 150 seconds is looked at after 210 and deleted after 240.
    time.sleep(max(0, start + 255 - time.monotonic()))
finally:
    if sender.poll() is None:
        sender.stdin.close()
        sender.wait(timeout=20)
    listener.join()
if sender.returncode:
    raise SystemExit(f"送信側が終了コード {sender.returncode} で終わりました")

print("| 受け取り方 | 内容 | 残ったカード | 残ったファイル | 削除（ドラッグ終了から秒） |\n|---|---|---|---|---|")
for name in names:
    cards, files = left[name]
    print(f"| {name} | {results[name]} | {cards} | {files} | {', '.join(map(str, gone.get(name, []))) or '—'} |")
print(f"終了後に残った保存先 {quit_with}")

# Everything arrives, except for a file opened again long after its first use.
wanted = {name: "一致" for name in names} | {"killed": "途中で終了", "cancelled": "読まない", "unread": "読まない"}
wanted.pop("peeking")
wrong = [name for name, result in wanted.items() if results[name] != result]
wrong += [name for name in names if left[name] != ((1, 1) if name == "cancelled" else (0, 1) if name in {"unread", "kept"} else (0, 0))]
if quit_with != 0:
    wrong.append("quit")
if wrong and not options.revision:
    raise SystemExit("期待と異なる結果: " + ", ".join(sorted(set(wrong))))
if not options.revision:
    print("PASS")
