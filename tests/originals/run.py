#!/usr/bin/python3
"""Put originals on the shelf, take their volume away or swap them, and compare what arrives with the originals."""
from contextlib import contextmanager
from pathlib import Path
import argparse
import io
import json
import os
import plistlib
import select
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.dont_write_bytecode = True
from webdav import Server  # noqa: E402

TARGET = ["-O", "-target", os.uname().machine + "-apple-macos26.0", "--"]
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SLOW = 1000  # ms. Longer than this and the shelf feels stuck.
failures = []
notes = []


def note(text):
    notes.append(text)
    print("  " + text, flush=True)


def check(condition, text):
    print(("  ok    " if condition else "  FAIL  ") + text, flush=True)
    if not condition:
        failures.append(text)


def run(*command, **options):
    return subprocess.run([str(part) for part in command], check=True, stdout=subprocess.PIPE, text=True, **options).stdout


class Process:
    """A command line program that answers each line with a line of JSON."""

    def __init__(self, binary):
        self.process = subprocess.Popen([str(binary)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def send(self, *words):
        self.process.stdin.write("\t".join(map(str, words)) + "\n")
        self.process.stdin.flush()

    def answer(self, limit):
        if not select.select([self.process.stdout], [], [], limit)[0]:
            return None
        line = self.process.stdout.readline()
        if not line:
            raise SystemExit(f"{self.process.args[0]} が終了しました（{self.process.wait()}）")
        return json.loads(line)

    def __call__(self, *words, limit=10):
        self.send(*words)
        reply = self.answer(limit)
        if reply is None:
            raise TimeoutError(" ".join(map(str, words)))
        return reply

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()


class Trial:
    """One sandboxed shelf, the apps it exchanges files with, and a folder for what arrives."""

    def __init__(self, work, built):
        self.work = Path(tempfile.mkdtemp(dir=work))
        probe, peer, reader, bundle_id = built
        self.shelf, self.peer, self.reader = Process(probe), Process(peer), Process(reader)
        self.board = bundle_id + ".in"
        self.outgoing = bundle_id + ".out"
        self.opened = bundle_id + ".Opener"
        self.archive = Path(self.shelf("home", limit=30)["home"]) / "last.zip"

    def __enter__(self):
        return self

    def __exit__(self, *_):
        for board in (self.board, self.outgoing, self.opened):
            self.peer.send("release", board)
        for process in (self.shelf, self.peer, self.reader):
            process.close()

    def offer(self, *paths):
        self.peer("offer", self.board, *paths)

    def put(self, *paths):
        self.offer(*paths)
        return self.shelf("drop", self.board, limit=200)

    def begin(self, *drag):
        """Start a drag of all cards, or of one. False if the shelf refuses."""
        return bool(self.shelf(*(drag or ("dragall",)), limit=200).get("title"))

    def receive(self):
        """Copy what the drag offers, and return the names and contents that reached the folder.

        A destination in the sandbox reads it too. It may get less, but nothing else. `boxed` is what it got.
        """
        folder = Path(tempfile.mkdtemp(dir=self.work))
        self.peer("copy", self.outgoing, folder, limit=200)
        arrived = {path.name: path.read_bytes() for path in folder.iterdir()}
        self.boxed = set(self.reader("read", self.outgoing, limit=200).values())
        texts = {f"{name}={data.decode(errors='replace')}" for name, data in arrived.items()}
        extra = {text for text in self.boxed - texts if not text.endswith("=unreadable")}
        check(not extra, f"Sandbox 内の受け手だけに渡ったものがない {extra or ''}")
        return arrived

    def end(self, operation="copy"):
        return self.shelf("end", operation, limit=200)

    def take(self, *drag):
        """Drag, copy, and end the drag. Return the arrived files, or None if no drag began."""
        if not self.begin(*drag):
            return None
        arrived = self.receive()
        self.end()
        return arrived

    def zip(self, change=lambda: None):
        """Select every card, press the ZIP button and run `change` before the files are read. Return the contents or the reason."""
        self.archive.unlink(missing_ok=True)
        count = len(self.shelf("state")["cards"])
        for index in range(count):
            self.shelf("click" if index == 0 else "add", index)
        self.shelf("gate", "closed")
        self.shelf("press", "ZIP にまとめる", limit=200)
        change()
        self.shelf("gate", "open")
        state = self.settle(lambda reply: not any("まとめています" in text for text in reply["pane"]))
        if any("Okineko.zip" in text for text in state["pane"]):
            with zipfile.ZipFile(self.archive) as archive:
                return {name: archive.read(name) for name in archive.namelist()}
        return " ".join(state["pane"])

    def settle(self, ready, limit=20):
        """Wait until the shelf shows what `ready` asks for, without touching it."""
        deadline = time.monotonic() + limit
        while True:
            reply = self.shelf("state", limit=200)
            if ready(reply) or time.monotonic() > deadline:
                return reply
            time.sleep(0.05)

    def stack(self):
        """The main thread's frames, to tell which call it is waiting in."""
        report = run("sample", self.shelf.process.pid, "1", stderr=subprocess.DEVNULL)
        main = report.split("Call graph:")[1].split("Thread_")[1].splitlines()[1:]
        return [line.split("  (in ")[0].split(maxsplit=3)[-1] for line in main if " (in " in line]


def problem(reply, index):
    """The words on a card that cannot be used, or None."""
    if index >= len(reply["cards"]):
        return "カードがない"
    card = reply["cards"][index]
    return None if card["available"] else card["labels"][-1]


def build(work, ref):
    """Compile the shelf of `ref`, or of the working tree, with the probe into a sandboxed app, and the apps around it."""
    source = ROOT
    if ref:
        source = work / "source"
        archive = subprocess.run(["git", "archive", ref, "Shelf"], cwd=ROOT, check=True, stdout=subprocess.PIPE).stdout
        tarfile.open(fileobj=io.BytesIO(archive)).extractall(source)
    bundle_id = "dev.keimvm.OriginalsTrial." + uuid.uuid4().hex
    binary = bundle(work, "Originals", bundle_id, LSUIElement=True, OpenedType=file_type(bundle_id))
    reader, peer = bundle(work, "Reader", bundle_id + ".Reader", LSUIElement=True), work / "peer"
    compile_program("probe", binary, "--comparison", source / "Shelf", *TARGET, HERE / "Probe.swift")
    compile_program("peer", peer, *TARGET, HERE / "Peer.swift")
    shutil.copy(peer, reader)
    sign(binary)
    sign(reader)
    return binary, peer, reader, bundle_id


def bundle(folder, name, bundle_id, **info):
    contents = folder / f"{name}.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=bundle_id, CFBundleExecutable=name, CFBundlePackageType="APPL", **info)))
    return contents / "MacOS" / name


def compile_program(name, output, *inputs):
    folder = HERE / "build" / name
    folder.mkdir(parents=True, exist_ok=True)
    run(ROOT / "scripts/build-check.sh", output, HERE / "run.py", *inputs, cwd=folder)


def sign(binary):
    app = binary.parents[2]
    run("codesign", "--force", "--sign", "-", "--entitlements", ROOT / "tests/Local.entitlements", app, stderr=subprocess.DEVNULL)
    run("codesign", "--verify", "--strict", app)


def file_type(bundle_id):
    """An extension that no other app opens."""
    return "okn" + bundle_id[-8:]


@contextmanager
def opener(bundle_id):
    """Have macOS start Opener for the files of this run."""
    # It starts no app in a temporary folder for a file.
    folder = HERE / "build" / bundle_id
    app = folder / "Opener.app"
    try:
        # In the background, it leaves the keyboard alone.
        binary = bundle(folder, "Opener", bundle_id + ".Opener", LSBackgroundOnly=True, CFBundleDocumentTypes=[dict(
            CFBundleTypeName="Trial", CFBundleTypeRole="Viewer", LSHandlerRank="Owner", CFBundleTypeExtensions=[file_type(bundle_id)])])
        compile_program("opener", binary, *TARGET, HERE / "Opener.swift")
        sign(binary)
        run(LSREGISTER, "-f", app)
        yield
    finally:
        subprocess.run([LSREGISTER, "-u", app], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        shutil.rmtree(folder, ignore_errors=True)


# Volumes. A disk image is an external disk to macOS, but pulling a cable is not the same as detaching it.

def make_image(work, name, volume, file_system):
    image = work / (name + ".dmg")
    run("hdiutil", "create", "-quiet", "-size", "64m", "-fs", file_system, "-volname", volume, image)
    return image


def attach(image):
    out = run("hdiutil", "attach", "-nobrowse", "-plist", image, stderr=subprocess.DEVNULL)
    return next(Path(e["mount-point"]) for e in plistlib.loads(out.encode())["system-entities"] if "mount-point" in e)


def detach(volume, force=False):
    run("hdiutil", "detach", "-quiet", *(["-force"] if force else []), volume)


def eject_all(work):
    for line in run("mount").splitlines():
        point = line.split(" on ", 1)[1].rsplit(" (", 1)[0]
        if point.startswith("/Volumes/OKN") or point.startswith(str(work)):
            subprocess.run(["umount", "-f", point], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


# Trials

def swaps(work, built):
    """Move, delete, trash, replace and save an original before, while and after it is dragged, alone, with another and as a ZIP."""
    folder = work / "local"
    trash = folder / ".Trash"
    a, moved, kept = folder / "a.txt", folder / "moved.txt", folder / "kept.txt"

    def other():
        a.write_text("OTHER")

    original, edited = b"ORIGINAL", b"EDITED"
    # What to do, what arrives if it was done before the drag and during it, and what the card then says.
    changes = {
        "改名": (lambda t: a.rename(moved), {"moved.txt": original}, {"moved.txt": original}, None),
        # In the sandbox the shelf can find the moved original here, but not read it.
        "改名し、元の名前で別ファイルを作る": (lambda t: (a.rename(moved), other()), {}, {"moved.txt": original}, "読み取れません"),
        "削除": (lambda t: a.unlink(), {}, {}, "見つかりません"),
        "削除し、同じ名前で別ファイルを作る": (lambda t: (a.unlink(), other()), {}, {}, "置き直しが必要"),
        "ゴミ箱に移す": (lambda t: a.rename(trash / "a.txt"), {}, {"a.txt": original}, "ゴミ箱の中"),
        "ゴミ箱に移し、同じ名前で別ファイルを作る": (lambda t: (a.rename(trash / "a.txt"), other()), {}, {"a.txt": original}, "ゴミ箱の中"),
        "同じファイルに上書き": (lambda t: a.write_text("EDITED"), {"a.txt": edited}, {"a.txt": edited}, None),
        "通知せず、新しいファイルに置き換えて保存": (lambda t: t.peer("save", a, "EDITED", "untold"), {}, {}, "置き直しが必要"),
        "通知し、新しいファイルに置き換えて保存": (lambda t: t.peer("save", a, "EDITED", "told"), {"a.txt": edited}, {}, None),
    }
    for name, (change, before, during, words) in changes.items():
        told = name.startswith("通知し")

        def act(t):
            change(t)
            # macOS tells the shelf about half a second after the save.
            time.sleep(1 if told else 0)

        for when, want in (("前", before), ("操作中", during), ("後", {"a.txt": original})):
            for method in ("個別", "一括", "ZIP"):
                if method == "ZIP" and when == "後":
                    continue
                shutil.rmtree(folder, ignore_errors=True)
                trash.mkdir(parents=True)
                a.write_text("ORIGINAL")
                kept.write_text("KEPT")
                label = f"{name}・{when}・{method}"
                everything = {**want, "kept.txt": b"KEPT"}
                with Trial(work, built) as t:
                    t.put(a, kept)
                    if told:
                        # Only a document opened from the shelf is watched for saves.
                        t.shelf("click", 0)
                        t.shelf("open", 0)
                    if when == "前":
                        act(t)
                    if method == "ZIP":
                        got = t.zip(lambda: act(t) if when == "操作中" else None)
                        # A ZIP takes everything or nothing.
                        check(isinstance(got, str) or got == everything, f"{label}: {got}")
                        continue
                    begun = t.begin("drag", 0) if method == "個別" else t.begin()
                    if when == "操作中":
                        act(t)
                    got = t.receive() if begun else {}
                    if when == "後":
                        check("a.txt=ORIGINAL" in t.boxed, f"{label}: Sandbox 内の受け手も読める")
                        act(t)
                    reply = t.end()
                    check(got == (want if method == "個別" else everything), f"{label}: 届いたもの {got}")
                    left = len(reply["cards"])
                    # What may not have arrived stays.
                    stays = words is not None or told and when != "前"
                    check(left == stays + (method == "個別"), f"{label}: 残った項目 {[card['name'] for card in reply['cards']]}")
                    if stays:
                        check(problem(reply, 0) == words, f"{label}: 表示 {problem(reply, 0)}")
                    if words == "ゴミ箱の中":
                        a.unlink(missing_ok=True)
                        (trash / "a.txt").rename(a)
                        t.shelf("hover")
                        check(t.take("drag", 0) == {"a.txt": original}, f"{label}: 元に戻すと渡せる")
                    elif words == "置き直しが必要":
                        t.put(a)
                        check(t.take("drag", left) == {"a.txt": a.read_bytes()}, f"{label}: 置き直すと渡せる")
                    elif words == "読み取れません":
                        reply = t.put(moved)
                        check(len(reply["cards"]) == left and t.take("drag", 0) == {"moved.txt": original},
                              f"{label}: 置き直すと同じカードから渡せる")


def disks(work, built):
    """Detach a disk, attach another with the same name and file, and attach the first again."""
    kept = work / "kept.txt"
    kept.write_text("KEPT")
    for file_system in ("APFS", "HFS+", "ExFAT", "MS-DOS FAT32"):
        name = "OKN" + "".join(filter(str.isalpha, file_system)).upper()[:6]
        images = []
        for content in ("ORIGINAL", "OTHER"):
            image = make_image(work, f"{name}-{content}", name, file_system)
            volume = attach(image)
            (volume / "a.txt").write_text(content)
            detach(volume)
            images.append(image)
        volume = attach(images[0])
        with Trial(work, built) as t:
            t.put(volume / "a.txt", kept)
            check(t.receive() == {"a.txt": b"ORIGINAL", "kept.txt": b"KEPT"} if t.begin() else False, f"{file_system}: 接続中は両方を渡せる")
            t.end("cancel")
            detach(volume)
            hover = t.shelf("hover")
            reply = t.settle(lambda state: problem(state, 0) == "接続待ち")
            check(problem(reply, 0) == "接続待ち" and problem(reply, 1) is None, f"{file_system}: 外すと {problem(reply, 0)}（進入 {hover['ms']:.0f} ms）")
            check(t.receive() == {"kept.txt": b"KEPT"} if t.begin() else False, f"{file_system}: 外した後も手元の項目は渡せる")
            t.end("cancel")
            attach(images[1])
            t.shelf("hover")
            # The old card already says disconnected. Check it after the drag has asked about this disk.
            begun = t.begin("drag", 0)
            reply = t.shelf("state")
            check(problem(reply, 0) == "接続待ち", f"{file_system}: 同名の別ディスクをつなぐと {problem(reply, 0)}")
            check(not begun, f"{file_system}: 別ディスクの同名ファイルを渡さない")
            detach(volume)
            attach(images[0])
            t.shelf("hover")
            reply = t.settle(lambda state: problem(state, 0) is None)
            check(problem(reply, 0) is None, f"{file_system}: 元のディスクをつなぎ直すと {problem(reply, 0) or '使える'}")
            begun = t.begin()
            detach(volume, force=True)
            got = t.receive() if begun else None
            reply = t.end()
            check(got == {"kept.txt": b"KEPT"} and len(reply["cards"]) == 1, f"{file_system}: ドラッグ中に強制的に外すと届くもの {got}")
            attach(images[1])
            begun = t.begin("drag", 0)
            check(not begun, f"{file_system}: その後に別ディスクをつないでも渡さない")
            detach(volume)
            attach(images[0])
            t.put(kept)
            got = t.zip(lambda: detach(volume, force=True))
            check(isinstance(got, str), f"{file_system}: ZIP の作成中に外すと {got}")
            attach(images[0])
            t.shelf("hover")
            got = t.zip()
            check(got == {"a.txt": b"ORIGINAL", "kept.txt": b"KEPT"}, f"{file_system}: つなぎ直した後の ZIP {got}")
        detach(volume)


def make_many(folder, count):
    """Files that contain their name. For macOS their number does not count, but the length of the paths, here about 200."""
    folder.mkdir()
    width = 195 - len(str(folder))
    files = [folder / (f"{index:04}-".ljust(width, "x") + ".txt") for index in range(count)]
    for file in files:
        file.write_text(file.name)
    return files


def names(files):
    return [file.name for file in files]


def everything(reply):
    return all(card["available"] for card in reply["cards"])


def answered(reply):
    """Whether the shelf has looked at every original, whatever it found."""
    return all(card["problem"] != "応答待ち" for card in reply["cards"])


def many(work, built):
    """Put, empty, move, hand out and undo more originals than macOS lets one process have access to at a time."""
    def usable(reply):
        return [card["name"] for card in reply["cards"] if card["available"]]

    def place(t, files):
        """Put the files on the shelf. Return how many cards there are, and how many originals can be read."""
        t.put(*files)
        return len(t.settle(answered)["cards"]), sum(map(bool, t.shelf("contents")["contents"]))

    def begin(t):
        """Drag every card. The shelf refuses while it is still looking at the originals, as after a drop."""
        tries = []
        t.settle(lambda _: tries.append(t.begin()) or tries[-1])
        return tries[-1]

    def deliver(t, files, text, begun=None):
        """Hand out every card, and compare the names and contents that both destinations got with the originals."""
        if begun is None:
            begun = begin(t)
        got = t.receive() if begun else {}
        boxed = t.boxed if begun else set()
        check(got == {file.name: file.name.encode() for file in files}, f"{text}: {len(got)} 件が届く")
        check(boxed == {f"{name}={name}" for name in names(files)},
              f"{text}: Sandbox 内の受け手は {len([one for one in boxed if not one.endswith('=unreadable')])} 件を読める")
        return t.end()["cards"]

    def move(t, files, name):
        """Rename the folder they are in, and wait until the shelf has found them all."""
        files[0].parent.rename(work / name)
        t.shelf("hover", limit=200)
        t.settle(lambda reply: all(card["folder"] == name for card in reply["cards"]))

    files = make_many(work / "rounds", 6000)
    with Trial(work, built) as t:
        read = []
        for start in range(0, len(files), 200):
            read.append(place(t, files[start:start + 200]))
            t.shelf("clear")
        check(read == [(200, 200)] * 30, f"200 件を置いて空にする操作を 30 回: 置けた件数と読めた件数 {sorted(set(read))}")

    # The shelf finds a few duplicates before it adds them, and many only later.
    for count, rounds in ((50, 40), (900, 3)):
        with Trial(work, built) as t:
            read, left = [], []
            for number in range(rounds):
                files = make_many(work / f"again-{count}-{number}", count)
                read.append(place(t, files))
                t.put(*files)
                if number == rounds - 1:
                    left = deliver(t, files, f"{count} 件を 2 度ずつ置いて渡す")
                else:
                    begin(t)
                    t.end()
            check(read == [(count, count)] * rounds and not left,
                  f"{count} 件を 2 度ずつ置いて渡す操作を {rounds} 回: 置けた件数と読めた件数 {sorted(set(read))}")

    files = make_many(work / "moved", 1000)
    with Trial(work, built) as t:
        t.put(*files)
        reply = t.settle(everything)
        check(usable(reply) == names(files), f"1,000 件を置く: 使える {len(usable(reply))} 件")
        move(t, files, "moved-elsewhere")
        read = t.shelf("contents")["contents"]
        check(read == names(files), f"原本をすべて移動する: 読めた {sum(map(bool, read))} 件")
        t.shelf("clear")
        t.shelf("undo", limit=200)
        t.settle(everything)
        read = t.shelf("contents")["contents"]
        check(read == names(files), f"外して元に戻す: 読めた {sum(map(bool, read))} 件")
        begun = begin(t)
        left = len(t.end()["cards"])
        # The shelf has let go of the originals before anyone reads the drag.
        check(left == 0, f"渡すと残るのは {left} 件")
        deliver(t, files, "渡して外れた後に受け取り先が読む", begun)
        # Renaming a folder above the originals is what macOS may go on counting.
        for number in (2, 3):
            files = make_many(work / f"moved{number}", 1000)
            t.put(*files)
            reply = t.settle(everything)
            check(usable(reply) == names(files), f"続けて別の 1,000 件を置く: 使える {len(usable(reply))} 件")
            move(t, files, f"moved{number}-elsewhere")
            deliver(t, files, "移動して渡す")

    files = make_many(work / "limit", 2000)
    with Trial(work, built) as t:
        t.put(*files)
        reply = t.settle(answered)
        fits = usable(reply)
        rest = [file for file in files if file.name not in set(fits)]
        shown = {card["problem"] for card in reply["cards"] if not card["available"]}
        note(f"2,000 件を一度に置く: 使える {len(fits)} 件")
        check(len(reply["cards"]) == 2000 and shown == {"読み取れません"}, f"使えない {len(rest)} 件は {shown} と表示して残る")
        t.put(*files)
        begin(t)
        t.end("cancel")
        reply = t.shelf("state")
        read = [name for name in t.shelf("contents")["contents"] if name]
        check(len(reply["cards"]) == 2000 and usable(reply) == fits == read, f"同じ 2,000 件をもう一度置く: 先に使えた {len(read)} 件を読める")
        left = deliver(t, [file for file in files if file.name in set(fits)], "使える分を渡す")
        check([card["name"] for card in left] == names(rest), f"渡すと使えない {len(left)} 件だけが残る")
        t.put(*rest)
        reply = t.settle(everything)
        check(usable(reply) == names(rest), f"残りを置き直すと、同じカードで {len(usable(reply))} 件を使える")
        move(t, rest, "limit-elsewhere")
        deliver(t, rest, "その後に原本を移動して渡す")


def drags(work, built, by_hand):
    """Drop more originals in a row than fit at a time, with drags that macOS carries."""
    count = 700
    with Trial(work, built) as t:
        point = t.shelf("place")["point"]
        time.sleep(1)
        for number in (1, 2, 3):
            files = make_many(work / f"{number} 回目", count)
            if by_hand:
                run("open", files[0].parent)
                print(f"  {number} 回目: 開いた Finder のウインドウで ⌘A を押し、{count} 件をシェルフにドラッグしてください", flush=True)
            else:
                check(t.peer("drag", *point, *files, limit=30)["operation"] == "1", f"{number} 回目のドラッグ: コピーとして受け取った")
            reply = t.settle(lambda reply: len(reply["cards"]) == count and everything(reply), limit=300 if by_hand else 20)
            read = sorted(t.shelf("contents")["contents"])
            check(read == names(files), f"{number} 回目のドラッグ: {len(reply['cards'])} 件を置き、{sum(map(bool, read))} 件を読めた")
            t.shelf("clear")


@contextmanager
def server(work, files, writable=False):
    """A WebDAV server and a way to mount it."""
    root = Path(tempfile.mkdtemp(dir=work))
    for name, content in files.items():
        (root / name).write_bytes(content)
    dav = Server(root, writable=writable)
    point = Path(tempfile.mkdtemp(dir=work))

    def mount():
        run("mount_webdav", "-S", "-v", "OKNDAV", f"http://127.0.0.1:{dav.server_port}/", point)

    mount()
    try:
        yield dav, point, mount
    finally:
        dav.delay = 0
        dav.flowing.set()
        subprocess.run(["umount", "-f", point], stderr=subprocess.DEVNULL)
        dav.shutdown()


def stalled(t, dav, *words):
    """Send a command while the server does not answer. Let the server go on if the shelf is stuck with it."""
    t.shelf.send(*words)
    reply = t.shelf.answer(8)
    if reply is None:
        note("止まっている処理 " + " ← ".join(frame.split("(")[0] for frame in reversed(t.stack()[-6:])))
        dav.flowing.set()
        reply = t.shelf.answer(200)
        dav.flowing.clear()
    reply["worst"] = max(reply["ms"], reply["between"])
    return reply


def network(work, built):
    """Slow down, stall, cut off and reconnect a server while other cards are used."""
    picture = (ROOT / "Shelf/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128.png").read_bytes()
    local = work / "near"
    local.mkdir()
    (local / "kept.txt").write_text("KEPT")
    (local / "kept.html").write_text("<p>KEPT</p>")
    (local / "kept.png").write_bytes(picture)
    files = {"a.txt": b"ORIGINAL", "a.html": b"<p>ORIGINAL</p>", "a.png": picture}

    for delay in (0.1, 0.4, 1.5):
        with server(work, files) as (dav, point, _), Trial(work, built) as t:
            dav.delay = delay
            reply = t.put(point / "a.txt", local / "kept.txt")
            took = reply["ms"]
            start = time.monotonic()
            first = problem(reply, 0) or "使える"
            reply = t.settle(lambda reply: problem(reply, 0) is None)
            note(f"応答 {delay} 秒: 追加 {took:.0f} ms・直後は {first}・{time.monotonic() - start:.1f} 秒後に {problem(reply, 0) or '使える'}")
            check(problem(reply, 0) is None and took < SLOW, f"応答 {delay} 秒: 遅れて使えるようになる")
            hover = t.shelf("hover", limit=200)
            check(max(hover["ms"], reply["between"]) < SLOW, f"応答 {delay} 秒: ポインタを重ねても {hover['ms']:.0f} ms")
            begun = t.begin("drag", 0)
            if not begun:
                note(f"応答 {delay} 秒: 直後のドラッグは始まらない（{problem(t.shelf('state'), 0)}）")
                t.settle(lambda reply: problem(reply, 0) is None)
                begun = t.begin("drag", 0)
            check(begun and t.receive() == {"a.txt": b"ORIGINAL"}, f"応答 {delay} 秒: 渡した内容が一致する")

    for name in ("a.txt", "a.png"):
        with server(work, files) as (dav, point, _), Trial(work, built) as t:
            t.put(local / "kept.txt")
            t.offer(point / name, local / "kept.png")
            dav.flowing.clear()
            reply = stalled(t, dav, "drop", t.board)
            # macOS can still know the file from the other app's look at it.
            check(reply["worst"] < SLOW, f"無応答のサーバーから {name} を追加: {reply['worst']:.0f} ms・{problem(reply, 1) or '使える'}")
            reply = t.settle(lambda reply: reply["cards"][2]["thumbnail"], limit=3)
            check(reply["cards"][2]["thumbnail"], f"無応答のサーバーから {name} を追加: 手元の画像のプレビューが出る")
            reply = stalled(t, dav, "hover")
            check(reply["worst"] < SLOW, f"無応答のサーバーから {name} を追加: hover {reply['worst']:.0f} ms・{problem(reply, 1) or '使える'}")
            start = time.monotonic()
            reply = t.settle(lambda reply: problem(reply, 1) == "応答待ち", limit=3)
            check(problem(reply, 1) == "応答待ち", f"そのままにすると {time.monotonic() - start:.1f} 秒後に {problem(reply, 1)}")
            for words in (("hover",), ("drag", 0), ("drag", 1), ("menu", 1), ("quicklook", 1), ("quicklook", 0), ("quicklook", 0)):
                reply = stalled(t, dav, *words)
                check(reply["worst"] < SLOW, f"無応答のサーバーから {name} を追加: {' '.join(map(str, words))} {reply['worst']:.0f} ms")
                if words == ("drag", 0):
                    check(bool(reply.get("title")) and t.receive() == {"kept.txt": b"KEPT"}, "その間も手元の項目を渡せる")
                    t.end("cancel")
                if words == ("drag", 1):
                    check(not reply.get("title"), "応答がない項目のドラッグは始めない")
            start = time.monotonic()
            dav.flowing.set()
            reply = t.settle(lambda reply: problem(reply, 1) is None, limit=30)
            check(problem(reply, 1) is None, f"再開すると {time.monotonic() - start:.1f} 秒後に {problem(reply, 1) or '使える'}")
            check(t.take("drag", 1) == {name: files[name]}, "再開後に渡した内容が一致する")

    with server(work, files) as (dav, point, mount), Trial(work, built) as t:
        t.put(point / "a.txt", point / "a.html", local / "kept.html", local / "kept.txt")
        dav.flowing.clear()
        for index in (1, 2):
            t.shelf("click" if index == 1 else "add", index)
        reply = stalled(t, dav, "press", "テキストにする")
        t.settle(lambda state: any("テキストにしました" in s for s in state["pane"]))
        stalled(t, dav, "press", "Markdown")
        check(reply["worst"] < 2 * SLOW, f"無応答のまま Markdown にまとめる: {reply['worst']:.0f} ms・{[text for text in reply['pane'] if '除外' in text]}")
        stalled(t, dav, "press", "キャンセル")
        reply = stalled(t, dav, "press", "ZIP")
        check(reply["worst"] < 2 * SLOW, f"無応答のまま ZIP にまとめる: {reply['worst']:.0f} ms")
        reply = stalled(t, dav, "press", "キャンセル")
        reply = stalled(t, dav, "drag", 3)
        check(reply["worst"] < SLOW and bool(reply.get("title")), f"その間の手元の項目のドラッグ: {reply['worst']:.0f} ms")
        t.end("cancel")
        dav.flowing.set()
        t.settle(lambda reply: problem(reply, 0) is None and problem(reply, 1) is None, limit=30)
        run("umount", "-f", point)
        hover = t.shelf("hover", limit=200)
        reply = t.settle(lambda state: problem(state, 0) == "接続待ち")
        check(problem(reply, 0) == "接続待ち" and problem(reply, 3) is None, f"切断すると {problem(reply, 0)}（進入 {hover['ms']:.0f} ms）")
        mount()
        t.shelf("hover", limit=200)
        reply = t.settle(lambda state: problem(state, 0) != "接続待ち")
        note(f"つなぎ直すと {problem(reply, 0) or '使える'}")
        check(t.begin("drag", 0) == (problem(reply, 0) is None), "同じ原本と確かめられなければ渡さない")
        t.end("cancel")
        t.shelf("clear")
        t.put(point / "a.txt")
        check(t.take("drag", 0) == {"a.txt": b"ORIGINAL"}, "置き直すと渡せる")

    with opener(built[3]):
        opening(work, built, local / "kept.txt")


def opening(work, built, kept):
    """Open the original with a real app while the server is slow or stalled, and save it."""
    def waits(reply):
        return any("サーバーの応答を待っています" in text for text in reply["pane"])

    name = "a." + file_type(built[3])
    for delay in (1.5, None):
        label = f"応答 {delay} 秒" if delay else "無応答"
        with server(work, {name: b"ORIGINAL"}) as (dav, point, _), Trial(work, built) as t:
            t.put(point / name, kept)
            t.settle(lambda reply: problem(reply, 0) is None)
            t.shelf("click", 0)
            if delay:
                dav.delay = delay
            else:
                dav.flowing.clear()
            reply = stalled(t, dav, "open", 0)
            check(reply["opened"] == [str(point / name)] and reply["worst"] < SLOW, f"{label}: 開く {reply['ms']:.0f} ms")
            start, worst = time.monotonic(), 0
            while True:
                reply = t.shelf("state", limit=200)
                worst = max(worst, reply["ms"], reply["between"])
                if waits(reply) or time.monotonic() - start > 3:
                    break
                time.sleep(0.05)
            check(waits(reply), f"{label}: {time.monotonic() - start:.1f} 秒後に応答を待っていると出る")
            reply = stalled(t, dav, "drag", 1)
            check(bool(reply.get("title")) and t.receive() == {"kept.txt": b"KEPT"}, f"{label}: 待つ間も手元の項目を渡せる（{reply['worst']:.0f} ms）")
            t.end("cancel")
            worst = max(worst, reply["worst"])
            # The drag has taken the notice away. It comes back, and has to go once the file is open.
            reply = stalled(t, dav, "open", 0)
            check(reply["opened"] == [] and waits(reply), f"{label}: もう一度開こうとしても、待っていると出るだけで開かない（{reply['worst']:.0f} ms）")
            check(reply["following"] == 0, f"{label}: 開くまでは保存に追従しない")
            worst = max(worst, reply["worst"])
            dav.flowing.set()
            start = time.monotonic()
            while True:
                reply = t.shelf("state", limit=200)
                worst = max(worst, reply["ms"], reply["between"])
                if reply["read"] or time.monotonic() - start > 60:
                    break
                time.sleep(0.05)
            check(reply["read"] == "ORIGINAL", f"{label}: アプリに届いた内容が一致する {reply['read']}")
            reply = t.settle(lambda reply: not waits(reply) and reply["following"], limit=5)
            check(not waits(reply) and reply["following"] == 1, f"{label}: 開いたら案内が消え、保存に追従する")
            check(worst < SLOW, f"{label}: 開き終わるまでのメインスレッドの停止は最長 {worst:.0f} ms")

    for how, words in (("into", None), ("told", "置き直しが必要")):
        label = "同じファイルに保存" if how == "into" else "新しいファイルに置き換えて保存"
        with server(work, {name: b"ORIGINAL"}, writable=True) as (dav, point, _), Trial(work, built) as t:
            t.put(point / name)
            t.settle(lambda reply: problem(reply, 0) is None)
            t.shelf("click", 0)
            t.shelf("open", 0, limit=200)
            reply = t.settle(lambda reply: reply["read"] and reply["following"], limit=60)
            check(reply["read"] == "ORIGINAL" and reply["following"] == 1, f"{label}: 開いた原本の保存に追従している")
            dav.delay = 1.5
            t.peer.send("save", point / name, "EDITED", how)
            saved, worst, start = None, 0, time.monotonic()
            until = start + 200
            while time.monotonic() < until:
                reply = t.shelf("state", limit=200)
                worst = max(worst, reply["ms"], reply["between"])
                if saved is None and (saved := t.peer.answer(0.05)) is not None:
                    took = time.monotonic() - start
                    # macOS tells the shelf about half a second after the save, and the shelf then asks the server.
                    until = time.monotonic() + 8
                time.sleep(0.05)
            check(saved == {}, f"{label}: " + ("保存が終わらない" if saved is None else f"{took:.1f} 秒で保存できた {saved or ''}"))
            check(worst < SLOW, f"{label}: メインスレッドの停止は最長 {worst:.0f} ms")
            dav.delay = 0
            t.shelf("hover", limit=200)
            start = time.monotonic()
            # The shelf stops following once it has seen that another document is there.
            reply = t.settle(lambda reply: problem(reply, 0) == words and reply["following"] == (words is None))
            check(problem(reply, 0) == words and reply["following"] == (words is None),
                  f"{label}: 表示 {problem(reply, 0) or '使える'}・{time.monotonic() - start:.1f} 秒後に追従 {reply['following']} 件")
            if words is None:
                check(t.take("drag", 0) == {name: b"EDITED"}, f"{label}: 同じカードから保存後の内容を渡せる")


def cloud(work, built, folder):
    """Use files that iCloud Drive has uploaded and removed from this Mac. `folder` is made for this trial."""
    picture = (ROOT / "Shelf/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128.png").read_bytes()
    files = {"a.png": picture, "a.txt": b"ORIGINAL", "a.html": b"<p>ORIGINAL</p>"}
    folder.mkdir()
    try:
        for name, content in files.items():
            (folder / name).write_bytes(content)

        def evicted(name):
            return bool(os.stat(folder / name).st_flags & 0x40000000)

        def evict(name, limit=120):
            """False until iCloud has the file."""
            deadline = time.monotonic() + limit
            while not evicted(name) and time.monotonic() < deadline:
                subprocess.run(["brctl", "evict", str(folder / name)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                time.sleep(1)
            return evicted(name)

        with Trial(work, built) as t:
            reply = t.put(folder / "a.txt")
            check(problem(reply, 0) is None and t.take("drag", 0) == {"a.txt": b"ORIGINAL"}, "アップロード中の項目を渡せる")
        for name in files:
            if not evict(name):
                raise SystemExit(f"iCloud に {name} をアップロードできませんでした")
        with Trial(work, built) as t:
            reply = t.put(*(folder / name for name in files))
            t.shelf("hover")
            time.sleep(3)
            reply = t.shelf("state")
            check(all(card["available"] for card in reply["cards"]) and all(map(evicted, files)),
                  f"未取得のまま表示し、ダウンロードを始めない（{reply['between']:.0f} ms）")
            os.rename(folder / "a.txt", folder / "renamed.txt")
            start = time.monotonic()
            got = t.take("drag", 1)
            check(got == {"renamed.txt": b"ORIGINAL"}, f"未取得のまま改名しても原本を渡す（受け手の取得を含め {time.monotonic() - start:.1f} 秒）{got}")
            t.shelf("click", 0)
            t.shelf("add", 1)
            reply = t.shelf("press", "テキストにする", limit=200)
            t.settle(lambda state: any("テキストにしました" in s for s in state["pane"]), limit=200)
            result = t.shelf("press", "Markdown")
            check(reply["ms"] < 2 * SLOW and result["found"] and any("テキストにしました" in text for text in result["pane"]), f"未取得の HTML を Markdown にまとめる: {reply['ms']:.0f} ms・{[text for text in reply['pane'] if '除外' in text or 'コピー可' in text]}")
            reply = t.shelf("press", "キャンセル")
            start = time.monotonic()
            got = t.zip()
            check(got == {name: files[name] for name in ("a.png", "a.html")}, f"未取得の項目を ZIP にまとめる（{time.monotonic() - start:.1f} 秒）{sorted(got) if isinstance(got, dict) else got}")
    finally:
        shutil.rmtree(folder)


def main():
    trials = {"swaps": swaps, "many": many, "disks": disks, "network": network}
    # Not without being asked, as the pointer moves.
    on_request = {"drags": lambda work, built: drags(work, built, options.by_hand)}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trials", nargs="*", help="、".join(trials) + "。指定しなければすべて。ポインタを動かす drags は、名前を付けたときだけ")
    parser.add_argument("--by-hand", action="store_true", help="drags で、自動のドラッグの代わりに Finder から手でドラッグする")
    parser.add_argument("--against", metavar="REF", help="作業中のソースの代わりに、この版のシェルフを調べる")
    parser.add_argument("--icloud", metavar="FOLDER", type=Path, help="iCloud Drive に作る新しいフォルダ。終了時に消す")
    options = parser.parse_args()
    unknown = set(options.trials) - set(trials) - set(on_request)
    if unknown:
        parser.error(f"{'、'.join(unknown)} はありません")
    if options.icloud and options.icloud.exists():
        parser.error(f"{options.icloud} はすでにあります")
    work = Path(tempfile.mkdtemp(prefix="originals.")).resolve()
    built = None
    try:
        built = build(work, options.against)
        for name in options.trials or ([] if options.icloud else trials):
            print(f"== {name}", flush=True)
            (trials | on_request)[name](work, built)
        if options.icloud:
            print("== icloud", flush=True)
            cloud(work, built, options.icloud)
    finally:
        eject_all(work)
        shutil.rmtree(work, ignore_errors=True)
        for suffix in ("", ".Reader", ".Opener") if built else ():
            # macOS keeps the container's own record of itself. The files in it can go.
            shutil.rmtree(Path.home() / "Library/Containers" / (built[3] + suffix) / "Data", ignore_errors=True)
    print(f"{len(failures)} 件が期待と異なりました" if failures else "すべて期待どおりでした")
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
