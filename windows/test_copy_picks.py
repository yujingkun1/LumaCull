"""Real review dialog and background copy with disposable originals and profile."""
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PIL import Image
from PySide6.QtCore import QTimer
from PySide6.QtWidgets import QApplication, QFileDialog

import app
import engine


class PickCopyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt = QApplication.instance() or QApplication([])

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.media, self.out = self.root / "原片", self.root / "副本"
        self.out.mkdir()
        (self.media / "相机").mkdir(parents=True)
        for name in ("相机/DSC_1.JPG", "DSC_2.JPG", "DSC_3.JPG", "DSC_4.JPG"):
            Image.new("RGB", (180, 120), "orange").save(self.media / name)
        (self.media / "相机/DSC_1.NEF").write_bytes(b"nef")
        (self.media / "clip.mp4").write_bytes(b"synthetic video")
        self.originals = {p: p.read_bytes() for p in self.media.rglob("*") if p.is_file()}
        profile = self.root / "profile"
        for context in [patch.dict(os.environ, LUMACULL_TEST_HOME=str(profile)), patch.object(app, "HOME", profile)]:
            context.start()
            self.addCleanup(context.stop)
        self.addCleanup(engine.clear_cache)
        window = self.window = app.Window()
        self.addCleanup(self.close_window)
        window.root = self.media
        window.shots = engine.scan(self.media)
        window.items = {s.id: s for s in window.shots}
        self.keys = {s.name: s.id for s in window.shots}
        self.before = {self.keys[n]: (1, 4) for n in ("DSC_1", "DSC_2", "clip")}
        self.before[self.keys["DSC_4"]] = (-1, 0)
        window.marks = self.before.copy()
        window.workspace.setCurrentIndex(1)
        window.shelf("pick")
        window.raw_only.setChecked(True)
        window.refresh()
        window.resize(1010, 640)
        window.show()
        self.qt.processEvents()
        self.assertTrue(window.copy_picks_button.isVisible())
        self.assertEqual(list(window.pos), [self.keys["DSC_1"]])

    def close_window(self):
        self.window.close()
        for pool in self.window.work.pools.values():
            pool.shutdown(wait=True, cancel_futures=True)
        self.window.deleteLater()
        self.qt.processEvents()
        self.assertEqual(self.originals, {p: p.read_bytes() for p in self.media.rglob("*") if p.is_file()})

    def wait(self):
        limit = time.monotonic() + 10
        while self.window.io:
            self.qt.processEvents()
            self.assertLess(time.monotonic(), limit)
            time.sleep(.01)

    def dialog(self):
        dialog = app.PickCopyDialog(self.window)
        dialog.show()
        self.addCleanup(dialog.close)
        with patch.object(QFileDialog, "getExistingDirectory", return_value=str(self.out)):
            dialog.choose.click()
        return dialog

    def test_default_includes_hidden_video_and_preserves_pairs_ratings_marks(self):
        dlg = self.dialog()
        self.assertTrue(dlg.everything.isChecked())
        self.assertEqual(set(s.id for s in dlg.rows), {self.keys[n] for n in ("DSC_1", "DSC_2", "clip")})
        self.assertIn("4 个原片文件", dlg.summary.text())
        self.assertIn("视频 1 段", dlg.details.text())
        self.assertIn("RAW 配对 1 组", dlg.details.text())
        dlg.create.click()
        dlg.new_name.setText("首选")
        dlg.xmp.setChecked(True)
        dlg.confirm.click()
        self.wait()
        target = self.out / "首选"
        for path in ("相机/DSC_1.JPG", "相机/DSC_1.NEF", "DSC_2.JPG", "clip.mp4"):
            self.assertEqual((target / path).read_bytes(), (self.media / path).read_bytes())
        self.assertEqual(len([p for p in target.rglob("*") if p.is_file()]), 5)
        self.assertIn('xmp:Rating="4"', (target / "相机/DSC_1.xmp").read_text(encoding="utf-8"))
        self.assertEqual(self.window.marks, self.before)

    def test_filtered_only_and_collision_skips_whole_pair(self):
        dlg = self.dialog()
        dlg.filtered.click()
        self.assertEqual(len(dlg.rows), 1)
        dlg.confirm.click()
        self.wait()
        self.assertEqual({p.name for p in self.out.rglob("*") if p.is_file()}, {"DSC_1.JPG", "DSC_1.NEF"})
        (self.out / "相机/DSC_1.JPG").unlink()
        existing = self.out / "相机/DSC_1.NEF"
        existing.write_bytes(b"existing")
        dlg = self.dialog()
        dlg.filtered.click()
        with patch.object(self.window, "warn") as warn:
            dlg.confirm.click()
            self.wait()
            warn.assert_called_once()
        self.assertEqual(existing.read_bytes(), b"existing")
        self.assertFalse((existing.parent / "DSC_1.JPG").exists())

    def test_existing_rating_sidecar_skips_the_whole_rated_pair(self):
        folder = self.out / "相机"
        folder.mkdir()
        old = folder / "DSC_1.XMP"
        old.write_bytes(b"existing rating")
        dlg = self.dialog()
        dlg.xmp.setChecked(True)
        with patch.object(self.window, "warn") as warn:
            dlg.confirm.click()
            self.wait()
            self.assertIn("XMP", warn.call_args.args[0])
        self.assertEqual(list(folder.iterdir()), [old])
        self.assertEqual(old.read_bytes(), b"existing rating")
        self.assertTrue((self.out / "clip.mp4").exists())
        self.assertEqual(self.window.marks, self.before)

    def test_new_folder_is_deferred_and_guarded(self):
        dlg = self.dialog()
        dlg.create.click()
        for name in ("..", "../outside", "C:\\outside", "CON", "bad:name"):
            dlg.new_name.setText(name)
            dlg.confirm.click()
            self.assertTrue(dlg.isVisible())
            self.assertFalse(self.window.io)
        dlg.new_name.setText("取消")
        dlg.cancel.click()
        self.assertEqual(list(self.out.iterdir()), [])
        self.assertEqual(self.window.marks, self.before)

    def test_modal_rechecks_changes_even_if_count_is_unchanged(self):
        def review():
            dialog = self.qt.activeModalWidget()
            try:
                dialog.choose.click()
                self.window.mark(-1, keys=[self.keys["DSC_2"]])
                self.window.mark(1, keys=[self.keys["DSC_3"]])
                dialog.confirm.click()
                checks.append(dialog.isVisible() and not self.window.io and not list(self.out.iterdir()))
                dialog.confirm.click()
            finally:
                if dialog.isVisible():
                    dialog.reject()

        checks = []
        QTimer.singleShot(30, review)
        with patch.object(QFileDialog, "getExistingDirectory", return_value=str(self.out)):
            self.window.copy_picks_button.click()
        self.wait()
        self.assertEqual(checks, [True])
        self.assertTrue((self.out / "DSC_3.JPG").exists())
        self.assertFalse((self.out / "DSC_2.JPG").exists())


if __name__ == "__main__":
    unittest.main()
