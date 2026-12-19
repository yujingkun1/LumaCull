"""Temporary local-only entry point to the bundled mobile app. No file browser or upload API."""
from __future__ import annotations

import ipaddress
import secrets
import selectors
import socket
import sys
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path

import qrcode
from PIL import Image

PORT = 49382
LIFETIME = 30 * 60
MAX_CLIENTS = 24
HEADER_LIMIT = 8192
CLIENT_SECONDS = 4
PRIVATE = tuple(ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
WEB = (Path(__file__).resolve().parent / "web" if getattr(sys, "frozen", False)
       else Path(__file__).resolve().parents[1] / "mobile" / "web")
ASSETS = {
    "index.html": "text/html; charset=utf-8",
    "app.css": "text/css; charset=utf-8",
    "app.webmanifest": "application/manifest+json",
    **dict.fromkeys(("app.js", "looks.js", "platform.js", "render.js", "media.js", "sw.js",
                     "vendor/exifr.js", "vendor/fflate.js"), "text/javascript; charset=utf-8"),
    **dict.fromkeys(("icon-192.png", "icon-512.png", "apple-touch-icon.png"), "image/png"),
    **dict.fromkeys(("vendor/exifr.LICENSE.txt", "vendor/fflate.LICENSE.txt"), "text/plain; charset=utf-8"),
}
POLICY = ("default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
          "img-src 'self' blob: data:; media-src 'self' blob: data:; worker-src 'self' blob:; "
          "manifest-src 'self'; connect-src 'self' blob:; base-uri 'none'; frame-ancestors 'none'; "
          "form-action 'none'")


def private_ipv4(text):
    try:
        ip = ipaddress.IPv4Address(text)
        return any(ip in block for block in PRIVATE)
    except ValueError:
        return False


def qr_code(url):
    """Build a pixel-aligned QR with a four-module quiet zone entirely offline."""
    code = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_Q, border=4)
    code.add_data(url, optimize=0)
    code.make(fit=True)
    matrix = code.get_matrix()
    n = len(matrix)
    raw = bytes(0 if bit else 255 for row in matrix for bit in row)
    side = max(1, 256 // n) * n
    with Image.frombytes("L", (n, n), raw) as image:
        return image.resize((side, side), Image.Resampling.NEAREST)


def _response(status, body=b"", mime="text/plain"):
    allow = "Allow: GET\r\n" if status.startswith("405") else ""
    return (f"HTTP/1.1 {status}\r\n{allow}Content-Type: {mime}\r\nContent-Length: {len(body)}\r\n"
            "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
            "Referrer-Policy: no-referrer\r\nCross-Origin-Resource-Policy: same-origin\r\n"
            f"Content-Security-Policy: {POLICY}\r\n\r\n").encode("ascii") + body


def _bundle(prefix):
    # Preload a small, explicit manifest. Request bytes never become filesystem paths.
    assets = {}
    for name, mime in ASSETS.items():
        path = WEB / name
        if path.resolve(strict=True) != path or not path.is_file() or path.stat().st_size > 4 * 1024 * 1024:
            raise ValueError("内置手机网页不完整，请重新解压安装包")
        assets[(prefix + name).encode("ascii")] = _response("200 OK", path.read_bytes(), mime)
    assets[prefix.encode("ascii")] = assets[(prefix + "index.html").encode("ascii")]
    return assets


@dataclass
class _Client:
    deadline: float
    incoming: bytearray = field(default_factory=bytearray)
    outgoing: memoryview | None = None


class Session:
    """One bounded socket loop with no DNS lookup and no process-wide network exposure."""

    def __init__(self, host, prefix, *, port=PORT, lifetime=LIFETIME):
        loopback = host == "127.0.0.1" and port == 0  # isolated local tests, never listed by the picker
        if not (private_ipv4(host) or loopback) or not 1 <= prefix <= 32:
            raise ValueError("请选择已连接的局域网 IPv4 地址")
        self.network = ipaddress.IPv4Network((host, prefix), strict=False)
        self.prefix = f"/{secrets.token_hex(16)}/"
        self.assets = _bundle(self.prefix)
        self.stopping = threading.Event()
        self.closed = threading.Event()
        self._loopback = loopback
        lifetime = min(LIFETIME, max(0, lifetime))
        self._until = time.monotonic() + lifetime
        self._wall_until = time.time() + lifetime
        self.host = host
        self._listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            if sys.platform == "win32":
                self._listener.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
            else:
                self._listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            self._listener.bind((host, port))
            self._listener.listen(MAX_CLIENTS)
            self._listener.setblocking(False)
            self.port = self._listener.getsockname()[1]
            self.authority = f"{host}:{self.port}"
            self.url = f"http://{self.authority}{self.prefix}"
            self._thread = threading.Thread(target=self._serve, name="phone-web", daemon=True)
            self._thread.start()
        except Exception:
            self._listener.close()
            raise

    @property
    def remaining(self):
        return max(0, min(self._until - time.monotonic(), self._wall_until - time.time()))

    def close(self):
        self.stopping.set()
        self._thread.join()

    def _reply(self, data):
        if len(data) > HEADER_LIMIT:
            return _response("431 Request Header Fields Too Large")
        head, _, body = data.partition(b"\r\n\r\n")
        first, *headers = head.split(b"\r\n")
        parts = first.split(b" ")
        if len(parts) != 3 or parts[2] not in (b"HTTP/1.0", b"HTTP/1.1"):
            return _response("400 Bad Request")
        if parts[0] != b"GET":
            return _response("405 Method Not Allowed")
        host = []
        for header in headers:
            key, colon, value = header.partition(b":")
            if not colon or key.strip() != key:
                return _response("400 Bad Request")
            key = key.lower()
            if key == b"host":
                host.append(value.strip())
            if key == b"transfer-encoding" or (key == b"content-length" and value.strip() != b"0"):
                return _response("400 Bad Request")
        if body or host != [self.authority.encode("ascii")]:
            return _response("400 Bad Request")
        return self.assets.get(parts[1]) or _response("404 Not Found")

    @staticmethod
    def _drop(selector, sock):
        selector.unregister(sock)
        sock.close()

    def _accept(self, selector):
        try:
            conn, (address, _) = self._listener.accept()
        except OSError:
            return
        if (len(selector.get_map()) > MAX_CLIENTS or ipaddress.IPv4Address(address) not in self.network
                or not (private_ipv4(address) or self._loopback and address == self.host)):
            conn.close()
            return
        conn.setblocking(False)
        selector.register(conn, selectors.EVENT_READ, _Client(time.monotonic() + CLIENT_SECONDS))

    def _service(self, selector, sock, client):
        if client.outgoing is None:
            data = sock.recv(HEADER_LIMIT + 1 - len(client.incoming))
            if not data:
                return self._drop(selector, sock)
            client.incoming.extend(data)
            if len(client.incoming) > HEADER_LIMIT or b"\r\n\r\n" in client.incoming:
                client.outgoing = memoryview(self._reply(bytes(client.incoming)))
                selector.modify(sock, selectors.EVENT_WRITE, client)
        else:
            sent = sock.send(client.outgoing)
            client.outgoing = client.outgoing[sent:]
            if not client.outgoing or not sent:
                self._drop(selector, sock)

    def _serve(self):
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(self._listener, selectors.EVENT_READ)
                try:
                    while not self.stopping.is_set() and self.remaining:
                        for key, _ in selector.select(min(.08, self.remaining)):
                            if self.stopping.is_set() or not self.remaining:
                                break
                            if key.data is None:
                                self._accept(selector)
                            elif time.monotonic() >= key.data.deadline:
                                self._drop(selector, key.fileobj)
                            else:
                                try:
                                    self._service(selector, key.fileobj, key.data)
                                except BlockingIOError:
                                    pass
                                except OSError:
                                    self._drop(selector, key.fileobj)
                        for key in list(selector.get_map().values()):
                            if key.data and time.monotonic() >= key.data.deadline:
                                self._drop(selector, key.fileobj)
                finally:
                    for key in list(selector.get_map().values()):
                        key.fileobj.close()
        finally:
            self._listener.close()
            self.closed.set()
