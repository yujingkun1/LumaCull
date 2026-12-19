"""Synthetic JPEG proofs. No photos or preferences outside the test profile."""
from __future__ import annotations

import os
import tempfile
import time
import unittest
from pathlib import Path
from threading import Event
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PIL import Image, ImageChops, ImageColor, ImageDraw
from PySide6.QtWidgets import QApplication, QFileDialog

import contactsheet
from contact_ui import ContactDialog
import engine


class ContactSheetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt = QApplication.instance() or QApplication([])

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.source = root / "原片"
        self.out = root / "成片"
        self.source.mkdir()
        self.out.mkdir()
        env = patch.dict(os.environ, LUMACULL_TEST_HOME=str(root / "profile"))
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(engine.clear_cache)
        for n in range(21):
            exif = Image.Exif()
            exif[274] = 6 if n == 1 else 1
            img = Image.new("RGB", (400, 200), "#224466")
            draw = ImageDraw.Draw(img)
            draw.rectangle((0, 0, 40, 199), fill="red")
            draw.rectangle((360, 0, 399, 199), fill="blue")
            img.save(self.source / f"DSC_{n}.JPG", quality=99, exif=exif)
        (self.source / "DSC_0.NEF").write_bytes(b"paired raw")
        (self.source / "DSC_20.MOV").write_bytes(b"video")
        self.shots = engine.scan(self.source)
        self.photos = [s for s in self.shots if s.kind == "photo"]
        self.video = next(s for s in self.shots if s.kind == "video")
        self.ratings = {self.photos[0].id: 5}

    def test_scope_filter_pair_and_display_order(self):
        self.assertEqual(len(self.photos), 21)
        self.assertEqual(len(self.photos[0].files), 2)
        first, second, third = self.photos[:3]
        marks = {first.id: (-1, 0), third.id: (1, 4), self.video.id: (1, 0), self.photos[-1].id: (1, 0)}
        scopes = contactsheet.scopes(self.shots, [third, second, self.video, first],
                                     {first.id, second.id, self.video.id}, marks)
        self.assertEqual(scopes[0][1], [second])
        self.assertEqual(scopes[1][1], [third, self.photos[-1]])
        self.assertEqual(scopes[2][1], [third, second])
        with self.assertRaises(ValueError):
            contactsheet.export(self.shots, {}, self.out)
        self.assertEqual(list(self.out.iterdir()), [])

    def test_aspect_orientation_no_cropping_names_ratings_and_page_labels(self):
        page, issues = contactsheet.render(self.photos, self.ratings)
        self.assertFalse(issues)
        self.assertEqual(page.size, contactsheet.A4)
        tile = ImageColor.getrgb(contactsheet.TILE)
        self.assertEqual(page.getpixel((200, 310)), tile)
        self.assertGreater(page.getpixel((145, 530))[0], 245)
        self.assertGreater(page.getpixel((625, 530))[2], 245)
        self.assertEqual(page.getpixel((710, 500)), tile)
        self.assertGreater(page.getpixel((960, 320))[0], 245)
        self.assertGreater(page.getpixel((960, 750))[2], 245)
        self.assertEqual(page.getpixel((632, 821)), ImageColor.getrgb(contactsheet.GOLD))
        paper = ImageColor.getrgb(contactsheet.PAPER)
        for box in ((210, 785, 458, 845), (1850, 140, 2355, 220), (128, 3370, 800, 3440)):
            crop = page.crop(box)
            self.assertIsNotNone(ImageChops.difference(crop, Image.new("RGB", crop.size, paper)).getbbox())
        page.close()

    def test_multi_page_dpi_and_exclusive_output(self):
        previous = self.out / "LumaCull-Contact-001.jpg"
        previous.write_bytes(b"existing")
        originals = {p: p.read_bytes() for p in self.source.iterdir()}
        updates = []
        report = contactsheet.export(self.photos, self.ratings, self.out, progress=lambda n, t: updates.append((n, t)))
        self.assertEqual((len(report.pages), report.printed, report.errors), (2, 21, []))
        self.assertEqual(updates, [(n, 21) for n in range(1, 22)])
        self.assertEqual(previous.read_bytes(), b"existing")
        self.assertEqual(originals, {p: p.read_bytes() for p in self.source.iterdir()})
        self.assertNotIn(previous, report.pages)
        for path in report.pages:
            with Image.open(path) as jpeg:
                self.assertEqual(jpeg.format, "JPEG")
                self.assertEqual(jpeg.size, (2480, 3508))
                self.assertEqual(jpeg.info["dpi"], (300, 300))
                self.assertTrue(jpeg.info["icc_profile"])
                self.assertFalse(jpeg.getexif())

    def test_stop_discards_partial_sheet_and_reports_unreadable_slots(self):
        stop = Event()
        self.photos[0].files[0].write_bytes(b"changed")
        report = contactsheet.export(self.photos, {}, self.out, capacity=12, stop=stop,
                                      progress=lambda n, total: stop.set() if n == 13 else None)
        self.assertTrue(report.stopped)
        self.assertEqual(report.printed, 11)
        self.assertEqual(len(report.pages), 1)
        self.assertEqual(len(report.errors), 1)
        self.assertIn("DSC_0.JPG", report.errors[0])
        self.assertEqual(list(self.out.iterdir()), report.pages)
        empty = contactsheet.export(self.photos[:1], {}, self.out)
        self.assertFalse(empty.pages)
        self.assertEqual(len(empty.errors), 1)

    def test_write_failure_cleans_up_incomplete_jpeg(self):
        def fail(image, stream, *args, **kwargs):
            stream.write(b"partial")
            raise OSError("disk full")

        with patch.object(Image.Image, "save", fail):
            result = contactsheet.export(self.photos[:1], {}, self.out)
        self.assertFalse(list(self.out.iterdir()))
        self.assertFalse(result.pages)
        self.assertIn("disk full", result.errors[0])

    def test_dialog_paging_select_scope_and_export(self):
        def wait(predicate):
            limit = time.monotonic() + 15
            while time.monotonic() < limit:
                self.qt.processEvents()
                if predicate():
                    return
                time.sleep(.01)
            self.fail("sheet UI timeout")

        scopes = contactsheet.scopes(self.shots, self.photos, set(), {})
        dialog = ContactDialog(None, scopes, self.ratings)
        dialog.show()
        try:
            self.assertFalse(dialog.radios[0].isEnabled())
            self.assertTrue(dialog.radios[2].isChecked())
            self.assertEqual(dialog.pages, 2)
            dialog.layout_menu.setCurrentIndex(1)
            self.assertEqual(dialog.capacity, 12)
            dialog.next.click()
            self.assertEqual(dialog.page, 2)
            wait(lambda: not dialog.sample.pixmap().isNull())
            dialog.previous.click()
            wait(lambda: not dialog.sample.pixmap().isNull())
            with patch.object(QFileDialog, "getExistingDirectory", return_value=str(self.out)):
                dialog.go.click()
                wait(lambda: not dialog.running)
            self.assertFalse(dialog.errors)
            self.assertEqual(len(list(self.out.iterdir())), 2)
            self.assertTrue(dialog.reveal.isVisible())
        finally:
            dialog.reject()
            dialog.worker.pool.shutdown(wait=True)
            dialog.deleteLater()
            self.qt.processEvents()


if __name__ == "__main__":
    unittest.main()
