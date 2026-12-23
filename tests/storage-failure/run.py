#!/usr/bin/python3
"""Fill, interrupt and remount a small disk image while the product saves to it. The Mac's own disk stays as it is."""
from contextlib import contextmanager
from pathlib import Path
import hashlib
import os
import plistlib
import signal
import subprocess
import tempfile
import time
import uuid

os.chdir(Path(__file__).resolve().parents[2])
root = Path.cwd()
source = root / "tests/storage-failure"
Path("build/storage-failure").mkdir(parents=True, exist_ok=True)
trial = tempfile.TemporaryDirectory(prefix="run.", dir=root / "build/storage-failure")
work = Path(trial.name)
binary = work / "check"
sources = sorted(root.glob("Shelf/Items/*.swift")) + sorted(root.glob("Shelf/Shelf/*.swift"))
build = subprocess.run(["sh", root / "scripts/build-check.sh", binary, source / "run.py", "--", *sources,
                        root / "ShelfTests/DeferredPromiseReceiver.swift", source / "StorageFailure.swift"], cwd=work)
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


def holding(volume):
    process = subprocess.Popen([binary, "receive", volume], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    line = process.stdout.readline().strip()
    check(line.startswith("holding "), "receive: " + line)
    return process, Path(line.removeprefix("holding "))


disk, other = image("disk"), image("other")
with attached(disk) as volume:
    before = seed(volume)
    subprocess.run([binary, "full", volume], check=True)
    after = contents(volume)
    check(after.pop("recipient/index.html", None) is not None, "the retried result is missing")
    check(after == before, f"full: {sorted(after)}")
    (volume / "recipient/index.html").unlink()

    # Stopping the process is as close to sleep as this gets without putting the Mac to sleep.
    process, folder = holding(volume)
    process.send_signal(signal.SIGSTOP)
    time.sleep(5)
    process.send_signal(signal.SIGCONT)
    out, _ = process.communicate("\n", timeout=30)
    check(process.returncode == 0, "resume: " + out)
    check(contents(volume) == before, "resume left files")
    print("ok stop and continue:", out.strip())

    process, folder = holding(volume)
    foreign = folder.parent / "foreign.txt"
    foreign.write_text("foreign")
    process.kill()
    process.wait()
    device = volume.stat().st_dev

# Another volume takes the device number in between, as after a restart.
with attached(other), attached(disk) as volume:
    print("device", device, "→", volume.stat().st_dev)
    check(volume.stat().st_dev != device, "the volume came back with the same device number")
    out = subprocess.check_output([binary, "restart", volume], text=True)
    left = contents(volume)
    items = {name: left.pop(name) for name in list(left) if name.startswith("Okineko/")}
    check(left == before, f"restart changed {sorted(left)}")
    # The writer of the unfinished file is unknown, so it stays.
    check(sorted(Path(name).name for name in items) == ["foreign.txt", "half.txt"], f"restart left {sorted(items)}")
    print("ok kill, remount and restart")
print("PASS")
