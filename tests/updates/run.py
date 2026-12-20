#!/usr/bin/env python3
"""Serve two isolated copies of the Release app to test a real Sparkle update."""
from functools import partial
from http.server import HTTPServer, SimpleHTTPRequestHandler
from pathlib import Path
import os
import plistlib
import subprocess
import tempfile
import uuid


def run(*args):
    subprocess.run(args, check=True)


os.chdir(Path(__file__).resolve().parents[2])
app = Path(subprocess.check_output(["scripts/build.sh"], text=True).strip())
tools = Path("build/DerivedData.noindex/SourcePackages/artifacts/sparkle/Sparkle/bin")
work = Path(tempfile.mkdtemp(prefix="updates.", dir=Path("build").resolve()))
bundle_id = "dev.keimvm.UpdateTrial." + uuid.uuid4().hex
updates = work / "updates"
updates.mkdir()
server = HTTPServer(("127.0.0.1", 0), partial(SimpleHTTPRequestHandler, directory=str(updates)))
url = f"http://127.0.0.1:{server.server_port}/"

# A disposable key. Neither the test server nor the signing tools need the real signing key.
public_key, secret = subprocess.check_output(["swift", "-e", """
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString())
print(key.rawRepresentation.base64EncodedString())
"""]).splitlines()

entitlements = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app]))
entitlements["com.apple.security.temporary-exception.mach-lookup.global-name"] = [
    bundle_id + "-spks", bundle_id + "-spki"
]
ent = work / "trial.plist"
ent.write_bytes(plistlib.dumps(entitlements))


def copy_app(folder, version):
    target = work / folder / app.name
    run("ditto", app, target)
    info = target / "Contents/Info.plist"
    values = plistlib.loads(info.read_bytes())
    values.update(CFBundleIdentifier=bundle_id, CFBundleName="Okineko 検証",
                  CFBundleVersion=str(version), CFBundleShortVersionString=f"1.0.{version}",
                  SUFeedURL=url + "appcast.xml", SUPublicEDKey=public_key.decode(),
                  NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
    info.write_bytes(plistlib.dumps(values))
    run("codesign", "--force", "--sign", "-", "--options", "runtime", "--entitlements", ent, target)
    run("codesign", "--verify", "--deep", "--strict", target)
    return target


old = copy_app("installed", 1)
new = copy_app("payload", 2)
(new.parent / "Applications").symlink_to("/Applications")
run("hdiutil", "create", "-quiet", "-volname", "OkinekoTest", "-fs", "HFS+", "-srcfolder",
    new.parent, "-format", "UDZO", updates / "Okineko.dmg")
subprocess.run([tools / "generate_appcast", "--ed-key-file", "-", "--download-url-prefix", url, updates],
               input=secret + b"\n", check=True)
del secret
print(f"{bundle_id}\n{work}", flush=True)
run("open", "-gn", old, "--args", "-newShelfHotKey", "{}", "-shakeEnabled", "NO")
try:
    server.serve_forever()
except KeyboardInterrupt:
    server.server_close()
    run("codesign", "--verify", "--deep", "--strict", old)
    run("diff", "--no-dereference", "-qr", new, old)
    print("更新先と配布した新版の内容が一致しました。")
