#!/usr/bin/python3
"""Drop temporary files, or originals, from the shelf on Finder and on a web page that reads them late.

The pointer moves by itself for about two seconds per drop. Leave the mouse alone until all of them are accepted.
Mail reads an attachment when it saves the draft, so close the message without saving at the end.
"""
from pathlib import Path
import argparse
import hashlib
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
parser.add_argument("--mail", action="store_true", help="代わりにメールの新規メッセージに落とし、添付を手で戻して照合する。送信はしない")
parser.add_argument("--originals", action="store_true",
                    help="代わりに原本を渡す。ドロップの前に 1 件を改名し、元の名前で別のファイルを作る")
parser.add_argument("--revision", help="比較するために、このコミットの製品コードで動かす")
options = parser.parse_args()

Path("build/direct-drag").mkdir(parents=True, exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="apps.", dir=root / "build/direct-drag")
work = Path(trial.name)
product = root
if options.revision:
    product = work / "product"
    product.mkdir()
    archive = subprocess.run(["git", "archive", options.revision, "Shelf/Items", "Shelf/Shelf"], check=True, stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", product], input=archive.stdout, check=True)

(work / "bin").mkdir()
binary = work / "bin/Drop"
sources = sorted(product.glob("Shelf/Items/*.swift")) + sorted(product.glob("Shelf/Shelf/*.swift"))
build = subprocess.run(["sh", root / "scripts/build-check.sh", binary, source / "apps.py",
                        "-O", "-target", os.uname().machine + "-apple-macos14.0", "--", *sources, source / "Drop.swift"], cwd=work)
if build.returncode:
    raise SystemExit("ビルドできませんでした")


def application(role, *signing):
    app = work / (role + ".app")
    executable = app / "Contents/MacOS/DirectDrag"
    executable.parent.mkdir(parents=True)
    info = plistlib.loads((source / "Info.plist").read_bytes())
    info["CFBundleIdentifier"] = f"dev.keimvm.DirectDrag.{role}.{uuid.uuid4().hex}"
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    executable.write_bytes(binary.read_bytes())
    executable.chmod(0o755)
    subprocess.run(["codesign", "--sign", "-", *signing, app], check=True)
    return executable


sender_app = application("Sender", "--entitlements", "tests/Local.entitlements")
web_app = application("Web")


class Process:
    """A process whose output lines are kept with their arrival."""
    def __init__(self, *command):
        self.lines = []
        self.changed = threading.Condition()
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        threading.Thread(target=self.listen, daemon=True).start()

    def listen(self):
        for line in self.process.stdout:
            with self.changed:
                self.lines.append(line.split())
                self.changed.notify_all()
        with self.changed:
            self.lines.append(["closed"])
            self.changed.notify_all()

    def wait(self, kind, timeout):
        found = lambda: next((line for line in self.lines if line[0] in (kind, "failed", "closed")), None)
        with self.changed:
            self.changed.wait_for(found, timeout)
        line = found()
        if not line or line[0] != kind:
            raise SystemExit(f"{kind} に進めませんでした: {' '.join(line or ['時間切れ'])}")

    def fields(self, kind):
        return [line[1:] for line in self.lines if line[0] == kind]

    def close(self):
        if self.process.poll() is None:
            self.process.stdin.close()
        return self.process.wait(timeout=20)


def drop(contents, show):
    """Starts a sender, lets `show` bring up a window and returns once that window accepted the files."""
    sender = Process(sender_app, "send", contents)
    try:
        sender.wait("ready", 60)
        sender.process.stdin.write(f"{show()}\n")
        sender.process.stdin.flush()
        sender.wait("accepted", 60)
    except BaseException:
        sender.close()
        raise
    return sender


def opening(app, target):
    def show():
        subprocess.run(["open", "-a", app, target], check=True)
        return int(subprocess.check_output(["pgrep", "-x", app]))
    return show


def opening_page():
    global web
    web = Process(web_app, "web")
    return web.process.pid


def wait_until(done, seconds):
    deadline = time.monotonic() + seconds
    while not done() and time.monotonic() < deadline:
        time.sleep(1)


def all_gone():
    return all(len(sender.fields("gone")) == len(sender.fields("sent")) for sender, _ in senders.values())


def delivered(folder):
    # Mail hands over several attachments as one clipping.
    clippings = list(folder.glob("*.textClipping"))
    if clippings:
        archive = plistlib.loads(clippings[0].read_bytes())["UTI-Data"]["com.apple.webarchive"]
        output = subprocess.check_output(["xcrun", "swift", "tests/integration/Attachments.swift"], input=archive)
        return {name: hashlib.sha256(data).hexdigest() for name, data in plistlib.loads(output).items()}
    return {str(p.relative_to(folder)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in folder.rglob("*") if p.is_file() and p.name != ".DS_Store" and not p.relative_to(folder).parts[0].startswith(".")}


senders, web, volume = {}, None, None


def drop_on_mail():
    folder = work / "Okineko mail"
    folder.mkdir()
    senders["メール"] = (drop("files", opening("Mail", "mailto:")), folder)
    print("メールが受け取りました。一時ファイルが消えるまで待ちます", flush=True)
    wait_until(all_gone, 300)
    subprocess.run(["open", folder], check=True)
    print("メッセージに添付が 2 件現れたら、開いたフォルダにドラッグしてください", flush=True)
    wait_until(lambda: list(folder.glob("*.textClipping")) or len(list(folder.glob("*.bin"))) == 2, 540)
    time.sleep(5)


def drop_originals():
    folder = work / "Okineko drop"
    folder.mkdir()
    senders["Finder"] = (drop("originals", opening("Finder", folder)), folder)
    senders["Web ページ"] = (drop("originals", opening_page), None)
    print("どちらも受け取られました。約 2 分待ちます", flush=True)
    wait_until(lambda: len(web.fields("read")) == 3, 150)


def drop_on_finder_and_web():
    global volume
    image = work / "volume.dmg"
    subprocess.run(["hdiutil", "create", "-quiet", "-size", "40m", "-fs", "APFS", "-volname", "Okineko-" + uuid.uuid4().hex[:8], image], check=True)
    output = subprocess.check_output(["hdiutil", "attach", "-plist", "-nobrowse", image])
    volume = next(Path(e["mount-point"]) for e in plistlib.loads(output)["system-entities"] if e.get("mount-point"))
    # Closing its window is left to Finder, which does so when the folder goes away.
    for name, folder in [("Finder（同じボリューム）", work / "Okineko drop"), ("Finder（別のボリューム）", volume / "Okineko drop")]:
        folder.mkdir()
        senders[name] = (drop("package", opening("Finder", folder)), folder)
    senders["Web ページ"] = (drop("files", opening_page), None)
    print("3 つとも受け取られました。約 2 分待ちます", flush=True)
    wait_until(lambda: len(web.fields("read")) == 3 and all_gone(), 250)


try:
    (drop_on_mail if options.mail else drop_originals if options.originals else drop_on_finder_and_web)()
    wrong = []
    print("| 受け取り先 | ファイル | 内容 | 使われた時点（秒） | 削除（秒） |\n|---|---|---|---|---|")
    for name, (sender, folder) in senders.items():
        used = {path: f"{seconds} {how}" for path, seconds, how in sender.fields("used")}
        gone = dict(sender.fields("gone"))
        copies = delivered(folder) if folder else {}
        expected = dict(sender.fields("sent"))
        arrived = copies if folder else {file for file, _, _ in web.fields("read")}
        for path in sorted(set(arrived) - set(expected)):
            wrong.append(f"{name} {path}")
            print(f"| {name} | {path} | 渡していないファイルが届いた | — | — |")
        for path, digest in expected.items():
            if not folder and "/" in path:
                continue  # The page reads files only.
            if folder:
                result = "届かない" if path not in copies else "一致" if copies[path] == digest else "不一致"
                failed = result != "一致"
            else:
                reads = [(delay, "一致" if got == digest else got) for file, delay, got in web.fields("read") if file == path]
                result = "、".join(f"{delay} 秒後 {text}" for delay, text in reads) or "届かない"
                # The second read of a file comes long after the first one.
                failed = not reads or reads[0][1] != "一致"
            if failed or not options.originals and path not in gone:
                wrong.append(f"{name} {path}")
            print(f"| {name} | {path} | {result} | {used.get(path, '—')} | {gone.get(path, '—')} |")
finally:
    for sender, _ in senders.values():
        if sender.close():
            print("送信側に一時ファイルが残りました")
    if web:
        web.close()
    if volume:
        subprocess.run(["hdiutil", "detach", "-quiet", "-force", volume], check=True)
if options.revision:
    raise SystemExit
if wrong:
    raise SystemExit("期待と異なる結果: " + ", ".join(wrong))
print("PASS")
