"""Real loopback HTTP, Qt and synthetic originals only. Never share a LAN interface in tests."""
import io
import json
import os
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PIL import Image
from PySide6.QtCore import QEvent, QTimer, Qt
from PySide6.QtGui import QKeyEvent
from PySide6.QtWidgets import QApplication

import app
import engine
import live_session
import phone_ui


def request(session, route, method="GET", headers=None, body=None):
    client = HTTPConnection(session.host, session.port, timeout=8)
    try:
        client.request(method, session.prefix + route, headers=headers or {}, body=body)
        response = client.getresponse()
        assert "no-store" in response.getheader("Cache-Control", "")
        return response.status, response.read(), response.headers
    finally:
        client.close()


def edit(session, route):
    return request(session, "mark/" + route, "POST",
                   {"Origin": f"http://{session.authority}", "X-LumaCull": "1"})


def fixtures(root):
    gallery = root / "图库"
    gallery.mkdir()
    exif = Image.Exif()
    exif[274] = 6
    exif[315] = "private-fixture"
    Image.new("RGB", (2400, 1200), "navy").save(gallery / "D_2.JPG", exif=exif)
    (gallery / "D_2.NEF").write_bytes(b"synthetic raw")
    Image.new("RGB", (200, 200), "purple").save(gallery / "D_10.JPG")
    (gallery / "D_2.xmp").write_bytes(b"local only")
    return gallery


class ServiceTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.folder = fixtures(self.root)
        self.video = self.folder / "movie.MP4"
        self.video.write_bytes(bytes(range(256)) * 2048)
        self.shots = engine.scan(self.folder)
        self.calls = []

    def serve(self, **options):
        session = live_session.LiveSession("127.0.0.1", 8, self.folder, self.shots, {}, self.calls.append,
                                           port=0, **options)
        self.addCleanup(session.wait_for_readers)
        self.addCleanup(session.close)
        return session

    def test_static_manifest_names_only_pairing_and_revision_history(self):
        s = self.serve()
        status, html, headers = request(s, "")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Referrer-Policy"], "same-origin")
        self.assertIn(b"live.js", html)
        self.assertEqual(request(s, "live.html")[1], html)
        for name in ("live.js", "live.css", "icon-192.png"):
            self.assertEqual(request(s, name)[0], 200)
        for name in ("index.html", "app.js", "sw.js", "thumb/D_2.JPG", "preview/999",
                     "video/0", "preview/2", "changes/-1", "catalog?path=x", "mark/0/flag/none/reject"):
            self.assertEqual(request(s, name)[0], 404)
        raw = request(s, "catalog")[1]
        self.assertNotIn(str(self.root).encode(), raw)
        catalog = json.loads(raw)
        self.assertEqual(catalog["title"], "图库")
        self.assertEqual([s["name"] for s in catalog["items"]], ["D_2.JPG", "D_10.JPG", "movie.MP4"])
        self.assertTrue(catalog["items"][0]["paired"])
        self.assertEqual(catalog["rev"], 0)
        self.assertEqual(request(s, "changes/1")[0], 409)
        s.catalog.sync({self.shots[0].id: (1, 0)})
        s.catalog.sync({self.shots[0].id: (1, 4), self.shots[1].id: (-1, 1)})
        diff = json.loads(request(s, "changes/0")[1])
        self.assertEqual(diff["rev"], 2)
        self.assertEqual(diff["items"], [{"id": 0, "flag": "pick", "stars": 4},
                                         {"id": 1, "flag": "reject", "stars": 1}])
        self.assertEqual(json.loads(request(s, "changes/2")[1])["items"], [])

    def test_no_request_body_and_only_same_origin_compare_and_set(self):
        s = self.serve()
        route = "mark/0/flag/none/pick"
        headers = {"Origin": "http://" + s.authority, "X-LumaCull": "1"}
        for forbidden in ({}, {"Origin": headers["Origin"]}, {"X-LumaCull": "1"},
                          dict(headers, Origin="null"), dict(headers, Origin="https://" + s.authority)):
            self.assertEqual(request(s, route, "POST", forbidden)[0], 403)
        self.assertEqual(request(s, route, "POST", headers, b"payload")[0], 400)
        for invalid in ("0/stars/0/6", "0/flag/pick/delete", "0/flag/pick/reject/extra", "0/delete", "-1/stars/1/2"):
            self.assertEqual(edit(s, invalid)[0], 404)
        self.assertFalse(self.calls)

    def test_preview_is_oriented_stripped_and_does_not_survive_replacement(self):
        s = self.serve()
        for route, length in (("thumb/0", 576), ("preview/0", 2048)):
            code, data, headers = request(s, route)
            self.assertEqual((code, headers["Content-Type"]), (200, "image/jpeg"))
            self.assertNotIn(b"private-fixture", data)
            with Image.open(io.BytesIO(data)) as photo:
                self.assertEqual(photo.size, (length//2, length))
                self.assertFalse(photo.getexif())
        (self.folder / "D_2.NEF").write_bytes(b"replaced")
        for route in ("thumb/0", "preview/0"):
            self.assertEqual(request(s, route)[0], 404)
        self.assertEqual(edit(s, "0/stars/0/3")[0], 404)
        self.assertFalse(self.calls)

    def test_moved_folder_link_is_not_a_media_source(self):
        s = self.serve()
        moved = self.root / "moved"
        self.folder.rename(moved)
        try:
            self.folder.symlink_to(moved, target_is_directory=True)
        except OSError:
            self.skipTest("creating directory links unavailable")
        for route in ("thumb/0", "preview/0", "video/2"):
            self.assertEqual(request(s, route)[0], 404)

    def test_video_range_head_full_read_and_changed_source(self):
        s = self.serve()
        source = self.video.read_bytes()
        code, data, headers = request(s, "video/2", "HEAD")
        self.assertEqual((code, data, headers["Accept-Ranges"]), (200, b"", "bytes"))
        self.assertEqual(headers["Content-Length"], str(len(source)))
        self.assertEqual(request(s, "video/2")[1], source)
        for spec, expected in (("0-1", source[:2]), ("131057-131080", source[131057:131081]),
                               ("-400", source[-400:]), ("987-", source[987:])):
            code, data, fields = request(s, "video/2", headers={"Range": "bytes="+spec})
            self.assertEqual((code, data), (206, expected))
            self.assertIn("/" + str(len(source)), fields["Content-Range"])
        for spec in ("-0", "-", "0-1,3-4", "11-7", str(len(source))+"-"):
            self.assertEqual(request(s, "video/2", headers={"Range": "bytes="+spec})[0], 416)
        self.video.write_bytes(b"different file")
        self.assertEqual(request(s, "video/2")[0], 404)

    def test_expiry_invalidates_even_an_already_queued_edit(self):
        s = self.serve(lifetime=.9)
        with ThreadPoolExecutor(1) as pool:
            future = pool.submit(edit, s, "1/flag/none/reject")
            self.assertTrue(s.closed.wait(3))
            self.assertFalse(s.active)
            self.assertTrue(self.calls)
            self.assertFalse(self.calls[0].pending)
            try:
                self.assertNotEqual(future.result()[0], 200)
            except (OSError, ConnectionError):
                pass
        with self.assertRaises(OSError):
            request(s, "catalog")


class DesktopTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt = QApplication.instance() or QApplication([])

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.folder = fixtures(self.root)
        profile = self.root / "test-home"
        for context in [patch.dict(os.environ, LUMACULL_TEST_HOME=str(profile)), patch.object(app, "HOME", profile)]:
            context.start()
            self.addCleanup(context.stop)
        self.addCleanup(engine.clear_cache)
        self.pool = ThreadPoolExecutor(2)
        self.addCleanup(self.pool.shutdown)
        self.window = app.Window()
        self.addCleanup(self.close_window)
        self.window.open(self.folder)
        self.wait(lambda: not self.window.scanning and not self.window.meta_running)
        self.shot = self.window.shots[0]

    def close_window(self):
        self.window.close()
        for pool in self.window.work.pools.values():
            pool.shutdown(wait=True, cancel_futures=True)
        self.window.deleteLater()
        self.qt.processEvents()

    def wait(self, ready):
        deadline = time.monotonic() + 12
        while not ready():
            self.qt.processEvents()
            if time.monotonic() > deadline:
                self.fail("Qt operation timed out")
            time.sleep(.006)
        self.qt.processEvents()

    def press(self, letter, modifiers=Qt.KeyboardModifier.NoModifier, repeat=False):
        key = getattr(Qt.Key, "Key_" + letter.upper())
        event = QKeyEvent(QEvent.Type.KeyPress, key, modifiers, letter, repeat, 1)
        with patch.object(QApplication, "focusWidget", return_value=self.window):
            return self.window.eventFilter(self.window, event)

    def test_shortcut_advance_and_clear_without_touching_stars(self):
        w = self.window
        w.select(self.shot)
        w.advance.setChecked(True)
        w.mark(stars=5)
        self.assertTrue(self.press("a"))
        self.assertEqual(w.marks[self.shot.id], (1, 5))
        second = w.current
        self.assertNotEqual(second, self.shot.id)
        for letter in "asdpxu":
            self.press(letter, repeat=True)
        self.assertEqual(w.marks.get(second, (0, 0)), (0, 0))
        self.press("s")
        self.assertEqual(w.marks[second], (-1, 0))
        self.assertFalse(w.slides.isActive())
        w.select(self.shot)
        self.press("d")
        self.assertEqual(w.current, self.shot.id)
        self.assertEqual(w.marks[self.shot.id], (0, 5))

    def test_slideshow_from_grid_and_legacy_keys(self):
        w = self.window
        w.select(self.shot)
        w.advance.setChecked(False)
        shift = Qt.KeyboardModifier.ShiftModifier
        self.press("s", shift)
        self.assertTrue(w.viewing and w.slides.isActive())
        self.press("s", shift, repeat=True)
        self.assertTrue(w.slides.isActive())
        self.press("s", shift)
        self.assertFalse(w.slides.isActive())
        self.assertEqual(w.marks.get(self.shot.id, (0, 0)), (0, 0))
        for letter, flag in zip("pxuasd", [1, -1, 0, 1, -1, 0]):
            self.press(letter)
            self.assertEqual(w.marks[self.shot.id][0], flag)

    def remote(self, session, path):
        future = self.pool.submit(edit, session, path)
        self.wait(future.done)
        return future.result()

    def test_sync_conflict_busy_undo_and_rescan_shutdown(self):
        window = self.window
        s = window.start_live("127.0.0.1", 8, port=0)
        key = self.shot.id
        self.assertEqual(self.remote(s, "0/flag/none/pick")[0], 200)
        self.assertEqual(window.marks[key], (1, 0))
        window.mark(stars=3, keys=[key])
        self.assertEqual(self.remote(s, "0/stars/0/1")[0], 409)
        code, body, _ = self.remote(s, "0/flag/pick/reject")
        self.assertEqual((code, json.loads(body)), (200, {"id": 0, "flag": "reject", "stars": 3}))
        window.review()
        response = []
        def locked():
            try:
                response.append(request(s, "mark/0/flag/reject/none", "POST",
                                        {"Origin": "http://" + s.authority, "X-LumaCull": "1"})[0])
            finally:
                self.qt.activeModalWidget().reject()
        QTimer.singleShot(20, locked)
        window.trash_dialog()
        self.assertEqual(response, [423])
        self.assertTrue(all(p.is_file() for p in self.shot.files))
        window.undo_mark()
        self.assertEqual(window.marks[key], (1, 3))
        self.assertEqual(json.loads(request(s, "changes/0")[1])["items"][0]["flag"], "pick")
        window.reload()
        self.assertTrue(s.closed.is_set())
        self.wait(lambda: not window.scanning)
        self.assertEqual(window.marks[key], (1, 3))
        self.assertIsNone(window.live)

    def test_qr_can_be_hidden_and_stop_button_invalidates_old_link(self):
        window = self.window
        window.show()
        start = window.start_live
        with patch.object(phone_ui, "interfaces", return_value=[("测试", "127.0.0.1", 8)]), \
             patch.object(window, "start_live", side_effect=lambda host, bits: start(host, bits, port=0)):
            dlg = phone_ui.PhoneDialog(window, can_import=True, desktop=window)
            dlg.show()
            self.assertIsNone(window.live)
            dlg.share_button.click()
            self.qt.processEvents()
            s = window.live
            self.assertEqual(dlg.link.text(), s.url)
            dlg.dismiss.click()
            self.assertTrue(s.active and window.live_bar.isVisible())
            self.assertEqual(request(s, "catalog")[0], 200)
            window.live_stop.click()
            self.assertTrue(s.closed.is_set())
            self.assertIsNone(window.live)
            with self.assertRaises(OSError):
                request(s, "catalog")
            dlg.deleteLater()

    def test_recycle_worker_starts_after_network_is_closed(self):
        window = self.window
        s = window.start_live("127.0.0.1", 8, port=0)
        window.mark(-1, keys=[self.shot.id])
        window.review()
        stopped = []

        def mock_trash(rows, root, progress):
            stopped.append(s.closed.is_set() and not s.active)
            return [], []

        with patch.object(engine, "trash", mock_trash):
            window.process([self.shot])
            self.wait(lambda: not window.io)
        self.assertEqual(stopped, [True])
        self.assertTrue(all(p.exists() for p in self.shot.files))
        self.assertIsNone(window.live)


if __name__ == "__main__":
    unittest.main()
