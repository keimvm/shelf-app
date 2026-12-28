#!/usr/bin/python3
"""Exercise launch and termination in one disposable App Sandbox container."""
from contextlib import ExitStack, contextmanager
from pathlib import Path
import argparse
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from probe import paused_probe

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--current", action="store_true", help="Git 履歴がない環境で、開発版だけを調べる")
args = parser.parse_args()
os.chdir(Path(__file__).resolve().parents[2])
Path("build").mkdir(exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="storage.", dir=Path("build").resolve())
work = Path(trial.name)
bundle_id = "dev.keimvm.StorageTrial." + uuid.uuid4().hex
tmp = Path.home() / "Library/Containers" / bundle_id / "Data/tmp"
print(bundle_id, flush=True)

# Check the sandbox before invoking any cleanup code, including the old versions.
guard = f"""
import Foundation
precondition(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == "{bundle_id}")
precondition(FileManager.default.temporaryDirectory.path == "{tmp}")
"""
probe = Path("tests/storage-lifetime/Exercise.swift").read_text()


def build_current():
    for folder in ["Shelf", "Shelf.xcodeproj"]:
        shutil.copytree(folder, work / folder)
    subprocess.run(["/usr/bin/python3", "tests/prepare.py", "storage-lifetime", work / "Shelf"], check=True)
    main = work / "Shelf/App/main.swift"
    main.write_text(guard + main.read_text())
    subprocess.run(["xcodebuild", "-quiet", "-project", work / "Shelf.xcodeproj", "-scheme", "Shelf",
                    "-configuration", "Debug", "-derivedDataPath", work / "dd",
                    "-destination", "platform=macOS,arch=" + os.uname().machine,
                    "build", "PRODUCT_BUNDLE_IDENTIFIER=" + bundle_id], check=True)
    return work / "dd/Build/Products/Debug/Okineko.app/Contents/MacOS/Okineko"


def build_old(tag):
    app = work / (tag + ".app")
    binary = app / "Contents/MacOS/Trial"
    binary.parent.mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=bundle_id, CFBundleExecutable="Trial", CFBundlePackageType="APPL")))
    files = ["TemporaryStorage"]
    flags = []
    if tag == "v0.2.0":
        flags = ["-D", "SHELF_02"]
    else:
        files += ["ShelfItem", "FileReference"]
    sources = []
    for name in files:
        source = app.parent / (name + ".swift")
        source.write_bytes(subprocess.check_output(["git", "show", f"{tag}:Shelf/Items/{name}.swift"]))
        sources.append(source)
    main = work / "main.swift"
    main.write_text(guard + probe + """
let storage = TemporaryStorage()
storage.removeAll()
try exercise(storage)
storage.removeAll()
""")
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", *flags, *sources, main, "-o", binary], check=True)
    subprocess.run(["codesign", "-fs", "-", "--entitlements", "tests/Local.entitlements", app], check=True)
    return binary


@contextmanager
def launch(binary, name, *, crash=False):
    info = plistlib.loads((binary.parents[1] / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != bundle_id:
        raise ValueError("検証専用の Bundle ID が必要です")
    with paused_probe(binary, env=dict(os.environ, TRIAL_NAME=name), crash=crash) as (_, line):
        root = Path(line.strip())
        if root not in (tmp / "Shelves", tmp / "Okineko/Items.noindex") or (root / name).read_text() != name:
            raise ValueError(line)
        yield root / name


failures = []


def check(step, *kept, removed=()):
    for file in kept:
        actual = file.read_text() if file.exists() else None
        if actual != file.name:
            failures.append(f"{step}: expected {file.name}, got {actual!r}")
    for file in removed:
        if os.path.lexists(file):
            failures.append(f"{step}: {file.name} still present")


current = build_current()
with launch(current, "first") as first:
    foreign = first.parent / "foreign"
    foreign.write_text("foreign")
    # A second instance must exit before reaching exercise() or waiting for input.
    with subprocess.Popen([current], env=dict(os.environ, TRIAL_NAME="second"),
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as second:
        try:
            if second.wait(timeout=15) or second.stdout.read():
                failures.append("second instance failed to exit cleanly without starting")
        finally:
            if second.poll() is None:
                second.kill()
    check("second exit", first, foreign)
check("normal exit", foreign, removed=[first])

with launch(current, "interrupted", crash=True) as interrupted:
    check("before crash", interrupted, foreign)
check("after crash", interrupted, foreign)
with launch(current, "restart") as restart:
    check("restart", restart, foreign, removed=[interrupted])
check("restart exit", foreign, removed=[restart])

tags = [] if args.current else ["v0.3.0", "v0.2.0"]
for tag in tags:
    old = build_old(tag)
    for earlier, later in [(old, current), (current, old)]:
        order = tag + (" first" if earlier == old else " last")
        with ExitStack() as owner:
            a = owner.enter_context(launch(earlier, "earlier"))
            with launch(later, "later") as b:
                check(order + " launch", a, b, foreign)
                owner.close()
                check(order + " exit", b, foreign, removed=[a])
        check(order + " both closed", foreign, removed=[a, b])

    with launch(old, "legacy", crash=True) as legacy:
        check(tag + " before crash", legacy, foreign)
    with launch(current, "fresh") as fresh:
        check(tag + " after crash", legacy, fresh, foreign)
    check(tag + " after current exit", legacy, foreign, removed=[fresh])
    with launch(old, "recovered") as recovered:
        check(tag + " recovery", recovered, foreign, removed=[legacy])
    check(tag + " recovery exit", foreign, removed=[recovered])

if failures:
    raise SystemExit("\n".join(failures))
print("PASS: duplicate, quit, crash/restart" + (", v0.2.0 and v0.3.0 in both orders" if tags else " (current only)"))
