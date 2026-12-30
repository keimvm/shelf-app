#!/usr/bin/python3
"""Instrument a disposable copy of Shelf. The build scripts and the type checks use exactly the same changes."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
DELEGATE = "App/AppDelegate.swift"
VIEW = "Views/ShelfViewController.swift"
MENU = "App/StatusItemController.swift"


def prepare(name, shelf):
    if shelf.resolve() == ROOT / "Shelf" or not (shelf / DELEGATE).is_file():
        raise SystemExit("検証には Shelf のコピーを指定してください。")

    def copy(*files):
        for file in files:
            shutil.copy(HERE / name / file, shelf / "App")

    def replace(file, old, new):
        path = shelf / file
        text = path.read_text()
        if text.count(old) != 1:
            raise SystemExit(f"{name} の検証位置を確認してください。{file}  {old.strip()}")
        path.write_text(text.replace(old, new))

    def add(file, *changes):
        for anchor, addition in changes:
            replace(file, anchor, anchor + addition)

    def entry(body):
        main = shelf / "App/main.swift"
        main.write_text(f"""import AppKit

let delegate = AppDelegate {{ storage, termination in
{textwrap.indent(body, "    ")}
}}
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
""")

    def start(code, *, clipboard="NSPasteboard.general", arguments="", setup=""):
        # A comparison may build a revision from before AppSession existed.
        if name in ("performance", "logs") and not (shelf / "App/AppSession.swift").exists():
            if name == "logs":
                add(DELEGATE, ("GlobalDragMonitor(sensitivity: { preferences.shakeSensitivity }",
                               ", dragChangeCount: { Trial.dragChanges }"))
            code = "let app = (shelf: shelf, dragMonitor: dragMonitor)\n        " + code
            add(DELEGATE, ("        self.statusItemController = statusItemController\n", f"        {code}\n"))
            return
        entry(f"""{setup}let app = AppSession.start(storage: storage, termination: termination, clipboard: {{ {clipboard} }}{arguments})
{code}
return app""")

    if name in ("performance", "logs"):
        shutil.copy(ROOT / "ShelfTests/Support/DeferredPromiseReceiver.swift", shelf / "App")
        # The receiver now belongs to the product module that the unit tests normally import.
        replace("App/DeferredPromiseReceiver.swift", "#if canImport(Shelf)\n@testable import Shelf\n#endif\n", "")
        if (shelf / "Cats").is_dir():
            shutil.copy(HERE / "Comparison.swift", shelf / "App")
    elif name in ("keyboard", "shelf-window"):
        shutil.copy(HERE / "EventLog.swift", shelf / "App")
    if name == "performance":
        copy("Measurement.swift")
        if not (shelf / "Cats").is_dir():
            replace("App/Measurement.swift", "cat.workbench.task", "zipTask")
        elif not (shelf / "Items/ShelfForm.swift").exists():
            replace("App/Measurement.swift", "cat.workbench.task", "cat.workbench.zipTask")
        start('if let mode = ProcessInfo.processInfo.environment["OKINEKO_MEASURE"] { Measurement.start(mode, app.shelf) }')
    elif name == "displays":
        copy("Commands.swift", "Remote.swift")
        start("Remote.start(app.shelf, app.menu, app.shelfHotKey)", arguments=", preferences: preferences",
              setup="let preferences = Preferences()\nRemote.prepare(preferences)\n")
    elif name == "keyboard":
        copy("Report.swift")
        start("Report.start(app.shelf, [app.shelfHotKey, app.keyboardHotKey])")
        add("Windows/OverlayPanel.swift",
            ("        canTakeKeyboard = false\n", "        if Report.keepsKeyboard { return }\n"))
        add("Views/ShelfKeyboard.swift",
            ("    override func showContextMenuForSelection(_ sender: Any?) {\n",
             '        writeEvent("menuKey", ["route": "showContextMenuForSelection"])\n'),
            ("        case .menu:\n", '            writeEvent("menuKey", ["route": "keyDown"])\n'))
    elif name == "shelf-window":
        copy("Report.swift")
        start("Report.start(app.shelf, app.dragMonitor)",
              arguments=", store: WorkspaceStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))")
        add("Drag/ShakeDetector.swift",
            ("        guard !hasFired else { return false }\n",
             "        if Report.takeShake() {\n            hasFired = true\n            return true\n        }\n"))
        add("Drag/GlobalDragMonitor.swift",
            ("        case .down:\n            begin(inThisApp: inThisApp)\n", '            Report.pointer("press", point, time, inThisApp: inThisApp)\n'),
            ("        case .dragged:\n", '            Report.pointer("dragged", point, time, inThisApp: inThisApp)\n'),
            ("            press?.source = .external\n", '            Report.pointer("external", point, time)\n'),
            ("              let detector = press?.detector else { return }\n", '        Report.pointer("shake", point, time)\n'),
            ("        case .up:\n", '            Report.pointer("release", point, time, inThisApp: inThisApp)\n'))
        add("Views/DropTargetView.swift",
            ("    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {\n", '        Report.drag("entered", sender, self)\n'),
            ("    override func draggingExited(_ sender: NSDraggingInfo?) {\n", '        Report.drag("exited", sender, self)\n'),
            ("    override func draggingEnded(_ sender: NSDraggingInfo) {\n", '        Report.drag("ended", sender, self)\n'),
            ("    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {\n", '        Report.drag("perform", sender, self)\n'))
    elif name == "logs":
        copy("Trial.swift")
        start("Trial.start(app.shelf, app.dragMonitor)", arguments=", dragChangeCount: { Trial.dragChanges }")
        panels = "Windows" if (shelf / "Windows").is_dir() else "Shelf"
        for file in ("OverlayPanel.swift", "ShelfQuickLookPanel.swift"):
            add(f"{panels}/{file}", ("        hidesOnDeactivate = false\n", "        alphaValue = 0\n"))
    elif name == "storage-lifetime":
        copy("Exercise.swift")
        # Keep both app lifecycle callbacks. Replace shortcut registration, UI and updates.
        entry("try! exercise(storage)\nNSApp.terminate(nil)\nreturn nil")
    elif name == "web-preview":
        start("app.shelf.show(near: CGPoint(x: 1540, y: 400))\napp.shelf.open()",
              setup='if UserDefaults.standard.bool(forKey: "resetPreviewTrial") {\n'
                    '    UserDefaults.standard.removeObject(forKey: "toolSettings")\n'
                    '    UserDefaults.standard.removeObject(forKey: "previewFolders")\n}\n',
              clipboard="NSPasteboard(name: .init(Bundle.main.bundleIdentifier!))")
    elif name in ("integration", "clipboard"):
        board = "NSPasteboard(name: .init(Bundle.main.bundleIdentifier!))" if name == "integration" else "ReportedClipboard()"
        show = "app.shelf.show(near: NSEvent.mouseLocation)\napp.shelf.open()"
        start(show + ("\nReport.observe()" if name == "clipboard" else ""), clipboard=board)
        # Both probes must go through the injected board, including the product's copy actions.
        for file in shelf.rglob("*.swift"):
            if "NSPasteboard.general" in file.read_text():
                raise SystemExit(f"計測していない一般クリップボードの参照があります。{file}")
        if name == "integration":
            replace(MENU, r'let title = isEmpty ? "" : "\(count)"', 'let title = "検証"')
        else:
            copy("Report.swift")
            add(VIEW, ("    func paste() {\n", "        defer { Report.after(Report.state(cat)) }\n"))
            replace("Cats/Cat.swift", "switch reader.readPaste(clipboard) {",
                    "switch Report.paste(Report.state(self), read: { reader.readPaste(clipboard) }) {")
    else:
        raise SystemExit(f"不明な検証  {name}")


def check():
    """Only type check. No app launches or access to the user's input, clipboard or data."""
    for folder in (HERE, ROOT / "scripts"):
        for source in [*folder.glob("*"), *folder.glob("*/*")]:
            if source.suffix == ".py":
                compile(source.read_bytes(), str(source), "exec")
            elif source.suffix == ".sh":
                subprocess.run(["/bin/sh", "-n", source], check=True)

    build = ROOT / "build/DerivedData.noindex/Build"
    symbols = build / "Intermediates.noindex/Shelf.build/Debug/Shelf.build/DerivedSources/GeneratedAssetSymbols.swift"
    swift = ["xcrun", "swiftc", "-swift-version", "6", "-target", os.uname().machine + "-apple-macos26.0",
             "-whole-module-optimization", "-typecheck"]
    product = ROOT / "Shelf"
    def check_group(group, *files):
        subprocess.run([ROOT / "scripts/build-check.sh", "--typecheck", group, product,
                        "-target", os.uname().machine + "-apple-macos26.0", "--", *files], check=True)

    check_group("--items", HERE / "large-zip/LargeZIP.swift")
    check_group("--drag")
    check_group("--cats", HERE / "workspaces/Workspaces.swift")
    check_group("--cats", ROOT / "ShelfTests/Support/DeferredPromiseReceiver.swift", HERE / "storage-failure/StorageFailure.swift")
    check_group("--shelf", HERE / "markdown/Panel.swift")
    for source in ("direct-drag/DirectDrag.swift", "direct-drag/Drop.swift", "originals/Probe.swift"):
        check_group("--comparison", HERE / source)

    # The programs driving the probes are separate executables. Building the product never checks them.
    for sources in (["originals/Opener.swift"], ["originals/Peer.swift"],
                    ["InputDriver.swift", "keyboard/Driver.swift", "keyboard/Safety.swift"],
                    ["EventLog.swift", "keyboard/Field.swift"], ["InputDriver.swift", "shelf-window/Driver.swift"],
                    ["EventLog.swift", "shelf-window/Peer.swift"], ["clipboard/Driver.swift"], ["displays/Driver.swift"],
                    ["-import-objc-header", "displays/VirtualDisplay.h", "displays/Commands.swift", "displays/Stage.swift"]):
        subprocess.run([*swift, "-parse-as-library", *sources], cwd=HERE, check=True)
    for source in ("Board.swift", "Attachments.swift"):
        subprocess.run(["xcrun", "swiftc", "-typecheck", HERE / "integration" / source], check=True)
    platform = Path(subprocess.check_output(["xcrun", "--show-sdk-platform-path"], text=True).strip()) / "Developer"
    subprocess.run([*swift, "-F", platform / "Library/Frameworks", "-I", platform / "usr/lib",
                    HERE / "web-preview/PreviewUITests.swift"], check=True)

    if not symbols.is_file():
        raise SystemExit("先に scripts/test.sh でテスト用のアプリをビルドしてください。")
    apps = ("keyboard", "clipboard", "shelf-window", "displays", "logs", "storage-lifetime", "integration", "performance",
            "web-preview")
    for name in apps:
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as folder:
            shelf = Path(folder) / "Shelf"
            shutil.copytree(product, shelf)
            prepare(name, shelf)
            subprocess.run([*swift, "-F", build / "Products/Debug", symbols, *sorted(shelf.rglob("*.swift"))], check=True)
    print(f"画面に依存しない部分、実機検証のコード、検証用アプリ {len(apps)} 種類の型検査に成功しました。")


if __name__ == "__main__":
    if sys.argv[1:] == ["check"]:
        check()
    elif len(sys.argv) == 3:
        prepare(sys.argv[1], Path(sys.argv[2]))
    else:
        raise SystemExit("usage: prepare.py check | NAME COPY-OF-SHELF")
