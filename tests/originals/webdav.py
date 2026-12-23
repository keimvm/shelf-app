"""A read-only WebDAV server on localhost whose replies can be delayed, stalled or refused."""
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote
from xml.sax.saxutils import escape
import threading
import time


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, root, port=0):
        self.root = Path(root)
        self.delay = 0
        self.flowing = threading.Event()
        self.flowing.set()
        self.log = []
        super().__init__(("127.0.0.1", port), Handler)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def handle_error(self, request, client_address):
        pass


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def gate(self):
        self.server.log.append((time.time(), self.command, unquote(self.path)))
        time.sleep(self.server.delay)
        self.server.flowing.wait()
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        return self.server.root / unquote(self.path).strip("/")

    def reply(self, code, body=b"", **headers):
        self.send_response(code)
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_OPTIONS(self):
        self.gate()
        self.reply(200, DAV="1", Allow="OPTIONS, GET, HEAD, PROPFIND")

    def do_GET(self):
        path = self.gate()
        if not path.is_file():
            return self.reply(404)
        data = path.read_bytes()
        self.reply(200, data, Content_Type="application/octet-stream",
                   Last_Modified=formatdate(path.stat().st_mtime, usegmt=True))

    do_HEAD = do_GET

    def do_PROPFIND(self):
        path = self.gate()
        if not path.exists():
            return self.reply(404)
        paths = [path]
        if path.is_dir() and self.headers.get("Depth", "1") != "0":
            paths += sorted(path.iterdir())
        rows = []
        for item in paths:
            info = item.stat()
            href = "/" + quote(str(item.relative_to(self.server.root))) if item != self.server.root else "/"
            kind = "<D:collection/>" if item.is_dir() else ""
            created = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(info.st_birthtime))
            rows.append(f"<D:response><D:href>{escape(href)}</D:href><D:propstat><D:prop>"
                        f"<D:resourcetype>{kind}</D:resourcetype><D:creationdate>{created}</D:creationdate>"
                        f"<D:getlastmodified>{formatdate(info.st_mtime, usegmt=True)}</D:getlastmodified>"
                        f"<D:getcontentlength>{0 if item.is_dir() else info.st_size}</D:getcontentlength>"
                        f"</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")
        body = ('<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">' + "".join(rows)
                + "</D:multistatus>").encode()
        self.reply(207, body, Content_Type='text/xml; charset="utf-8"')
