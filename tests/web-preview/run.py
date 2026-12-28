#!/usr/bin/python3
"""Run only in a macvm guest. Build the product with a dedicated identity and a disposable XCUITest target."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "tests/web-preview"


class Server(ThreadingHTTPServer):
    def get_request(self):
        result = super().get_request()
        if not self.hits:
            self.first = time.time()
        self.hits.append("TCP")
        return result


class Request(BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.hits.append(self.path)
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b"<title>Okineko Link Test</title><h1>OK</h1>")


def main():
    if os.environ.get("MACVM") != "1":
        raise SystemExit("macvm run -- /usr/bin/python3 tests/web-preview/run.py で実行してください。")
    output = Path(os.environ["MACVM_ARTIFACTS"])
    with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="OkinekoPreview-") as work, \
            tempfile.TemporaryDirectory(dir=Path.home(), prefix="PreviewFiles-") as data, \
            Server(("127.0.0.1", 0), Request) as server, Server(("127.0.0.1", 0), Request) as browser:
        work = Path(work)
        for listener in (server, browser):
            listener.hits = []
            threading.Thread(target=listener.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{server.server_port}"
        secure = f"https://127.0.0.1:{server.server_port}"
        link = f"http://127.0.0.1:{browser.server_port}/clicked?ids[]=A|B&amp;q=100%&amp;u=a%20b"
        site = Path(data) / "PreviewSite"
        site.mkdir()
        (site / "Note.txt").write_text("通常のクイックルックに戻りました。")
        resources = site / "Report_files"
        resources.mkdir()
        (resources / "empty.css").write_text("")
        (resources / "draw.js").write_text("""
            window.addEventListener("load", () => requestAnimationFrame(() => {
                document.body.style.background = "#ffd087";
                document.querySelector("h1").textContent = "JavaScript の描画";
            }));
        """)
        (resources / "theme.css").write_text("body { background: #e4f6f2 } h1 { color: #096052 } #ready {display:block}")
        (resources / "cat.svg").write_text('<svg xmlns="http://www.w3.org/2000/svg" width="170" height="70">'
                                           '<path d="M15 61 L15 4 L35 19 L68 19 L88 4 L88 61Z" fill="#13836c"/></svg>')
        page = site / "Report.html"
        html = f"""<!doctype html><html lang="ja"><meta charset="utf-8">
            <style>@import url('{base}/style');
            body{{padding:24px;font:18px system-ui}} #ready{{display:none}} a{{margin-right:24px}}
            </style><link rel="stylesheet" href="Report_files/theme.css">
            <link rel="stylesheet" href="Report_files/empty.css">
            <link rel="preconnect" href="{base}"><link rel="stylesheet" href="{base}/remote.css">
            <link rel="preconnect" href="{secure}"><link rel="preload" as="image" href="{secure}/preload">
            <h1>プレビューの確認</h1><img src="Report_files/cat.svg"><p id="ready">フォルダの画像とスタイル</p>
            <a href="#end">目次</a><a href="{link}" target="_blank" ping="{base}/ping">ブラウザへ</a>
            <img src="{base}/picture"><iframe hidden src="{base}/frame"></iframe>
            <script src="Report_files/draw.js"></script>
            <script src="{base}/remote.js"></script>
            <script>
            fetch('{base}/script').catch(() => {{}});
            navigator.sendBeacon('{base}/beacon', 'trial');
            new Image().src = '{base}/dynamic';
            window.open('{base}/popup');
            setTimeout(() => location.assign('{base}/navigation'), 100);
            </script>
            <div style="height:600px"></div><a id="end" href="#top">先頭へ</a></html>"""
        page.write_text(html)
        originals = {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in site.rglob("*") if p.is_file()}
        project = work / "Shelf.xcodeproj"
        shutil.copytree(ROOT / project.name, project)
        shutil.copytree(ROOT / "Shelf", work / "Shelf")
        run = subprocess.run
        run(["/usr/bin/python3", ROOT / "tests/prepare.py", "web-preview", work / "Shelf"], check=True)
        # Turn the *copy's* unit test bundle into a UI runner. Neither product target nor signing rights change.
        pbx = project / "project.pbxproj"
        text = pbx.read_text().replace("dev.keimvm.Shelf;", "dev.keimvm.OkinekoPreviewTrial;")
        text = text.replace("com.apple.product-type.bundle.unit-test", "com.apple.product-type.bundle.ui-testing")
        text = text.replace('BUNDLE_LOADER = "$(TEST_HOST)";', 'TEST_TARGET_NAME = Shelf;')
        text = text.replace('TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Okineko.app/Contents/MacOS/Okineko";', '')
        pbx.write_text(text)
        source = work / "ShelfTests"
        source.mkdir()
        driver = (HERE / "PreviewUITests.swift").read_text()
        (source / "PreviewUITests.swift").write_text(driver.replace("TEST_PAGE", str(page)))
        build = ["xcodebuild", "-scheme", "Shelf", "-project", project, "-destination",
                 "platform=macOS,arch=arm64", "-derivedDataPath", work / "dd", "-parallel-testing-enabled", "NO"]
        run([*build, "-quiet", "build-for-testing"], check=True, timeout=180)
        # Xcode can grant a test host read access to the entire disk, masking the very denial we need.
        app = work / "dd/Build/Products/Debug/Okineko.app"
        query = ["codesign", "-d", "--entitlements", "-", "--xml", app]
        rights = plistlib.loads(subprocess.check_output(query))
        extra = "com.apple.security.temporary-exception.files.absolute-path.read-only"
        if extra in rights:
            del rights[extra]
            entitlements = work / "Test.entitlements"
            entitlements.write_bytes(plistlib.dumps(rights))
            run(["codesign", "--force", "--sign", "-", "--options", "runtime", "--entitlements", entitlements, app],
                check=True)
        assert rights["com.apple.security.app-sandbox"] and rights["com.apple.security.network.client"]
        assert plistlib.loads(subprocess.check_output(query)) == rights
        result = run([*build, "-resultBundlePath", work / "Preview.xcresult", "test-without-building"], timeout=420,
                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (output / "xcodebuild.log").write_text(result.stdout)
        for line in result.stdout.splitlines():
            if any(marker in line for marker in ("error:", "Test Case ", "Added attachment", "WEB_PREVIEW_CLICK")):
                print(line, flush=True)
        print("Automatic:", server.hits, "Browser:", browser.hits, flush=True)
        if (work / "Preview.xcresult").exists():
            run(["xcrun", "xcresulttool", "export", "attachments", "--path", work / "Preview.xcresult",
                 "--output-path", output / "screens"], check=True)
        server.shutdown()
        browser.shutdown()
        result.check_returncode()
        assert all((p.read_bytes(), p.stat().st_mtime_ns) == expected for p, expected in originals.items())
        assert not server.hits
        requests = [urlsplit(hit) for hit in browser.hits if hit not in ("TCP", "/favicon.ico")]
        assert len(requests) == 1 and requests[0].path == "/clicked"
        assert parse_qs(requests[0].query) == {"ids[]": ["A|B"], "q": ["100%"], "u": ["a b"]}
        click = re.search(r"WEB_PREVIEW_CLICK ([0-9.]+)", result.stdout)
        assert click and browser.first >= float(click[1]), "クリック前の接続を確認してください。"
        print("PASS")


if __name__ == "__main__":
    main()
