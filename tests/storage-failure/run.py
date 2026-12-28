#!/usr/bin/python3
"""Fill, interrupt and remount a small disk image while the product saves to it. The Mac's own disk stays as it is."""
from contextlib import contextmanager
from pathlib import Path
import hashlib
import os
import plistlib
import signal
import subprocess
import sys
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from probe import paused_probe

os.chdir(Path(__file__).resolve().parents[2])
root = Path.cwd()
source = root / "tests/storage-failure"
Path("build/storage-failure").mkdir(parents=True, exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="run.", dir=root / "build/storage-failure")
work = Path(trial.name)
binary = work / "check"
build = subprocess.run(["sh", root / "scripts/build-check.sh", binary, source / "run.py", "--cats", root / "Shelf", "--",
                        root / "ShelfTests/Support/DeferredPromiseReceiver.swift", source / "StorageFailure.swift"], cwd=work)
if build.returncode:
    raise SystemExit("ビルドできませんでした")


def image(name):
    path = work / (name + ".dmg")
    subprocess.run(["hdiutil", "create", "-quiet", "-size", "24m", "-fs", "APFS", "-volname",
                    "Okineko-" + uuid.uuid4().hex[:8], path], check=True)
    return path


@contextmanager
def attached(path):
    output = subprocess.check_output(["hdiutil", "attach", "-plist", "-nobrowse", path])
    entities = plistlib.loads(output)["system-entities"]
    volume = next(Path(e["mount-point"]) for e in entities if e.get("mount-point"))
    try:
        yield volume
    finally:
        subprocess.run(["hdiutil", "detach", "-quiet", "-force", volume], check=True)


def contents(volume):
    files = [p for p in volume.rglob("*") if p.is_file() and not p.relative_to(volume).parts[0].startswith(".")]
    return {str(p.relative_to(volume)): hashlib.sha256(p.read_bytes()).hexdigest() for p in files}


def seed(volume):
    """Files the product must never change: an original, someone else's file in its folder, and a delivered copy."""
    (volume / "original.bin").write_bytes(os.urandom(100_000))
    (volume / "recipient").mkdir()
    (volume / "recipient/delivered.html").write_bytes(os.urandom(100_000))
    return contents(volume)


def check(condition, message):
    if not condition:
        raise SystemExit("FAIL " + message)


@contextmanager
def holding(volume, *, crash=False):
    with paused_probe(binary, "receive", volume, crash=crash) as (process, line):
        check(line.startswith("holding "), "receive: " + line)
        folder = Path(line.strip().removeprefix("holding ")).resolve()
        check(folder.is_relative_to(volume / "Okineko"), f"unexpected folder: {folder}")
        yield process, folder


disk, other = image("disk"), image("other")
with attached(disk) as volume:
    before = seed(volume)
    subprocess.run([binary, "full", volume], check=True, timeout=120)
    after = contents(volume)
    check(after.pop("recipient/index.html", None) is not None, "the retried result is missing")
    check(after == before, f"full: {sorted(after)}")
    (volume / "recipient/index.html").unlink()

    # Stopping the process is as close to sleep as this gets without putting the Mac to sleep.
    with holding(volume) as (process, _):
        process.send_signal(signal.SIGSTOP)
        time.sleep(5)
        process.send_signal(signal.SIGCONT)
    check(contents(volume) == before, "resume left files")
    print("ok stop and continue")

    with holding(volume, crash=True) as (_, folder):
        foreign = folder.parent / "foreign.txt"
        foreign.write_text("foreign")
        # Neither of these files was handed to the shelf. Check their paths and bytes after restart.
        preserved = {str(path.relative_to(volume)): hashlib.sha256(data).hexdigest()
                     for path, data in [(foreign, b"foreign"), (folder / "half.txt", b"ha")]}
    device = volume.stat().st_dev

# Another volume takes the device number in between, as after a restart.
with attached(other), attached(disk) as volume:
    print("device", device, "→", volume.stat().st_dev)
    check(volume.stat().st_dev != device, "the volume came back with the same device number")
    subprocess.run([binary, "restart", volume], check=True, timeout=30)
    left = contents(volume)
    check(left == before | preserved, f"restart changed {sorted(left)}")
    print("ok kill, remount and restart")
print("PASS")
