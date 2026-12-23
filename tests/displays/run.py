#!/usr/bin/python3
"""Check where the shelf and the settings go with several screens, Spaces and a full menu bar."""
from datetime import datetime
from pathlib import Path
import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys
import time

os.chdir(Path(__file__).resolve().parents[2])
HERE = Path("tests/displays")
BUILD = Path("build/displays").resolve()
APPS = BUILD / "apps"
BUNDLE_ID = "dev.keimvm.OkinekoDisplays"
TARGET = os.uname().machine + "-apple-macos14.0"
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
STAGE_MANAGER = ("com.apple.WindowManager", "GloballyEnabled")
DOCK = [("com.apple.dock", "autohide"), ("com.apple.dock", "orientation")]
INJECTIONS = {
    "Shelf/App/AppDelegate.swift": [
        ("        let preferences = Preferences()\n", "        Remote.prepare(preferences)\n"),
        ("        self.statusItemController = statusItemController\n", "        Remote.start(shelf, statusItemController, shelfHotKey)\n"),
    ],
}
OPENED = [("private let statusItem = ", "let statusItem = "), ("private var settings: ", "var settings: ")]


def run(*command, **options):
    return subprocess.run(command, check=True, **options)


def replace(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"{path.name} に検証用のコードを入れる箇所がありません: {old.strip()}")
    path.write_text(text.replace(old, new))


def build():
    """Build the product with Remote.swift added, and the apps around it."""
    source = BUILD / "source"
    for folder in (source, APPS):
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir(parents=True)
    for folder in ("Shelf", "Shelf.xcodeproj"):
        shutil.copytree(folder, source / folder)
    for name in ("Commands.swift", "Remote.swift"):
        shutil.copy(HERE / name, source / "Shelf/App")
    for path, changes in INJECTIONS.items():
        for anchor, added in changes:
            replace(source / path, anchor, anchor + added)
    for old, new in OPENED:
        replace(source / "Shelf/App/StatusItemController.swift", old, new)
    run("xcodebuild", "-quiet", "-project", source / "Shelf.xcodeproj", "-scheme", "Shelf", "-configuration", "Release",
        "-destination", "platform=macOS,arch=" + os.uname().machine, "-derivedDataPath", BUILD / "dd",
        "-clonedSourcePackagesDirPath", BUILD / "packages", "build", "ONLY_ACTIVE_ARCH=YES",
        "PRODUCT_BUNDLE_IDENTIFIER=" + BUNDLE_ID)
    product = BUILD / "dd/Build/Products/Release/Okineko.app"
    if plistlib.loads((product / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != BUNDLE_ID:
        raise SystemExit("検証専用の Bundle ID になっていません。")
    for name in ("product", "copy"):
        run("ditto", product, APPS / name / "Okineko.app")

    swiftc = ["xcrun", "swiftc", "-swift-version", "6", "-target", TARGET, "-parse-as-library"]
    run(*swiftc, "-import-objc-header", HERE / "VirtualDisplay.h", HERE / "Commands.swift", HERE / "Stage.swift",
        "-o", APPS / "stage")
    run(*swiftc, HERE / "Driver.swift", "-o", APPS / "driver")
    for name in ("Desk", "Full"):
        contents = APPS / f"{name}.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy(APPS / "stage", contents / "MacOS" / name)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": f"{BUNDLE_ID}.{name}", "CFBundleExecutable": name, "CFBundleName": name,
            "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "14.0", "NSHighResolutionCapable": True}))
        run("codesign", "--force", "--sign", "-", contents.parent)


def read_setting(domain, key):
    found = subprocess.run(["defaults", "read", domain, key], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return found.stdout.strip() if found.returncode == 0 else None


def restore(saved):
    changed = [(domain, key, value) for domain, key, value in saved if read_setting(domain, key) != value]
    for domain, key, value in changed:
        kind = "-string" if key == "orientation" else "-bool"
        off = "bottom" if key == "orientation" else "false"
        written = off if value is None else {"0": "false", "1": "true"}.get(value, value)
        subprocess.run(["defaults", "write", domain, key, kind, written])
        if value is None:
            # Written first, because macOS does not notice when a value goes away.
            time.sleep(1)
            subprocess.run(["defaults", "delete", domain, key])
    if any(domain == "com.apple.dock" for domain, _, _ in changed):
        subprocess.run(["killall", "Dock"])


def processes():
    listing = subprocess.run(["ps", "-axo", "pid=,comm="], stdout=subprocess.PIPE, text=True).stdout
    found = (line.strip().partition(" ") for line in listing.splitlines())
    return [int(pid) for pid, _, path in found if path.strip().startswith(f"{APPS}/")]


def clean_up(saved):
    for signal in (15, 9):
        for pid in processes():
            try:
                os.kill(pid, signal)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 5
        while processes() and time.monotonic() < deadline:
            time.sleep(0.1)
    restore(saved)
    for path in [*APPS.glob("*.app"), *APPS.glob("*/Okineko.app"), BUILD / "dd/Build/Products/Release/Okineko.app"]:
        subprocess.run([LSREGISTER, "-u", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def guard():
    """Cleans up when the run is over, also after Ctrl-C or when the run was killed. It has a session of its own."""
    saved = json.loads(sys.stdin.readline())
    sys.stdin.read()
    clean_up(saved)


def check(options):
    results = BUILD / "results" / datetime.now().strftime("%Y%m%d-%H%M%S")
    results.mkdir(parents=True)
    keys = ([STAGE_MANAGER] if options.take_over else []) + (DOCK if options.dock else [])
    saved = [(domain, key, read_setting(domain, key)) for domain, key in keys]
    watcher = subprocess.Popen([sys.executable, "-B", HERE / "run.py", "guard"], stdin=subprocess.PIPE, text=True,
                               start_new_session=True)
    try:
        watcher.stdin.write(json.dumps(saved) + "\n")
        watcher.stdin.flush()
        arguments = (["all"] if options.take_over else []) + (["dock"] if options.dock else [])
        started = time.monotonic()
        status = subprocess.run([APPS / "driver", APPS, results, *arguments]).returncode
        print(f"{time.monotonic() - started:.0f} 秒　記録 {results}")
    finally:
        watcher.stdin.close()
        watcher.wait()
    left = [f"{domain} {key}" for domain, key, value in saved if read_setting(domain, key) != value]
    if left:
        print("元に戻せなかった設定 " + "、".join(left), file=sys.stderr)
        return 1
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["build", "quiet", "all", "guard"])
    parser.add_argument("--take-over", action="store_true", help="画面、フォーカス、ポインタ、Stage Manager を操作してよい")
    parser.add_argument("--dock", action="store_true", help="Dock の位置も変える")
    options = parser.parse_args()
    if options.command == "guard":
        return guard()
    if (options.command == "all") != options.take_over or options.dock and not options.take_over:
        parser.error("all は画面とフォーカスを数分使い、Stage Manager を切り替えます。利用者の了解を得て --take-over を付けてください。")
    build()
    if options.command != "build":
        return check(options)
    clean_up([])
    return 0


if __name__ == "__main__":
    sys.exit(main())
