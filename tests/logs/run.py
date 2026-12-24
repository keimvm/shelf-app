#!/usr/bin/python3
"""Make a Release build of the product fail with names, texts and errors that can be told apart, and look for them in
what it logs. Never touches the pointer, the keyboard focus or the general pasteboard."""
from collections import Counter
from datetime import datetime
from pathlib import Path
import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid

os.chdir(Path(__file__).resolve().parents[2])
HERE = Path("tests/logs")
BUILD = Path("build/logs").resolve()
NAME = "OkinekoLogs"
BUNDLE_ID = "dev.keimvm.OkinekoLogs"
CONTAINER = Path.home() / "Library/Containers" / BUNDLE_ID / "Data"
SUBSYSTEM = "dev.keimvm.Shelf"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
POSITION = re.compile(r"\d\.(15625|28125)")  # The digits of Trial.coordinate.
TRANSPARENT = ("        hidesOnDeactivate = false\n", "        alphaValue = 0\n")
CHANGES = {
    "Shelf/App/AppDelegate.swift": [
        ("GlobalDragMonitor(sensitivity: { preferences.shakeSensitivity }", ", dragChangeCount: { Trial.dragChanges }"),
        ("        updater.controller.startUpdater()\n", "        Trial.start(shelf, dragMonitor)\n")],
    "Shelf/Shelf/ShelfPanel.swift": [TRANSPARENT],
    "Shelf/Shelf/CatPunchPanel.swift": [TRANSPARENT],
    "Shelf/Shelf/ShelfQuickLookPanel.swift": [TRANSPARENT],
}
# What the product logs, by step of Trial.swift. Without these lines, finding nothing in the log would mean nothing.
EXPECTED = [
    ("起動", "info", "Launched"),
    ("シェイク", "debug", "External drag began"),
    ("シェイク", "info", "Shake: standard"),
    ("シェイク", "debug", "External drag ended"),
    ("置く", "info", "Received 1: text"),
    ("置く", "info", "Received 1: webURL"),
    ("置く", "info", "Received 4: file,file,file,file"),
    ("取り出す", "info", "Drag out began 7: text,webURL,file,file,file,file,promise"),
    ("取り出す", "info", "Drag out ended with operation: 1"),
    ("クイックルック", "info", "Received 1: file"),
    ("提供元のエラー", "error", "Promised file failed: other 7 < other 8"),
    ("提供元の容量不足", "error", "Promised file failed: NSCocoaErrorDomain 640 < NSPOSIXErrorDomain 28"),
    ("テキストの容量不足", "error", "Could not write text: NSPOSIXErrorDomain 28"),
    ("ファイルが届かない", "error", "Promised file failed: NSCocoaErrorDomain 260"),
    ("受信先の外に届く", "error", "Promised file failed: NSCocoaErrorDomain 257"),
    ("所有を記録できない", "error", "Could not record promised file: NSPOSIXErrorDomain 13"),
    ("保存先に書けない", "error", "Could not write text: NSPOSIXErrorDomain 13"),
    ("保存先に書けない", "error", "Could not write webloc: NSPOSIXErrorDomain 13"),
    ("保存先に書けない", "error", "Could not create promise folder: NSCocoaErrorDomain 513 < NSPOSIXErrorDomain 13"),
    ("保存先を作れない", "error", "Could not write text: NSCocoaErrorDomain 516 < NSPOSIXErrorDomain 17"),
    ("結果と同じ名前がある", "error", "Could not write a result: NSPOSIXErrorDomain 17"),
    ("結果の渡し先に書けない", "error", "Could not write a result: NSPOSIXErrorDomain 13"),
    ("結果の容量不足", "error", "Could not write a result: NSPOSIXErrorDomain 28"),
    ("同時に起動する", "error", "Could not claim the shelf directory: NSPOSIXErrorDomain 35"),
    ("フォルダの代わりにファイルがある", "error", "Could not claim the shelf directory: NSCocoaErrorDomain 516 < NSPOSIXErrorDomain 17"),
]


def run(*command, **options):
    return subprocess.run(command, check=True, **options)


def output(*command):
    return run(*command, stdout=subprocess.PIPE, text=True).stdout.strip()


def build(ref):
    """Build the product, or that of `ref`, with Trial.swift added. It may also write to a mounted disk image."""
    source = BUILD / (output("git", "rev-parse", "--short", ref) if ref else "current")
    # xcodebuild takes up what it built before.
    for folder in ("Shelf", "Shelf.xcodeproj"):
        shutil.rmtree(source / folder, ignore_errors=True)
    source.mkdir(parents=True, exist_ok=True)
    if ref:
        with tempfile.TemporaryFile() as archive:
            run("git", "archive", ref, "Shelf", "Shelf.xcodeproj", stdout=archive)
            archive.seek(0)
            with tarfile.open(fileobj=archive) as tar:
                tar.extractall(source)
    else:
        for folder in ("Shelf", "Shelf.xcodeproj"):
            shutil.copytree(folder, source / folder)
    shutil.copy(HERE / "Trial.swift", source / "Shelf/App")
    receiver = Path("ShelfTests/DeferredPromiseReceiver.swift").read_text()
    (source / "Shelf/App/Receiver.swift").write_text(receiver.replace("@testable import Shelf\n", ""))
    for path, changes in CHANGES.items():
        text = (source / path).read_text()
        for anchor, added in changes:
            if text.count(anchor) != 1:
                raise SystemExit(f"{path} に検証用のコードを入れる箇所がありません: {anchor.strip()}")
            text = text.replace(anchor, anchor + added)
        (source / path).write_text(text)
    entitlements = source / "Shelf/Resources/Shelf.entitlements"
    rights = plistlib.loads(entitlements.read_bytes())
    rights["com.apple.security.temporary-exception.files.absolute-path.read-write"] = ["/Volumes/"]
    entitlements.write_bytes(plistlib.dumps(rights))
    run("xcodebuild", "-quiet", "-project", source / "Shelf.xcodeproj", "-scheme", "Shelf", "-configuration", "Release",
        "-destination", "platform=macOS,arch=" + os.uname().machine, "-derivedDataPath", source / "dd",
        "-clonedSourcePackagesDirPath", BUILD / "packages", "build", "ONLY_ACTIVE_ARCH=YES",
        "PRODUCT_BUNDLE_IDENTIFIER=" + BUNDLE_ID, "PRODUCT_NAME=" + NAME)
    app = source / f"dd/Build/Products/Release/{NAME}.app"
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != BUNDLE_ID:
        raise SystemExit("検証専用の Bundle ID になっていません。")
    return app, "Could not claim" in (source / "Shelf/App/AppDelegate.swift").read_text()


def hdiutil(action, *arguments):
    """A disk image can be busy for a moment after it is made or written to."""
    for _ in range(10):
        if not subprocess.run(["hdiutil", action, "-quiet", *arguments]).returncode:
            return
        time.sleep(1)
    raise SystemExit(f"hdiutil {action} が失敗しました: {arguments[-1]}")


def launch(app, revealing, **options):
    environment = dict(os.environ, **options.pop("environment", {}))
    if revealing:
        # The log then shows what it otherwise replaces with <private>.
        environment["OS_ACTIVITY_DT_MODE"] = "1"
    return subprocess.Popen([app / "Contents/MacOS" / NAME, "-shakeEnabled", "NO", "-newShelfHotKey", "{}",
                             "-SUEnableAutomaticChecks", "NO"], env=environment, text=True, stderr=subprocess.DEVNULL, **options)


def step(name, mark):
    time.sleep(1)
    run("/usr/bin/logger", "-t", NAME, f"{mark} step {name}")


def show(log, started, predicate):
    run("/usr/bin/log", "show", "--start", started.strftime("%Y-%m-%d %H:%M:%S"), "--info", "--debug", "--style", "ndjson",
        "--predicate", predicate, stdout=log)


def use(app, claims, record, revealing, mark):
    """Run every step once, and keep its log in `record`."""
    disk = record.with_suffix(".dmg")
    volume = Path("/Volumes") / f"{NAME}-{uuid.uuid4().hex[:8]}"
    hdiutil("create", "-ov", "-size", "24m", "-fs", "APFS", "-volname", volume.name, disk)
    hdiutil("attach", "-nobrowse", disk)
    processes = []
    predicate = f'process == "{NAME}" OR composedMessage CONTAINS "{mark}"'
    started = datetime.now()
    with record.open("w") as log:
        try:
            processes.append(subprocess.Popen(["/usr/bin/log", "stream", "--level", "debug", "--style", "ndjson",
                                               "--predicate", predicate], stdout=log))
            deadline = time.monotonic() + 10
            while not record.stat().st_size and time.monotonic() < deadline:
                time.sleep(0.1)
            time.sleep(2)

            process = launch(app, revealing, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             environment=dict(OKINEKO_MARK=mark, OKINEKO_VOLUME=str(volume)))
            processes.append(process)
            reply = process.stdout.readline().strip()
            if reply != "done":
                raise SystemExit("検証用のアプリが途中で終わりました: " + (reply or f"終了コード {process.wait()}"))
            if claims:
                step("同時に起動する", mark)
                processes.append(launch(app, revealing))
                processes[-1].wait(timeout=20)
            process.communicate("\n", timeout=20)
            if claims:
                step("フォルダの代わりにファイルがある", mark)
                processes.append(launch(app, revealing))
                processes[-1].wait(timeout=20)
            time.sleep(3)
        finally:
            for process in reversed(processes):
                if process.poll() is None:
                    process.terminate()
                    process.wait()
            hdiutil("detach", "-force", volume)
            disk.unlink()
        # The stream can lose lines, and the store keeps no debug lines.
        show(log, started, predicate)


def lines(*records):
    """The log lines in order, each with the step that made it."""
    events = {}
    for record in records:
        for line in record.read_text(errors="replace").splitlines():
            if line.startswith("{") and "machTimestamp" in (event := json.loads(line)):
                events[event["machTimestamp"], event["threadID"], event["formatString"]] = event
    step = "起動"
    for _, event in sorted(events.items()):
        event["process"] = Path(event.get("processImagePath") or "?").name
        if event.get("subsystem") == "OkinekoTrial":
            step = event["eventMessage"]
        elif event["process"] == "logger":
            step = event["eventMessage"].partition(" step ")[2]
        else:
            yield dict(event, step=step)


def report(events, mark):
    """macOS and Sparkle decide what these say. They are listed and do not count as failures."""
    found = {}
    for event in events:
        text = event["eventMessage"]
        kinds = set(re.findall(mark + r"-(\w+)", text)) | ({"座標"} if POSITION.search(text) else set())
        if kinds:
            writer = "" if event["process"] == NAME else event["process"] + " "
            writer += event.get("subsystem") or Path(event.get("senderImagePath") or "?").name
            entry = found.setdefault((writer, event.get("category") or "", event["messageType"]), [0, set(), set()])
            entry[0] += 1
            entry[1].update(kinds)
            entry[2].add(event["step"])
    for (writer, category, level), (count, kinds, steps) in sorted(found.items()):
        print(f"  {writer}:{category} {level} {count} 行　{'・'.join(sorted(kinds))}　{'、'.join(sorted(steps))}")
    if not found:
        print("  なし")


def judge(record, mark, exact):
    revealed = record.name == "revealed"
    person = {Path.home().name, os.uname().nodename.partition(".")[0]}
    private = {
        "識別用の文字列": re.compile(mark),
        "座標": re.compile(POSITION.pattern + r"|\(-?[\d.]+, *-?[\d.]+\)"),
        "パスか URL": re.compile(r"(^|[\s:=“\"'(])/\w|\w+://"),
        "利用者名かホスト名": re.compile("|".join(map(re.escape, person)), re.I),
    }
    own = [event for event in lines(record) if event["process"] == NAME]
    product = [event for event in own if event.get("subsystem") == SUBSYSTEM and event["category"] != "control"]
    control = [mark in event["eventMessage"] for event in own if event.get("category") == "control"]
    failures = []
    if control != [True, revealed]:
        failures.append(f"対照の 2 行を見分けられません: {control}")
    logged = [(event["step"], event["messageType"].lower(), event["eventMessage"]) for event in product]
    if exact and logged != EXPECTED:
        missing, extra = Counter(EXPECTED) - Counter(logged), Counter(logged) - Counter(EXPECTED)
        failures.append(f"製品のログが期待と違います。ない {list(missing)}　余分 {list(extra)}")
    print(f"製品のログ（{SUBSYSTEM}）　{len(product)} 行")
    for event in product:
        found = [name for name, pattern in private.items() if pattern.search(event["eventMessage"])]
        failures += [f"{event['step']}に{name}" for name in found]
        if found or not revealed:
            print(f"  {event['messageType']:<7} {event['step']}　{event['eventMessage']}" + "".join(f"　← {name}" for name in found))

    others = [event for event in own if event not in product and event.get("category") != "control"]
    print(f"同じプロセスのほかのログ　{len(others)} 行。このうち識別用の文字列か座標を含むもの")
    report(others, mark)
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--against", metavar="REF", help="作業中のソースの代わりに、この版の製品を調べる")
    parser.add_argument("--read", metavar="FOLDER", type=Path, help="保存した記録をもう一度判定する")
    options = parser.parse_args()
    if options.read:
        results = options.read
        details = json.loads((results / "trial.json").read_text())
    else:
        app, claims = build(options.against)
        results = BUILD / "results" / datetime.now().strftime("%Y%m%d-%H%M%S")
        results.mkdir(parents=True)
        details = dict(mark=uuid.uuid4().hex[:12], ref=options.against)
        (results / "trial.json").write_text(json.dumps(details))
        started = datetime.now()
        try:
            for name in ("plain", "revealed"):
                use(app, claims, results / name, name == "revealed", details["mark"])
                # macOS keeps the container's own record of itself. The files in it can go.
                shutil.rmtree(CONTAINER, ignore_errors=True)
        finally:
            for path in (app, app / "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"):
                subprocess.run([LSREGISTER, "-u", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # Spotlight can log a file half a minute after it is gone.
        step("終了後", details["mark"])
        time.sleep(60)
        with (results / "others").open("w") as log:
            show(log, started, f'process != "{NAME}" AND process != "log" AND composedMessage CONTAINS "{details["mark"]}"')
    failures = []
    for name, title in (("plain", "通常の起動"), ("revealed", "<private> の値も表示させた起動")):
        print(f"\n== {title}")
        failures += [f"FAIL {title}　{failure}" for failure in judge(results / name, details["mark"], not details["ref"])]
    print("\n== ほかのプロセスのログ（両方の起動と、終了後の 1 分）。識別用の文字列を含むもの")
    report([event for event in lines(*(results / name for name in ("plain", "revealed", "others")))
            if event["process"] not in (NAME, "log")], details["mark"])
    print(f"\n記録  {results}")
    print("\n".join(failures) or "PASS")
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
