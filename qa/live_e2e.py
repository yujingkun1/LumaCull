"""Verify live sessions against the desktop app and two real browser engines.

Install windows/requirements.txt and Node Playwright with WebKit + Chromium.
    python -B qa/live_e2e.py windows
    python -B qa/live_e2e.py mac --scratch-path /tmp/luma-test-build
Optional --engine webkit, --engine chromium, or --protocol-only.
Use --large for the separate 5,000-photo test with two simultaneous clients.
Prefer ffmpeg with libx264 for a seekable video fixture. Only a disposable
profile, synthetic images and a loopback listener are used.
"""
import argparse
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from http.client import HTTPConnection
from pathlib import Path
from urllib.parse import urlsplit

import cv2
import numpy as np
from PIL import Image

QA = Path(__file__).resolve().parent
PROJECT = QA.parent
NAMES = ["DSC_1.JPG", "DSC_2.JPG", "DSC_10.JPG", "DSC_20.MP4"]


def fixtures(folder):
    folder.mkdir()
    rgb = np.empty((1600, 2400, 3), np.uint8)
    rgb[..., 0] = np.linspace(0, 255, 2400)
    rgb[..., 1] = np.linspace(0, 255, 1600)[:, None]
    for index, name in enumerate(NAMES[:3]):
        rgb[..., 2] = 90 * index
        exif = Image.Exif()
        exif[274] = 6 if index == 1 else 1
        exif[315] = "fixture-only-exif"
        Image.fromarray(rgb).save(folder / name, quality=90, exif=exif)
    (folder / "DSC_2.NEF").write_bytes(b"synthetic raw companion")
    (folder / "DSC_2.xmp").write_bytes(b"synthetic sidecar")
    video = folder / NAMES[-1]
    if shutil.which("ffmpeg"):
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x240:r=15",
                        "-t", "4", "-c:v", "libx264", "-movflags", "+faststart", video], check=True)
        (folder.parent / "h264").touch()
    else:
        writer = cv2.VideoWriter(str(video), cv2.VideoWriter_fourcc(*"mp4v"), 15, (320, 240))
        assert writer.isOpened()
        for n in range(60):
            writer.write(np.full((240, 320, 3), (80, n * 3, 150), np.uint8))
        writer.release()
    assert video.stat().st_size > 2048


def snapshot(folder):
    return {p.name: (p.stat().st_mtime_ns, p.stat().st_ino, hashlib.sha256(p.read_bytes()).digest())
            for p in folder.iterdir()}


def wait_for(check, process, timeout=10):
    end = time.monotonic() + timeout
    while not check():
        if process.poll() is not None or time.monotonic() > end:
            raise RuntimeError("Desktop peer stopped or timed out")
        time.sleep(.04)


def scanned_url(root):
    """Decode the actual app-generated QR. Never follow a non-loopback link."""
    data = np.frombuffer((root / "qr.png").read_bytes(), np.uint8)
    gray = cv2.imdecode(data, cv2.IMREAD_GRAYSCALE)
    # QR render scale varies by desktop screen density. Include a quiet
    # zone when reading a high-density capture outside the surrounding panel.
    for width in (400, 512, 740):
        image = cv2.resize(gray, (width, width), interpolation=cv2.INTER_NEAREST)
        image = cv2.copyMakeBorder(image, 60, 60, 60, 60, cv2.BORDER_CONSTANT, value=255)
        decoded = cv2.QRCodeDetector().detectAndDecode(image)[0]
        if not decoded:
            decoded = cv2.QRCodeDetectorAruco().detectAndDecode(image)[0]
        if decoded:
            break
    assert decoded and decoded == (root / "url.txt").read_text().strip(), "QR did not match displayed URL"
    url = urlsplit(decoded)
    assert url.scheme == "http" and url.netloc == f"127.0.0.1:{url.port}" and url.port
    assert not url.query and not url.fragment and url.path.endswith("/") and len(url.path) >= 32
    (root / "scanned-url.txt").write_text(decoded)
    return url


class Peer:
    def __init__(self, root, process):
        self.root, self.process = root, process
        self.url = scanned_url(root)
        self.headers = {"X-LumaCull": "1", "Origin": "http://" + self.url.netloc}

    def command(self, text):
        target = self.root / "command.txt"
        assert not target.exists()
        stage = target.with_suffix(".tmp")
        stage.write_text(text)
        stage.replace(target)
        wait_for(lambda: not target.exists(), self.process)

    def request(self, route, status=200, method="GET", headers=None):
        conn = HTTPConnection("127.0.0.1", self.url.port, timeout=10)
        try:
            conn.request(method, self.url.path + route, headers=headers or {})
            response = conn.getresponse()
            data = response.read()
            expected = status if isinstance(status, tuple) else (status,)
            assert response.status in expected, (method, route, response.status, expected)
            assert "no-store" in response.getheader("Cache-Control", ""), route
            return data, response.headers
        finally:
            conn.close()

    def read(self, route):
        return json.loads(self.request(route)[0])

    def post(self, route, status=200):
        data, _ = self.request("mark/" + route, status, "POST", self.headers)
        return json.loads(data) if status == 200 else None

    def verify_stopped(self):
        try:
            self.request("catalog", (404, 410))
        except (ConnectionRefusedError, ConnectionResetError, BrokenPipeError):
            pass


@contextmanager
def desktop(root, args):
    for name in ("command.txt", "qr.png", "url.txt", "scanned-url.txt"):
        (root / name).unlink(missing_ok=True)
    env = dict(os.environ, LUMACULL_LIVE_QA=str(root), LUMACULL_TEST_HOME=str(root / "profile"),
               QT_QPA_PLATFORM="offscreen", PYTHONDONTWRITEBYTECODE="1")
    if args.platform == "mac":
        cmd = ["swift", "test", "--scratch-path", args.scratch_path or root / "swift",
               "-j", "4", "--filter", "liveHarness"]
    else:
        cmd = [sys.executable, "-B", QA / "live_windows.py"]
    log = root / "desktop.log"
    with log.open("wb") as out, subprocess.Popen(cmd, env=env, cwd=PROJECT, stdout=out, stderr=out) as proc:
        try:
            wait_for(lambda: (root / "url.txt").is_file() and (root / "qr.png").is_file(), proc, 180)
            peer = Peer(root, proc)
            yield peer
            peer.command("stop")
            assert proc.wait(timeout=15) == 0
            peer.verify_stopped()
        except BaseException:
            if proc.poll() is None:
                (root / "command.txt").write_text("stop")
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
            print(log.read_text(errors="replace")[-2500:], file=sys.stderr)
            raise


def media(peer):
    entries = peer.read("catalog")
    assert entries["title"] == "media"
    assert [s["name"] for s in entries["items"]] == NAMES
    for i, item in enumerate(entries["items"]):
        assert item["id"] == i and item["paired"] is (i == 1)
        assert item["kind"] == ("video" if i == 3 else "photo")
        assert (item["flag"], item["stars"]) == ("none", 0)
        data, headers = peer.request(f"thumb/{i}")
        assert headers.get_content_type() == "image/jpeg"
        with Image.open(io.BytesIO(data)) as pic:
            pic.load()
            assert pic.format == "JPEG"
    data, _ = peer.request("preview/1")
    assert b"fixture-only-exif" not in data
    with Image.open(io.BytesIO(data)) as pic:
        pic.load()
        assert pic.format == "JPEG" and pic.width < pic.height < 2400
    movie = (peer.root / "media" / NAMES[-1]).read_bytes()
    head, headers = peer.request("video/3", method="HEAD")
    assert not head and int(headers["Content-Length"]) == len(movie)
    assert headers["Accept-Ranges"] == "bytes"
    assert peer.request("video/3")[0] == movie
    for spec, start, stop in [("0-1", 0, 2), ("100-200", 100, 201), ("128-", 128, len(movie)),
                              ("-128", len(movie) - 128, len(movie))]:
        part, h = peer.request("video/3", 206, headers={"Range": "bytes=" + spec})
        assert part == movie[start:stop]
        assert h["Content-Range"] == f"bytes {start}-{stop - 1}/{len(movie)}"
    peer.request("video/3", 416, headers={"Range": f"bytes={len(movie)}-"})
    peer.request("preview/3", 404)
    peer.request("video/0", 404)
    print("QR scan, natural order, RAW pairing, JPEG rotation, poster and video ranges passed", flush=True)


def sync(peer):
    initial = peer.read("catalog")
    rev = initial["rev"]
    assert peer.read(f"changes/{rev}") == {"rev": rev, "items": []}
    for header in ({"Origin": peer.headers["Origin"]}, {"X-LumaCull": "1"}):
        peer.request("mark/1/flag/none/reject", (400, 403, 404), "POST", header)
    peer.request("mark/1/flag/none/reject", (404, 405))
    peer.post("1/stars/0/6", 404)
    peer.post("1/flag/none/delete", 404)
    assert peer.read("catalog") == initial
    row = {"id": 1, "flag": "reject", "stars": 0}
    assert peer.post("1/flag/none/reject") == row
    peer.command("review")
    try:
        peer.post("1/flag/reject/none", 423)
        peer.post("1/stars/0/3", 423)
    finally:
        peer.command("cancel")
    peer.command("stars 1 4")
    peer.post("1/stars/0/2", 409)
    delta = peer.read(f"changes/{rev}")
    assert delta["rev"] > rev and delta["items"][-1] == dict(row, stars=4)
    assert peer.post("1/flag/reject/pick") == dict(row, flag="pick", stars=4)
    peer.command("undo")
    assert peer.read("catalog")["items"][1]["flag"] == "reject"
    peer.command("flag 1 none")
    peer.command("stars 1 0")
    assert peer.read("catalog")["items"] == initial["items"]
    print("Two-way sync, stale conflict, review lock, undo and mark-only protections passed", flush=True)


def large(root, args):
    folder = root / "media"
    folder.mkdir()
    samples = []
    for index in range(5):
        data = io.BytesIO()
        Image.new("RGB", (360, 240), (48 + index * 27, 60 + index * 32, 108 + index * 31)).save(data, "JPEG")
        samples.append(data.getvalue())
    for number in range(1, 5001):
        jpg = folder / f"相册 {number}.JPG"
        jpg.write_bytes(samples[number % len(samples)])
        if not number % 2:
            jpg.with_suffix(".NEF").write_bytes(b"synthetic raw")
    before = snapshot(folder)
    try:
        with desktop(root, args) as peer:
            items = peer.read("catalog")["items"]
            assert len(items) == 5000 and sum(s["paired"] for s in items) == 2500
            assert items[-1]["name"] == "相册 5000.JPG"
            subprocess.run(["node", QA / "live_browser.cjs", root, "--large"], check=True, timeout=120)
            last = peer.read("catalog")["items"][-1]
            assert (last["stars"], last["flag"]) == (5, "reject")
    finally:
        assert snapshot(folder) == before, "The originals changed"
    print(args.platform, "passed two simultaneous phones, 5,000 photos and 7,500 unchanged source files")


def run(root, args):
    folder = root / "media"
    fixtures(folder)
    before = snapshot(folder)
    try:
        with desktop(root, args) as peer:
            media(peer)
            sync(peer)
            if not args.protocol_only:
                subprocess.run(["node", QA / "live_browser.cjs", root, *(args.engine or [])], check=True, timeout=180)
            assert peer.post("1/flag/none/reject")["flag"] == "reject"
            peer.post("1/stars/0/5")
            final = peer.read("catalog")["items"]
            old_path = peer.url.path
        with desktop(root, args) as reopened:
            assert reopened.url.path != old_path
            assert reopened.read("catalog")["items"] == final
    finally:
        assert snapshot(folder) == before, "The originals or sidecar changed"
    print(args.platform, "passed stop, fresh URL, saved state and unchanged files")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("mac", "windows"))
    parser.add_argument("--engine", choices=("webkit", "chromium"), action="append")
    parser.add_argument("--scratch-path", type=Path)
    parser.add_argument("--protocol-only", action="store_true")
    parser.add_argument("--large", action="store_true", help="Exercise 5,000 photos with two simultaneous browsers")
    args = parser.parse_args()
    if args.large and (args.protocol_only or args.engine):
        parser.error("--large requires both browsers")
    if not __debug__:
        raise SystemExit("Assertions must be enabled")
    with tempfile.TemporaryDirectory(prefix="lumacull-live-") as temp:
        (large if args.large else run)(Path(temp).resolve(), args)
