"""Local, disposable fixtures for grading, JPEG output and the live Qt workflow."""
import io
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

import numpy as np
from PIL import Image, ImageCms
from PySide6.QtCore import Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication, QFileDialog, QMessageBox

import colorlab
import engine
import frames


def _pattern(size=(850, 460)):
    x = np.linspace(0, 255, size[0], dtype=np.uint8)
    y = np.linspace(0, 255, size[1], dtype=np.uint8)
    rgb = np.empty((size[1], size[0], 3), dtype=np.uint8)
    rgb[..., 0], rgb[..., 1], rgb[..., 2] = x, y[:, None], x[::-1]
    return Image.fromarray(rgb)


class ColorLabTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.out = self.root / "导出"
        self.out.mkdir()
        self.image = _pattern()
        exif = Image.Exif()
        exif[274] = 6
        exif[272] = "Nikon Z 6"
        exif[271] = "NIKON CORPORATION"
        exif[306] = "2025:01:02 12:34:56"
        self.image.save(self.root / "DSC_0001.JPG", quality=97, exif=exif,
                        icc_profile=ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
        (self.root / "DSC_0001.NEF").write_bytes(b"paired RAW stays untouched")
        self.image.save(self.root / "DSC_0002.png")
        self.shots = engine.scan(self.root)
        self.presets = colorlab.looks()

    def test_settings_and_local_recommendations(self):
        self.assertGreaterEqual(len(self.presets), 14)
        self.assertEqual(len(self.presets), len({look["id"] for look in self.presets}))
        for p in self.presets:
            self.assertEqual(colorlab._params(p["params"]), p["params"])
            self.assertTrue(p["lesson"])
            if p["id"] != "neutral":
                self.assertTrue(p["url"].startswith("https://"))
        indexed = {p["id"]: p for p in self.presets}
        dark = colorlab.guide(Image.new("RGB", (80, 80), (14, 15, 22)), {"portrait": True}, self.presets)
        self.assertEqual(len(set(dark.ids)), 3)
        self.assertIn("portrait", indexed[dark.ids[0]]["tags"])
        self.assertGreater(dark.suggestion["shadows"], 0)
        self.assertGreaterEqual(len(dark.tips), 2)
        self.assertEqual(len(dark.histogram), 64)
        self.assertEqual(max(dark.histogram), 1)
        bright = colorlab.guide(Image.new("RGB", (80, 80), "white"), {"landscape": True}, self.presets)
        self.assertIn("landscape", indexed[bright.ids[0]]["tags"])
        self.assertLess(bright.suggestion["highlights"], 0)

    def test_grade_strength_monochrome_and_tiling(self):
        original = np.asarray(self.image)
        self.assertTrue(np.array_equal(colorlab.render(self.image, {}), original))
        g = {"ev": 1.9, "saturation": -100, "highlights": -25}
        self.assertTrue(np.array_equal(colorlab.render(self.image, g, 0), original))
        result = np.asarray(colorlab.render(self.image, g))
        self.assertTrue(np.array_equal(result[:, :, 0], result[:, :, 2]))
        self.assertTrue(np.array_equal(result, colorlab._apply(original, colorlab._params(g), 1.)))
        half = np.asarray(colorlab.render(self.image, g, 0.5)).astype(float)
        expected = (result.astype(float) + original.astype(float)) / 2
        self.assertLessEqual(float(np.max(np.abs(half - expected))), 1.)
        self.assertTrue(np.array_equal(np.asarray(self.image), original))

    def test_new_srgb_files_keep_orientation_pair_and_existing_files(self):
        shot = self.shots[0]
        inputs = [p.read_bytes() for p in shot.files]
        old = self.out / "DSC_0001-风景.jpg"
        old.write_bytes(b"untouched")
        first = colorlab.save(shot, {"warmth": 18}, 0.7, "风景", self.out)
        second = colorlab.save(shot, {}, 1., "风景", self.out)
        self.assertNotEqual(first, second)
        self.assertEqual(old.read_bytes(), b"untouched")
        with Image.open(first) as photo:
            self.assertEqual(photo.size, self.image.size[::-1])
            self.assertEqual(photo.format, "JPEG")
            profile = ImageCms.ImageCmsProfile(io.BytesIO(photo.info["icc_profile"]))
            self.assertIn("srgb", ImageCms.getProfileName(profile).lower())
        self.assertEqual([p.read_bytes() for p in shot.files], inputs)
        shot.files[0].write_bytes(b"changed after indexing")
        with self.assertRaises(ValueError):
            colorlab.save(shot, {}, 1., "stale", self.out)
        self.assertEqual(len(list(self.out.iterdir())), 3)

    def test_parameter_frames_work_alone_and_with_grading(self):
        shot = self.shots[0]
        self.assertGreaterEqual(len(frames.DESIGNS), 9)
        for grade in ({}, {"saturation": -100}):
            path = colorlab.save(shot, grade, 1., "相机", self.out, "signature")
            with Image.open(path) as photo:
                self.assertGreater(photo.height, self.image.width)
                self.assertGreaterEqual(photo.width, self.image.height)

    def test_qt_latest_edit_compare_and_batch(self):
        app = QApplication.instance() or QApplication([])

        def wait(predicate):
            until = time.monotonic() + 12
            while time.monotonic() < until:
                app.processEvents()
                if predicate():
                    return
                time.sleep(0.008)
            self.fail("Timed out waiting for the background preview or export")

        dialog = colorlab.ColorLab(None, self.shots[0], self.shots, {"portrait": True})
        dialog.show()
        try:
            wait(lambda: dialog.recommendation and not dialog.cards["mist"].icon().isNull())
            self.assertTrue(dialog.batch.isVisible())
            dialog.cards["mist"].click()
            for value in range(-50, 23):
                dialog.adjustments["warmth"].slider.setValue(value)
            wait(lambda: not dialog.timer.isActive() and not dialog.rendering)
            self.assertEqual(dialog.grade["warmth"], 22)
            self.assertNotEqual(dialog.viewer.before, dialog.viewer.after)
            dialog.adjustments["warmth"].slider.restored.emit()
            self.assertEqual(dialog.grade["warmth"], dialog.current["params"]["warmth"])
            dialog.show_mode("split")
            QTest.keyPress(dialog.cards["mist"], Qt.Key.Key_Space)
            self.assertTrue(dialog.viewer.held)
            QTest.keyRelease(dialog.cards["mist"], Qt.Key.Key_Space)
            self.assertFalse(dialog.viewer.held)
            dialog.frame_menu.setCurrentIndex(dialog.frame_menu.findData("signature"))
            wait(lambda: not dialog.viewer.framed.isNull())
            self.assertEqual(dialog.viewer.mode, "after")
            frame_height = dialog.viewer.framed.height()
            dialog.configure.click()
            self.assertTrue(dialog.field_box.isVisible())
            dialog.toggles["camera"].click()
            self.assertFalse(dialog._fields()["camera"])
            self.assertTrue(dialog._fields()["brand"])
            QTest.keyClicks(dialog.texts["location"], "Hong Kong")
            dialog.texts["author"].setText("拾光")
            dialog.texts["caption"].setText("海边的傍晚")
            self.assertEqual(dialog._fields()["location"], "Hong Kong")
            self.assertFalse(dialog.viewer.held)
            wait(lambda: dialog.viewer.framed.height() > frame_height)
            expected = dialog.viewer.framed.size().toTuple()
            with patch.object(QFileDialog, "getExistingDirectory", return_value=str(self.out)), \
                 patch.object(QMessageBox, "question", return_value=QMessageBox.StandardButton.Ok), \
                 patch.object(QMessageBox, "warning") as warning:
                dialog.batch.click()
                wait(lambda: not dialog.exporting)
                warning.assert_not_called()
            self.assertEqual(len(list(self.out.glob("*.jpg"))), 2)
            with Image.open(next(self.out.glob("DSC_0001-*.jpg"))) as exported:
                self.assertEqual(exported.size, expected)
        finally:
            dialog.reject()
            dialog.deleteLater()
            app.processEvents()


if __name__ == "__main__":
    unittest.main()
