#!/usr/bin/python3
"""Make a ZIP of exactly 4 GB, hand it over and extract it. Takes up about 8 GB of the disk for some seconds."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import zipfile

os.chdir(Path(__file__).resolve().parents[2])
root = Path.cwd()
LIMIT = 4_000_000_000
# The first is too large for one write. The others start beyond 2 GiB, where a signed offset would be negative.
SIZES = {"large.mov": 2_200_000_000, "rest.bin": LIMIT - 2_200_000_000 - 4, "last.txt": 4}

if shutil.disk_usage(root).free < 12_000_000_000:
    raise SystemExit("空き容量が 12 GB 未満のため中止しました")
Path("build/large-zip").mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(prefix="run.", dir=root / "build/large-zip") as folder:
    work = Path(folder)
    build = subprocess.run(["sh", root / "scripts/build-check.sh", work / "check", root / "tests/large-zip/run.py", "--items",
                            root / "Shelf", "--", root / "tests/large-zip/LargeZIP.swift"], cwd=work)
    if build.returncode:
        raise SystemExit("ビルドできませんでした")
    originals, extracted = work / "originals", work / "extracted"
    originals.mkdir()
    for name, size in SIZES.items():
        with open(originals / name, "wb") as file:
            # Mostly holes, with different bytes at every 100 MB, so that a part in the wrong place is noticed.
            for start in range(0, size, 100_000_000):
                file.seek(start)
                file.write(os.urandom(min(1_000_000, size - start)))
            file.truncate(size)
    subprocess.run([work / "check", work], check=True, timeout=120)

    def listed():
        with zipfile.ZipFile(work / "Okineko.zip") as archive:
            assert {entry.filename: entry.file_size for entry in archive.infolist()} == SIZES
            assert archive.testzip() is None

    def tested():
        # Unlike the others, it also checks the header in front of each file.
        subprocess.run(["unzip", "-tq", work / "Okineko.zip"], check=True)

    def compared():
        subprocess.run(["ditto", "-xk", work / "Okineko.zip", extracted], check=True)
        assert {path.name for path in extracted.iterdir()} == set(SIZES)
        for name in SIZES:
            subprocess.run(["cmp", originals / name, extracted / name], check=True)

    with ThreadPoolExecutor() as pool:
        for check in [pool.submit(listed), pool.submit(tested), pool.submit(compared)]:
            check.result()
print("PASS")
