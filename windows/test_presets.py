"""Disposable cross-device, editor and direct export checks."""
from __future__ import annotations

import json
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PIL import Image
from PySide6.QtWidgets import QApplication, QInputDialog, QMessageBox, QFileDialog

import colorlab
import engine
import frames
import presets
from preset_ui import PresetDialog


class PresetsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt = QApplication.instance() or QApplication([])

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.output = self.root / "成片"
        self.output.mkdir()
        profile = patch.dict(os.environ, LUMACULL_TEST_HOME=str(self.root / "测试资料"))
        profile.start()
        self.addCleanup(profile.stop)
        self.library = presets.Library()
        self.path = self.root / "测试.json"
        self.options = dict.fromkeys(presets.FLAGS, True)
        self.options.update(date=False, lens=False, location="杭州", author="摄影者", caption="初夏的湖面")
        self.settings = presets.create("清晨", colorlab._params({"ev": -.32, "split": 20.5, "fade": 10}),
                                       .723, "signature", self.options, 1080, 77)

    def fixtures(self):
        for i, model in enumerate(["NIKON Z 8", "NIKON Z 7"]):
            exif = Image.Exif()
            exif[271] = "NIKON CORPORATION"
            exif[272] = model
            Image.new("RGB", (1200, 600), "olive").save(self.root / f"DSC_{i}.JPG", exif=exif)
        (self.root / "DSC_0.NEF").write_bytes(b"paired")
        return engine.scan(self.root)

    def wait(self, predicate):
        end = time.monotonic() + 12
        while time.monotonic() < end:
            self.qt.processEvents()
            if predicate():
                return
            time.sleep(.008)
        self.fail("preset preview/export timed out")

    def test_wire_format_privacy_and_no_overwrite(self):
        self.assertEqual(presets.RANGES, {k: info[1:3] for k, info in colorlab._CONTROLS.items()})
        presets.write(self.path, [self.settings])
        doc = json.loads(self.path.read_text(encoding="utf-8"))
        self.assertEqual(doc["format"], "LumaCullPresets")
        self.assertEqual(doc["version"], 1)
        imported, = presets.read(self.path)
        self.assertTrue(all(not imported["fields"][k] for k in presets.TEXTS))
        self.assertFalse(imported["fields"]["lens"])
        self.assertEqual(self.settings["fields"]["location"], "杭州")
        with self.assertRaises(FileExistsError):
            presets.write(self.path, [self.settings], hide_text=False)
        self.assertEqual(presets.read(self.path), [imported])
        path = self.root / "full.json"
        presets.write(path, [self.settings], hide_text=False)
        self.assertEqual(presets.read(path), [self.settings])

    def test_import_validation_and_transaction_rollback(self):
        p = self.settings
        doc = {"format": "LumaCullPresets", "version": 1, "presets": [p]}
        for replacement in [
            dict(frame="other"), dict(quality=101), dict(quality=True), dict(quality=60.0),
            dict(longEdge=False), dict(longEdge=1024), dict(name=" "), dict(name="x"*49),
            dict(id="{broken}"), dict(strength=-.1), dict(strength=float("nan")), dict(favorite=1),
            dict(grade=dict(p["grade"], ev=2.01)), dict(grade=dict(p["grade"], fade=-1)),
            dict(fields=dict(self.options, camera=1)), dict(fields=dict(self.options, caption="a\nb")),
            dict(fields=dict(self.options, author="a"*61)), dict(fields={}),
        ]:
            values = [p, dict(p, **replacement)]
            with self.subTest(changed=replacement):
                self.path.write_text(json.dumps(dict(doc, presets=values)), encoding="utf-8")
                with self.assertRaises(ValueError):
                    presets.read(self.path)
                with self.assertRaises(ValueError):
                    self.library.add(values)
                self.assertFalse(self.library.items())
        for bad in [dict(doc, version=True), dict(doc, version=2), dict(doc, presets=[]),
                    dict(doc, presets=[p]*501), dict(doc, format="other")]:
            self.path.write_text(json.dumps(bad), encoding="utf-8")
            with self.assertRaises(ValueError):
                presets.read(self.path)
        self.path.write_bytes(b" " * (presets.MAX_BYTES + 1))
        with self.assertRaises(ValueError):
            presets.read(self.path)

    def test_library_favorites_edit_duplicate_remove_and_stale_window(self):
        original = dict(self.settings, name="光"*48)
        first, second = self.library.add([original, original])
        self.assertEqual(len({first["id"], second["id"], original["id"]}), 3)
        self.assertEqual(second["name"], "光"*44 + " (2)")
        with self.assertRaises(ValueError):
            self.library.update(second, name=first["name"])
        new = self.library.update(second, favorite=True, name="星标", quality=100)
        self.assertEqual(presets.Library().items(), [new, first])
        with self.assertRaises(ValueError):
            self.library.remove(second)
        self.library.remove(new)
        self.assertEqual(presets.Library().items(), [first])

    def test_editor_exact_settings_and_manager(self):
        shots = self.fixtures()
        editor = colorlab.ColorLab(None, shots[0], shots, {})
        editor.show()
        try:
            self.wait(lambda: editor.recommendation)
            editor._apply_named(self.settings)
            self.assertEqual(dict(editor._snapshot("清晨"), id=self.settings["id"]), self.settings)
            editor.texts["caption"].setText("📷" * 91)
            self.assertEqual(editor.texts["caption"].text(), "📷"*90)
            editor._reset()
            with patch.object(QInputDialog, "getText", return_value=("初夏", True)):
                editor.save_new.click()
            p, = self.library.items()
            self.assertEqual(editor.named, p)
            self.assertEqual(p["name"], "初夏")
            editor.quality.setValue(88)
            with patch.object(QMessageBox, "question", return_value=QMessageBox.StandardButton.Yes):
                editor.update_named.click()
            self.assertEqual(self.library.items(), [dict(p, quality=88)])
            editor._select("neutral")
            self.assertIsNone(editor.named)
            dlg = PresetDialog(editor, self.library)
            dlg.show()
            dlg.copy.click()
            dlg.favorite.click()
            self.assertTrue(dlg.chosen()["favorite"])
            self.assertEqual(dlg.listing.currentRow(), 0)
            with patch.object(QInputDialog, "getText", return_value=("秋色", True)):
                dlg.rename.click()
            self.assertEqual(dlg.chosen()["name"], "秋色")
            dlg.search.setText("初夏")
            self.assertEqual(dlg.listing.count(), 1)
            with patch.object(QFileDialog, "getSaveFileName", return_value=(str(self.path), "JSON")):
                dlg.share.click()
            self.assertFalse(presets.read(self.path)[0]["fields"]["author"])
            with patch.object(QMessageBox, "question", return_value=QMessageBox.StandardButton.Yes), \
                 patch.object(QFileDialog, "getOpenFileName", return_value=(str(self.path), "")):
                dlg._import()
                self.assertEqual(len(self.library.items()), 3)
                dlg.remove.click()
            self.assertEqual(len(self.library.items()), 2)
            dlg.reject()
            dlg.deleteLater()
        finally:
            editor.reject()
            editor.deleteLater()
            self.qt.processEvents()

    def test_batch_scope_per_photo_metadata_edge_quality_and_collision(self):
        shots = self.fixtures()
        originals = {f: f.read_bytes() for shot in shots for f in shot.files}
        self.library.add([self.settings])
        preferences = Mock()
        preferences.read.return_value = ""
        dlg = PresetDialog(None, self.library, scopes=[("选择", shots[:1]), ("保留", shots)], preferences=preferences)
        dlg.show()
        try:
            self.assertTrue(dlg.sources[0].isChecked())
            dlg.sources[1].click()
            with patch.object(QFileDialog, "getExistingDirectory", return_value=str(self.output)) as picker, \
                 patch.object(frames, "render", wraps=frames.render) as compose, \
                 patch.object(QMessageBox, "warning") as warning:
                dlg.go.click()
                self.wait(lambda: dlg.worker is None)
                warning.assert_not_called()
                calls = compose.call_args_list
                self.assertEqual([c.args[2].id for c in calls], [s.id for s in shots])
                self.assertNotEqual(calls[0].args[3]["model"], calls[1].args[3]["model"])
                self.assertTrue(all(c.args[4] == self.options for c in calls))
                self.assertTrue(all(c.args[0].size == (1080, 540) for c in calls))
                paths = list(self.output.glob("*.jpg"))
                self.assertEqual(len(paths), 2)
                with Image.open(paths[0]) as encoded:
                    self.assertGreater(encoded.height, 540)
                    self.assertEqual(encoded.quantization[0][0], 7)  # IJG luminance table at JPEG quality 77
                dlg.sources[0].click()
                dlg._pin(str(self.output))
                preferences.set.assert_called_once_with("preset_destination", str(self.output))
                dlg.go.click()
                self.wait(lambda: dlg.worker is None)
                picker.assert_called_once()
                dlg.clear_path.click()
                self.assertEqual(dlg.destination, "")
                self.assertEqual(len(list(self.output.glob("DSC_0-*.jpg"))), 2)
                self.assertEqual(len(list(self.output.glob("DSC_1-*.jpg"))), 1)
                self.assertEqual({f: f.read_bytes() for f in originals}, originals)
        finally:
            dlg.reject()
            dlg.deleteLater()
            self.qt.processEvents()

    def test_output_preserves_smaller_sources_and_no_path_from_name(self):
        shot = self.fixtures()[0]
        for edge in (0, 4096, 2560, 2048, 1080):
            path = colorlab.save(shot, {}, 1, "../C:/bad-name", self.output, long_edge=edge, quality=60)
            self.assertEqual(path.parent, self.output)
            with Image.open(path) as photo:
                self.assertEqual(photo.width, min(1200, edge or 1200))
        for options in (dict(quality=59), dict(long_edge=320)):
            with self.assertRaises(ValueError):
                colorlab.save(shot, {}, 1, "test", self.output, **options)


if __name__ == "__main__":
    unittest.main()
