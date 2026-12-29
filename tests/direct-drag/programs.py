"""Build a probe with the product's code and put its signed apps together. Run from the root of the repository."""
from pathlib import Path
import os
import plistlib
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "tests/direct-drag"


def build(name, work, revision):
    """Compile NAME.swift with today's product, or with that of `revision`."""
    product = ROOT
    if revision:
        product = work / "product"
        product.mkdir()
        archive = subprocess.run(["git", "archive", revision, "Shelf"], check=True, stdout=subprocess.PIPE)
        subprocess.run(["tar", "-x", "-C", product], input=archive.stdout, check=True)

    (work / "bin").mkdir()
    binary = work / "bin" / name
    # build-check.sh writes its own files to `work` and caches the binary next to it.
    result = subprocess.run(["sh", ROOT / "scripts/build-check.sh", binary, SOURCE / "programs.py",
                             "--comparison", product / "Shelf", "-O", "-target", os.uname().machine + "-apple-macos26.0",
                             "--", SOURCE / (name + ".swift")], cwd=work)
    if result.returncode:
        raise SystemExit("ビルドできませんでした")
    return binary


def application(work, binary, role, *signing):
    """Every role gets a bundle ID of its own, so that no two of them share a sandbox container."""
    app = work / (role + ".app")
    executable = app / "Contents/MacOS/DirectDrag"
    executable.parent.mkdir(parents=True)
    info = plistlib.loads((SOURCE / "Info.plist").read_bytes())
    info["CFBundleIdentifier"] = f"dev.keimvm.DirectDrag.{role}.{uuid.uuid4().hex}"
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    executable.write_bytes(binary.read_bytes())
    executable.chmod(0o755)
    subprocess.run(["codesign", "--sign", "-", *signing, app], check=True)
    return executable
