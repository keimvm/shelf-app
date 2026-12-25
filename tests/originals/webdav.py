"""A WebDAV server on localhost whose replies can be delayed, stalled or refused. macOS writes to it only if it can lock files."""
from email.utils import formatdate
from functools import wraps
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote, urlparse
from xml.sax.saxutils import escape
import threading
import time
import uuid


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, root, port=0, writable=False):
        self.root = Path(root).resolve()
        self.writable = writable
        self.delay = 0
        self.flowing = threading.Event()
        self.flowing.set()
        self.log = []
        super().__init__(("127.0.0.1", port), Handler)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def handle_error(self, request, client_address):
        pass


def request(answer, writes=False):
    """Holds a request back as the server is told to, and answers it with the file that it is about."""
    @wraps(answer)
    def method(self):
        self.server.log.append((time.time(), self.command, unquote(self.path)))
        time.sleep(self.server.delay)
        self.server.flowing.wait()
        self.read_body()
        path = self.file(self.path)
        if path is None or writes and not self.server.writable:
            return self.reply(403)
        answer(self, path)
    return method


def writing(answer):
    return request(answer, writes=True)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def file(self, url):
        """None for everything outside the folder, also where `..` or a symbolic link leads there."""
        path = (self.server.root / unquote(urlparse(url).path).strip("/")).resolve()
        return path if path.is_relative_to(self.server.root) else None

    def read_body(self):
        self.body = b""
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            while size := int(self.rfile.readline().split(b";")[0], 16):
                self.body += self.rfile.read(size)
                self.rfile.readline()
            self.rfile.readline()
        else:
            self.body = self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def reply(self, code, body=b"", **headers):
        self.send_response(code)
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    @request
    def do_OPTIONS(self, path):
        if self.server.writable:
            return self.reply(200, DAV="1, 2", Allow="OPTIONS, GET, HEAD, PROPFIND, PUT, DELETE, MOVE, LOCK, UNLOCK")
        self.reply(200, DAV="1", Allow="OPTIONS, GET, HEAD, PROPFIND")

    @request
    def do_GET(self, path):
        if not path.is_file():
            return self.reply(404)
        data = path.read_bytes()
        self.reply(200, data, Content_Type="application/octet-stream",
                   Last_Modified=formatdate(path.stat().st_mtime, usegmt=True))

    do_HEAD = do_GET

    @request
    def do_PROPFIND(self, path):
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

    @writing
    def do_PUT(self, path):
        code = 204 if path.exists() else 201
        path.write_bytes(self.body)
        self.reply(code)

    @writing
    def do_DELETE(self, path):
        if not path.is_file():
            return self.reply(404)
        path.unlink()
        self.reply(204)

    @writing
    def do_MOVE(self, path):
        target = self.file(self.headers["Destination"])
        if target is None:
            return self.reply(403)
        if not path.exists():
            return self.reply(404)
        path.replace(target)
        self.reply(204)

    @writing
    def do_LOCK(self, path):
        """Gives every lock that is asked for. Only this Mac writes here."""
        path.touch()
        token = "opaquelocktoken:" + str(uuid.uuid4())
        body = ('<?xml version="1.0" encoding="utf-8"?><D:prop xmlns:D="DAV:"><D:lockdiscovery><D:activelock>'
                "<D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>0</D:depth>"
                f"<D:timeout>Second-600</D:timeout><D:locktoken><D:href>{token}</D:href></D:locktoken>"
                "</D:activelock></D:lockdiscovery></D:prop>").encode()
        self.reply(200, body, Content_Type='text/xml; charset="utf-8"', Lock_Token=f"<{token}>")

    @writing
    def do_UNLOCK(self, path):
        self.reply(204)
