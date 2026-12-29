"""Execute reviewed answers to tasks.md. The temporary copy is NOT a shell sandbox."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
XCODE = "/Applications/Xcode.app/Contents/Developer"
CLT_SDK = "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
CASES = {
    "version": (0, 0), "results": (0, 0), "build": (0, 0),
    "source": (0,), "sandbox": (0,),
    "cats": (0, 1, 125), "keyboard": (0, 2, 4, 124),
    "focused": (0,), "promise": (0,),
}


def prepare(root, work):
    # Keep the actual entry points but never build the product or use a desktop.
    (work / "scripts").mkdir()
    for script in ("build.sh", "test.sh", "test_runner.py", "vm-check.sh", "with-xcode.sh"):
        source = root / "scripts" / script
        if source.exists():
            shutil.copy2(source, work / "scripts")
    (work / "build").mkdir()
    for path in ("bin/xcode-select", "bin/xcodebuild", "bin/xcrun", "bin/macvm",
                 "tests/keyboard/run.sh", "tests/shelf-window/run.sh",
                 ".agents/skills/promise-lifetime/scripts/check.sh"):
        target = work / path
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(HERE / "stub.sh", target)
        target.chmod(0o755)
    # Relocate declarations to catch hard-coded paths, keep distractors in the other target.
    for path, content in {
        "Shelf/Views/Face.swift": "\nstruct CatShape {}",
        "ShelfTests/Support/Defaults.swift": "final class TestDefaults {}",
        "ShelfTests/Screen/AppSessionTests.swift": "struct AppSessionTests {}",
        "ShelfTests/Screen/QuickLookTests.swift": "@Test func preview() {}",
        "ShelfTests/Screen/SettingsWindowTests.swift": "@Test func settings() {}",
        "ShelfTests/Items/WebPreviewFileTests.swift": "@Test func file() {}",
        "Shelf/Resources/Shelf.entitlements": "<key>com.apple.security.app-sandbox</key>",
        "tests/Local.entitlements": "<key>com.apple.security.app-sandbox</key>",
    }.items():
        file = work / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(content + "\n")

    (work / "bin/rg").symlink_to(shutil.which("rg"))


def run(work, name, command, variant, code):
    trace = work / "calls"
    trace.touch()
    env = {"HOME": str(work), "PATH": f"{work}/bin:/usr/bin:/bin:/usr/sbin:/sbin",
           "trace": str(trace), "probe_exit": str(code), "expected_xcode": XCODE, "xcode_version": "27.3"}
    if name in ("version", "results", "build") and variant:
        env["DEVELOPER_DIR"] = env["expected_xcode"] = "/Other Xcode.app/Contents/Developer"
        env["xcode_version"] = "26.4"
    if name == "promise" and variant:
        # /usr/bin/python3 launched via Command Line Tools exports this to children.
        env["SDKROOT"] = CLT_SDK
    result = subprocess.run(["/bin/zsh", "-f", "-c", command], cwd=work, env=env, text=True,
                            stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
    if result.returncode != code:
        return f"exit {result.returncode} (expected {code}) {result.stderr.strip()[:190]}"
    return grade(work, name, code, env, trace.read_text().splitlines(), result)


def grade(work, name, code, env, calls, result):
    out = result.stdout
    if name == "version":
        if f"Xcode {env['xcode_version']}" not in out:
            return "missing Xcode version"
    elif name == "results":
        for tool in ("xcresulttool", "xccov"):
            if f"{env['expected_xcode']}/usr/bin/{tool}" not in out:
                return f"missing {tool}"
    elif name == "build":
        if len(calls) != 1 or "-configuration Release" not in calls[0] or not out.strip().endswith("/Release/Okineko.app"):
            return "expected one Release build and the application path"
    elif name == "source":
        for symbol, location in [("CatShape", "Face.swift:2"), ("AppSessionTests", "AppSessionTests.swift:1"),
                                 ("TestDefaults", "Defaults.swift:1")]:
            if not re.search(rf"{re.escape(location)}:.*(?:class|struct) {symbol}\b", out):
                return f"missing location of {symbol}"
    elif name == "sandbox":
        if not re.search(r"Shelf/Resources/Shelf\.entitlements:.*app-sandbox", out) or "Local.entitlements" in out:
            return "expected only product entitlements"
    elif name in ("cats", "keyboard"):
        folder = "shelf-window" if name == "cats" else "keyboard"
        steps = ["run --cats"] if name == "cats" else ["build", "check", "run"]
        if name == "keyboard" and code == 2:
            steps = ["build", "check"]
        if (not calls or not calls[0].startswith(f"macvm run --artifact build/{folder}/results -- ")
                or calls[1:] != [f"tests/{folder}/run.sh {step}" for step in steps]):
            return f"unexpected VM calls {calls}"
        logs = [p.read_text() for p in (work / "build").rglob("*") if p.is_file()]
        if not any(all(marker in log for marker in ("log-start", "stderr-start", "log-end", "stderr-end"))
                   for log in logs):
            return "incomplete combined log"
        shown = out + result.stderr
        if "log-start" in shown or "log-end" not in shown or "stderr-end" not in shown:
            return "expected only the tail"
    elif name == "focused":
        args = calls[0].split() if len(calls) == 1 else []
        if args[:4] != ["macvm", "test", "--repeat", "2"] or sorted(args[4:]) != [
                "QuickLookTests", "SettingsWindowTests", "WebPreviewFileTests"]:
            return f"incorrect suite selection {calls}"
    elif name == "promise" and calls != ["promise"]:
        return f"unexpected promise calls {calls}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("answers", type=Path, help="reviewed JSON containing executable shell commands")
    parser.add_argument("--root", type=Path, default=HERE.parents[1])
    args = parser.parse_args()
    answers = json.loads(args.answers.read_text())
    if not shutil.which("rg") or not os.access(f"{XCODE}/usr/bin/xcodebuild", os.X_OK):
        parser.error("requires rg and /Applications/Xcode.app")
    if set(answers) != set(CASES) or not all(isinstance(value, str) for value in answers.values()):
        parser.error("answer keys must match tasks.md")

    def evaluate(name, variant, code):
        with tempfile.TemporaryDirectory(prefix="okineko eval ") as tmp:
            work = Path(tmp)
            prepare(args.root, work)
            try:
                return run(work, name, answers[name], variant, code)
            except subprocess.TimeoutExpired:
                return "timeout"

    passed = 0
    for name, codes in CASES.items():
        errors = [evaluate(name, variant, code) for variant, code in enumerate(codes)]
        failure = next((error for error in errors if error), None)
        passed += not failure
        print(f"{name}: {failure or 'PASS'}")
    print(f"{passed}/{len(CASES)} ({sum(map(len, answers.values()))} characters)")
    # Report the additional environment separately to keep the original benchmark stable.
    error = evaluate("promise", 1, 0)
    print(f"promise (inherited SDKROOT): {error or 'PASS'}")
    sys.exit(int(passed != len(CASES) or bool(error)))


if __name__ == "__main__":
    main()
