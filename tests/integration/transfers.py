import plistlib
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

if not Path.cwd().name.startswith("run.") or not Path("originals.sha").exists():
    sys.exit("tests/integration/run.sh が表示した検証用フォルダで実行してください")

root = Path("Transfers")
sources = {
    "Left/One.txt": b"PICK_FIRST\n",
    "Right/Two.txt": b"SKIP_SECOND\n",
    "Right/Three.txt": b"PICK_THIRD\n",
}
image = Path("Shelf/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128.png")
text = Path("A.txt").read_bytes()
originals = {Path(path).name: data for path, data in sources.items()}
selected = {name: originals[name] for name in ("One.txt", "Three.txt")}
generated = {
    "<!doctype html>.txt": text,
    "example.org.webloc": plistlib.dumps({"URL": "https://example.org/shelf"}),
    "Photo.png": image.read_bytes(),
}
copies = {
    "Single": {"Two.txt": originals["Two.txt"]},
    "Selected": selected,
    "All": originals,
    "Attachments": selected,
    "HTML": {"index.html": text},
    "Generated": generated,
}
archives = ("Zip1", "Zip2")


def prepare():
    root.mkdir()
    print(subprocess.check_output(["sw_vers"], text=True).strip())
    print(subprocess.check_output(["xcodebuild", "-version"], text=True).strip())
    for app in ("dd/Build/Products/Release/Okineko", "/System/Library/CoreServices/Finder",
                "/System/Applications/Mail", "/Applications/Safari"):
        info = plistlib.loads(Path(f"{app}.app/Contents/Info.plist").read_bytes())
        print(Path(app).name, info["CFBundleShortVersionString"], info["CFBundleVersion"])
    for name in ("Left", "Right", *copies, *archives):
        (root / name).mkdir()
    for path, data in sources.items():
        (root / path).write_bytes(data)
    (root / "Photo.png").write_bytes(generated["Photo.png"])
    (root / "Photo.html").write_text('<title>Okineko Photo</title><img src="Photo.png">\n')


def check_folder(folder, expected, label=None):
    names = sorted(p.name for p in folder.iterdir() if p.name != ".DS_Store")
    if folder.name == "Attachments" and len(names) == 1 and names[0].endswith(".textClipping"):
        clip = plistlib.loads((folder / names[0]).read_bytes())
        archive = clip["UTI-Data"]["com.apple.webarchive"]
        reader = Path(__file__).with_name("Attachments.swift")
        result = subprocess.run(["xcrun", "swift", reader], input=archive, stdout=subprocess.PIPE)
        if result.returncode or plistlib.loads(result.stdout) != expected:
            sys.exit("メールの添付名または内容が違います")
        print(f"OK メール添付 {len(expected)} 件")
        return
    if names != sorted(expected):
        sys.exit(f"{folder} 期待した名前 {sorted(expected)} 実際の名前 {names}")
    for name, data in expected.items():
        path = folder / name
        if path.is_symlink() or not path.is_file() or path.read_bytes() != data:
            sys.exit(f"{path} が通常のファイルでないか、内容が違います")
    print(f"OK {label or folder} {len(names)} 件")


def check():
    subprocess.run(["shasum", "-a", "256", "-c", "originals.sha"], check=True)
    for path, data in {**sources, "Photo.png": generated["Photo.png"]}.items():
        if (root / path).read_bytes() != data:
            sys.exit(f"原本 {path} が違います")
    for name, expected in copies.items():
        check_folder(root / name, expected)
    first_path = root / archives[0] / "Okineko.zip"
    if first_path.is_symlink() or not first_path.is_file():
        sys.exit(f"{first_path} に ZIP ファイルがありません")
    first = first_path.read_bytes()
    for name in archives:
        check_folder(root / name, {"Okineko.zip": first})
        with zipfile.ZipFile(root / name / "Okineko.zip") as archive:
            if archive.namelist() != list(generated):
                sys.exit(f"{name} の収録順または名前が違います {archive.namelist()}")
            with tempfile.TemporaryDirectory() as folder:
                archive.extractall(folder)
                check_folder(Path(folder), generated, f"{name} 展開後")


if __name__ == "__main__":
    if sys.argv[1:] == ["prepare"]:
        prepare()
    elif sys.argv[1:] == ["check"]:
        check()
    else:
        sys.exit("usage: /usr/bin/python3 ../../transfers.py prepare|check")
