#!/usr/bin/python3
"""Read directly dragged temporary files in another sandboxed process, at the pace of slow receivers."""
from pathlib import Path
import argparse
import os
import signal
import subprocess
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from probe import read_report
from programs import application, build

os.chdir(Path(__file__).resolve().parents[2])
root = Path.cwd()

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--revision", help="比較するために、このコミットの製品コードで動かす")
options = parser.parse_args()

Path("build/direct-drag").mkdir(parents=True, exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="run.", dir=root / "build/direct-drag")
work = Path(trial.name)
binary = build("DirectDrag", work, options.revision)
signing = "--entitlements", "tests/Local.entitlements"

# A missing sender line must not silently remove a scenario from the test.
names = ("within30", "after45", "kept", "after150", "slow", "reopening", "sequence", "package",
         "clone", "coordinated", "killed", "cancelled", "unread", "peeking")


run = "DirectDrag." + uuid.uuid4().hex
receiver = application(work, binary, "Receiver", *signing)
receivers, expected, results = {}, {}, {}
sender = subprocess.Popen([application(work, binary, "Sender", *signing), "send", run],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE)
try:
    report = read_report(sender.stdout, b"ready\n")
    for line in report.splitlines():
        kind, *fields = line.split()
        if kind == "sent":
            name, *digests = fields
            if name in expected or len(digests) != (5 if name == "sequence" else 1):
                raise SystemExit(f"{name} の送信件数が異なります")
            expected[name] = digests
    if set(expected) != set(names):
        raise SystemExit("送信した試料を確認してください " + ", ".join(sorted(set(expected) ^ set(names))))
    for name in names:
        receivers[name] = subprocess.Popen([receiver, "receive", run, name], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    print(f"{len(names)} 通りの受け取りを同時に進めています（約 3 分）", flush=True)
    interrupted = receivers["killed"]
    read_report(interrupted.stderr, b"copying\n", 45)
    interrupted.kill()
    for name, process in receivers.items():
        out, err = process.communicate(timeout=240)
        copies = out.decode().split()
        if name == "killed" and process.returncode == -signal.SIGKILL:
            results[name] = "途中で終了"
        elif process.returncode:
            results[name] = "失敗 " + (err.decode().splitlines() or ["?"])[-1]
        elif not copies:
            results[name] = "読まない"
        else:
            results[name] = "一致" if copies == expected[name] else "不一致"
    report += sender.communicate(timeout=20)[0].decode()
finally:
    for process in [*receivers.values(), sender]:
        if process.poll() is None:
            process.kill()
        process.wait()

if sender.returncode:
    raise SystemExit(f"送信側が終了コード {sender.returncode} で終わりました")

gone, left = {}, {}
quit_with = None
for line in report.splitlines():
    kind, *fields = line.split()
    if kind == "gone":
        gone.setdefault(fields[0], []).append(int(fields[1]))
    elif kind == "left":
        left[fields[0]] = tuple(int(field.partition("=")[2]) for field in fields[1:])
    elif kind == "quit":
        quit_with = int(fields[0])

print("| 受け取り方 | 内容 | 残ったカード | 残ったファイル | 削除（ドラッグ終了から秒） |\n|---|---|---|---|---|")
for name in names:
    cards, files = left[name]
    print(f"| {name} | {results[name]} | {cards} | {files} | {', '.join(map(str, gone.get(name, []))) or '—'} |")
print(f"終了後に残った保存先 {quit_with}")

# Even the receiver that only peeked at first must get the whole file on reopening.
wanted = {name: "一致" for name in names} | {"killed": "途中で終了", "cancelled": "読まない", "unread": "読まない"}
wrong = [name for name, result in wanted.items() if results[name] != result]
wrong += [name for name in names if name in gone or left[name] != (int(name == "cancelled"), len(expected[name]))]
if quit_with != 0:
    wrong.append("quit")
if wrong and not options.revision:
    raise SystemExit("期待と異なる結果: " + ", ".join(sorted(set(wrong))))
if not options.revision:
    print("PASS")
