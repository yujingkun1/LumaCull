"""A temporary read-only media server with a narrow desktop mark/ratings API.

Only the desktop thread changes ratings. Network workers get a frozen file inventory,
a revisioned copy of the marks and a queued callback, never the application database.
"""
from __future__ import annotations

from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from contextlib import suppress
from dataclasses import dataclass, field
import io
import json
import os
import re
import socket
import threading
import time

import engine
from phone_session import CLIENT_SECONDS, HEADER_LIMIT, LIFETIME, MAX_CLIENTS, Session, _response

PORT = 49383
CHUNK = 128 * 1024
CACHE_BYTES = 32 * 1024 * 1024
FLAGS = {-1: "reject", 0: "none", 1: "pick"}
CODES = {v: k for k, v in FLAGS.items()}
STATIC = {"live.html": "text/html; charset=utf-8", "live.css": "text/css; charset=utf-8",
          "live.js": "text/javascript; charset=utf-8", "icon-192.png": "image/png"}
VIDEO = {"mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
         "mkv": "video/x-matroska", "avi": "video/x-msvideo", "wmv": "video/x-ms-wmv",
         "mpg": "video/mpeg", "mpeg": "video/mpeg", "ts": "video/mp2t", "mts": "video/mp2t",
         "m2ts": "video/mp2t", "3gp": "video/3gpp"}
MISSING = _response("404 Not Found")
BUSY = _response("423 Locked")
CONFLICT = _response("409 Conflict")
GONE = _response("410 Gone")
ID = re.compile(rb"0|[1-9][0-9]{0,9}")


def _json(obj):
    return _response("200 OK", json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8"),
                     "application/json; charset=utf-8")


def _decision(index, mark):
    return {"id": index, "flag": FLAGS[mark[0]], "stars": mark[1]}


class Catalog:
    """A single last-change revision per item suffices even if several edits occurred between polls."""
    def __init__(self, title, shots, marks):
        self.title = title
        self.shots = tuple(shots)
        self.indices = {s.id: i for i, s in enumerate(self.shots)}
        self.marks = [marks.get(s.id, (0, 0)) for s in self.shots]
        self.rev = 0
        self.edited = [0] * len(self.shots)
        self.lock = threading.Lock()
        self.encoding = threading.Lock()
        self.cached = None

    def sync(self, changes):
        with self.lock:
            revision = self.rev + 1
            for key, mark in changes.items():
                index = self.indices.get(key)
                if index is not None and self.marks[index] != mark:
                    self.marks[index] = mark
                    self.edited[index] = revision
                    self.rev = revision
                    self.cached = None

    def catalog(self):
        # Large catalogs are encoded once per revision, outside the GUI-facing lock.
        with self.encoding:
            with self.lock:
                if self.cached is not None:
                    return self.cached
                revision, marks = self.rev, self.marks.copy()
            rows = [dict(_decision(i, marks[i]), name=s.files[0].name, kind=s.kind, paired=len(s.files) == 2)
                    for i, s in enumerate(self.shots)]
            data = _json({"title": self.title, "rev": revision, "items": rows})
            with self.lock:
                if revision == self.rev:
                    self.cached = data
            return data

    def changes(self, since):
        with self.lock:
            if since > self.rev:
                return CONFLICT
            revision = self.rev
            latest = [] if since == revision else [(i, self.marks[i]) for i, r in enumerate(self.edited) if r > since]
        return _json({"rev": revision, "items": [_decision(i, state) for i, state in latest]})


@dataclass
class Edit:
    session: LiveSession
    index: int
    field: int
    expected: int
    value: int
    deadline: float = field(default_factory=lambda: time.monotonic() + 4)
    ready: threading.Event = field(default_factory=threading.Event)
    reply: bytes = BUSY

    @property
    def pending(self):
        return (not self.ready.is_set() and time.monotonic() < self.deadline and self.session.active
                and not self.session.read_only.is_set())

    def finish(self, state=None, *, stale=False, missing=False):
        if state is not None:
            self.reply = _json(_decision(self.index, state))
        elif stale:
            self.reply = CONFLICT
        elif missing:
            self.reply = MISSING
        self.ready.set()


def byte_range(header, length):
    """Parse one inclusive HTTP byte range. Multiple ranges and unsatisfiable ranges are refused."""
    if header is None:
        return 0, length
    parts = re.fullmatch(rb"bytes=([0-9]{0,20})-([0-9]{0,20})", header, re.IGNORECASE)
    if not parts or length <= 0:
        raise ValueError()
    start, end = parts.groups()
    if not start:
        if not end or not int(end):
            raise ValueError()
        return max(0, length-int(end)), length
    first = int(start)
    stop = min(length, int(end) + 1) if end else length
    if first >= stop:
        raise ValueError()
    return first, stop


class LiveSession(Session):
    manifest = STATIC
    entry = "live.html"
    referrer = "same-origin"

    def __init__(self, host, prefix, root, shots, marks, dispatch, *, port=PORT, lifetime=LIFETIME):
        self.root = engine._root(root)
        self.root_stat = self.root.lstat()
        self.catalog = Catalog(self.root.name, shots, marks)
        self.dispatch = dispatch
        self.read_only = threading.Event()
        self._cache = OrderedDict()
        self._cache_size = 0
        self._cache_lock = threading.Lock()
        self._decoders = threading.BoundedSemaphore(2)
        self._streams = threading.BoundedSemaphore(4)
        self._connections = set()
        self._lock = threading.Lock()
        self._pool = ThreadPoolExecutor(max_workers=MAX_CLIENTS, thread_name_prefix="share")
        super().__init__(host, prefix, port=port, lifetime=lifetime)

    @property
    def active(self):
        return not self.stopping.is_set() and not self.closed.is_set() and self.remaining > 0

    def wait_for_readers(self):
        # Called on the I/O worker before the desktop moves files to the Windows Recycle Bin.
        self._pool.shutdown(wait=True, cancel_futures=True)

    def verify(self, shot):
        if not self.active or not os.path.samestat(self.root.lstat(), self.root_stat):
            raise ValueError()
        if self.root.resolve(strict=True) != self.root:
            raise ValueError()
        return engine._verify(shot, self.root)[0]

    def _mark(self, index, path, headers):
        if (headers.get(b"x-lumacull") != b"1"
                or headers.get(b"origin") != f"http://{self.authority}".encode("ascii")):
            return _response("403 Forbidden")
        if self.read_only.is_set():
            return BUSY
        field_name, old, new = path
        if field_name == b"flag":
            try:
                command = Edit(self, index, 0, CODES[old.decode("ascii")], CODES[new.decode("ascii")])
            except (KeyError, UnicodeError):
                return MISSING
        elif field_name == b"stars" and re.fullmatch(rb"[0-5]", old) and re.fullmatch(rb"[0-5]", new):
            command = Edit(self, index, 1, int(old), int(new))
        else:
            return MISSING
        self.verify(self.catalog.shots[index])
        if not command.pending:
            return BUSY
        self.dispatch(command)
        while command.pending:
            if command.ready.wait(.05):
                break
        if not command.ready.is_set():
            # An edit waiting in Qt's event queue must not run after a timeout or a review lock.
            command.finish()
        return command.reply

    def _photo(self, index, preview):
        shot = self.catalog.shots[index]
        if preview and shot.kind != "photo":
            return MISSING
        key = index, preview
        self.verify(shot)
        with self._cache_lock:
            if key in self._cache:
                self._cache.move_to_end(key)
                return self._cache[key]
        while not self._decoders.acquire(timeout=.1):
            if not self.active:
                return GONE
        try:
            self.verify(shot)
            # Avoid the shared disk thumbnail cache; served bytes live only for this session.
            with engine.preview(shot, 2048 if preview else 576) as image:
                image.info.clear()
                out = io.BytesIO()
                image.save(out, "JPEG", quality=90 if preview else 83)
            self.verify(shot)
            data = _response("200 OK", out.getvalue(), "image/jpeg")
            with self._cache_lock:
                if key not in self._cache:
                    self._cache[key] = data
                    self._cache_size += len(data)
                    while self._cache_size > CACHE_BYTES:
                        self._cache_size -= len(self._cache.popitem(last=False)[1])
            return data
        finally:
            self._decoders.release()

    def _video(self, conn, index, method, headers):
        shot = self.catalog.shots[index]
        if shot.kind != "video":
            return MISSING
        stamp = self.verify(shot)[0]
        size, requested = stamp[2], headers.get(b"range")
        extra = "Accept-Ranges: bytes\r\n"
        try:
            first, stop = byte_range(requested, size)
        except ValueError:
            return _response("416 Range Not Satisfiable", extra=extra+f"Content-Range: bytes */{size}\r\n")
        status = "200 OK"
        if requested is not None:
            status = "206 Partial Content"
            extra += f"Content-Range: bytes {first}-{stop-1}/{size}\r\n"
        source = shot.files[0]
        mime = VIDEO.get(source.suffix[1:].lower(), "application/octet-stream")
        response = _response(status, length=stop-first, mime=mime, extra=extra)
        if method == b"HEAD":
            return response
        if not self._streams.acquire(timeout=.25):
            return BUSY
        try:
            with source.open("rb", buffering=0) as stream:
                if engine._stamp(os.fstat(stream.fileno())) != stamp:
                    return MISSING
                self.verify(shot)
                stream.seek(first)
                # Once headers are sent, a short read or a changed file ends this connection.
                with suppress(OSError, ValueError):
                    conn.sendall(response)
                    left = stop-first
                    while left and self.active:
                        data = stream.read(min(CHUNK, left))
                        if not data or not self.active or engine._stamp(os.fstat(stream.fileno())) != stamp:
                            break
                        engine._verify_file(source, stamp)
                        conn.sendall(data)
                        left -= len(data)
            return None
        finally:
            self._streams.release()

    def _route(self, conn, data):
        request = self._parse(data)
        if isinstance(request, bytes):
            return request
        method, path, headers = request
        if not self.active:
            return GONE
        if method == b"GET" and path in self.assets:
            return self.assets[path]
        prefix = self.prefix.encode("ascii")
        if not path.startswith(prefix):
            return MISSING
        route = path[len(prefix):].split(b"/")
        if method == b"GET" and route == [b"catalog"]:
            return self.catalog.catalog()
        if len(route) < 2 or not ID.fullmatch(route[1]):
            return MISSING
        action, index = route[0], int(route[1])
        if action == b"changes" and len(route) == 2 and method == b"GET":
            return self.catalog.changes(index)
        if index >= len(self.catalog.shots):
            return MISSING
        if action == b"mark" and len(route) == 5 and method == b"POST":
            return self._mark(index, route[2:], headers)
        if len(route) == 2:
            if method == b"GET" and action in (b"preview", b"thumb"):
                return self._photo(index, action == b"preview")
            if method in (b"GET", b"HEAD") and action == b"video":
                return self._video(conn, index, method, headers)
        return MISSING

    def _handle(self, conn):
        try:
            deadline = time.monotonic() + CLIENT_SECONDS
            data = bytearray()
            while self.active and len(data) <= HEADER_LIMIT and b"\r\n\r\n" not in data:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return
                conn.settimeout(remaining)
                part = conn.recv(HEADER_LIMIT + 1 - len(data))
                if not part:
                    return
                data.extend(part)
            conn.settimeout(6)
            try:
                response = self._route(conn, bytes(data))
            except (OSError, ValueError, RuntimeError):
                response = MISSING
            if response and self.active:
                conn.sendall(response)
        except OSError:
            pass
        finally:
            with self._lock:
                self._connections.discard(conn)
            conn.close()

    def _serve(self):
        try:
            self._listener.settimeout(.06)
            while self.active:
                try:
                    conn, (address, _) = self._listener.accept()
                except socket.timeout:
                    continue
                if not self._allowed(address) or not self.active:
                    conn.close()
                    continue
                with self._lock:
                    if len(self._connections) >= MAX_CLIENTS:
                        conn.close()
                        continue
                    self._connections.add(conn)
                self._pool.submit(self._handle, conn)
        finally:
            self.stopping.set()
            self._listener.close()
            with self._lock:
                for sock in self._connections:
                    with suppress(OSError):
                        sock.shutdown(socket.SHUT_RDWR)
                    sock.close()
            self._pool.shutdown(wait=False, cancel_futures=True)
            self.closed.set()
