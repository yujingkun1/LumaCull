"""All file operations here use synthetic data under unique temporary directories."""
from __future__ import annotations

import io
import os
import struct
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path
from unittest.mock import patch

import cv2
import numpy as np
from PIL import Image

import engine


class EngineTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="LumaCull-tests-")
        self.addCleanup(work.cleanup)
        self.base = Path(work.name).resolve()
        self.source = self.base / "相机 01"
        self.out = self.base / "导出"
        self.source.mkdir()
        self.out.mkdir()
        self.env = patch.dict(os.environ, LUMACULL_TEST_HOME=str(self.base / "app"))
        self.env.start()
        self.addCleanup(self.env.stop)
        self.addCleanup(engine.clear_cache)

    def file(self, name, data=b"test"):
        path = self.source / name
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_bytes(data)
        return path

    def pair(self):
        jpg = self.file("DCIM/DSC_2.JPG", b"jpg")
        raw = self.file("DCIM/dsc_2.NEF", b"raw")
        return jpg, raw, engine.scan(self.source)[0]

    @contextmanager
    def mock_bin(self, callback):
        with patch.object(engine, "_require_recycle"), patch.object(engine, "_recycle", side_effect=callback) as transfer:
            yield transfer

    def test_scan_is_natural_and_scoped(self):
        jpg, raw, pair = self.pair()
        self.file("DSC_2.mp4")
        self.file("DCIM/DSC_2.mov")
        self.file("DCIM/DSC_2.xmp")
        self.file("DSC_10.NEF")
        self.file("DSC_1.hif")
        self.file("DSC_1.nef")
        self.file(".hidden.jpg")
        self.file(".cache/pic.jpg")
        self.file("Editor.app/shot.jpg")
        self.file("other/DSC_10.JPG")
        counts = []
        shots = engine.scan(self.source, progress=counts.append)
        self.assertEqual(counts[-1], 8)
        self.assertEqual([s.name for s in shots], ["DSC_1", "DSC_2", "DSC_2", "DSC_2", "DSC_10", "DSC_10"])
        self.assertEqual(len([s for s in shots if s.kind == "video"]), 2)
        self.assertEqual(shots[1], pair)
        self.assertEqual(pair.files, (jpg, raw))
        self.assertEqual(pair.raw, raw)
        self.assertEqual(pair.size, 6)
        self.assertEqual(len(engine.scan(self.source, recursive=False)), 3)
        self.assertEqual(shots, engine.scan(self.source))
        self.file("DCIM/DSC_2.CR3")
        self.assertEqual(sum(len(s.files) == 2 for s in engine.scan(self.source)), 1)

    def test_obsolete_selection_blocks_entire_pair(self):
        jpg, raw, pair = self.pair()
        raw.rename(self.base / "moved.NEF")
        with self.mock_bin(None) as transfer:
            for replacement in (False, True):
                if replacement:
                    raw.write_bytes(b"replacement")
                completed, errors = engine.trash([pair], self.source)
                self.assertFalse(completed)
                self.assertTrue(errors)
                self.assertTrue(jpg.exists())
                self.assertTrue(engine.export([pair], self.source, self.out)[1])
                self.assertFalse(list(self.out.iterdir()))
            transfer.assert_not_called()

    def test_pair_recycle_is_one_operation_and_excludes_sidecars(self):
        jpg, raw, pair = self.pair()
        mov = self.file("DCIM/DSC_2.mov")
        xmp = self.file("DCIM/DSC_2.xmp")
        with self.mock_bin(lambda directory: directory.rename(self.out / "bin")) as transfer:
            completed, errors = engine.trash([pair], self.source)
        self.assertEqual((completed, errors), ([pair.id], []))
        self.assertEqual(transfer.call_count, 1)
        self.assertEqual({p.name for p in (self.out / "bin").iterdir()}, {jpg.name, raw.name})
        self.assertTrue(mov.exists() and xmp.exists())
        self.assertFalse(jpg.exists() or raw.exists())

    def test_cancelled_recycle_rolls_back(self):
        jpg, raw, pair = self.pair()
        with self.mock_bin(PermissionError("blocked")):
            completed, failures = engine.trash([pair], self.source)
        self.assertFalse(completed)
        self.assertTrue(failures)
        self.assertEqual(jpg.read_bytes(), b"jpg")
        self.assertEqual(raw.read_bytes(), b"raw")
        self.assertEqual(len(list(jpg.parent.iterdir())), 2)
        with self.mock_bin(lambda _: None):
            self.assertTrue(engine.trash([pair], self.source)[1])
        self.assertEqual(pair, engine.scan(self.source)[0])

    def test_rollback_never_replaces_a_concurrent_new_file(self):
        jpg, raw, pair = self.pair()

        def conflict(stage):
            jpg.write_bytes(b"other")
            raise PermissionError("aborted")

        with self.mock_bin(conflict):
            completed, failures = engine.trash([pair], self.source)
        self.assertFalse(completed)
        self.assertIn("手动还原", failures[0])
        self.assertEqual(jpg.read_bytes(), b"other")
        self.assertEqual(raw.read_bytes(), b"raw")
        self.assertEqual(next(jpg.parent.glob("LumaCull */*.JPG")).read_bytes(), b"jpg")

    def test_export_pair_hierarchy_no_overwrite(self):
        jpg, raw, pair = self.pair()
        self.assertTrue(engine.export([pair], self.source, self.source)[1])
        self.assertTrue(engine.export([pair], self.out, self.source)[1])
        clash = self.out / "DCIM" / raw.name
        clash.parent.mkdir()
        clash.write_bytes(b"existing")
        self.assertTrue(engine.export([pair], self.source, self.out)[1])
        self.assertEqual(clash.read_bytes(), b"existing")
        self.assertFalse((clash.parent / jpg.name).exists())
        clash.rename(self.base / "old")
        progress = []
        self.assertEqual(engine.export([pair], self.source, self.out, progress.append), ([pair.id], []))
        self.assertEqual(progress, [1])
        self.assertEqual(clash.read_bytes(), b"raw")
        self.assertEqual((clash.parent / jpg.name).read_bytes(), b"jpg")
        clash.write_bytes(b"edit")
        self.assertEqual(raw.read_bytes(), b"raw")

    def test_export_failure_does_not_leave_a_partial_pair(self):
        jpg, raw, pair = self.pair()
        original = engine._rename_exclusive

        def fail_second(stage, target):
            if target.name == raw.name:
                raise PermissionError("locked")
            original(stage, target)

        with patch.object(engine, "_rename_exclusive", side_effect=fail_second):
            self.assertTrue(engine.export([pair], self.source, self.out)[1])
        self.assertEqual(list((self.out / "DCIM").iterdir()), [])
        self.assertEqual(jpg.read_bytes(), b"jpg")
        self.assertEqual(raw.read_bytes(), b"raw")

    def test_symlinks_do_not_escape_root(self):
        _, _, pair = self.pair()
        folder = self.source / "DCIM"
        moved = self.base / "moved"
        folder.rename(moved)
        try:
            folder.symlink_to(moved, target_is_directory=True)
        except OSError:
            self.skipTest("This Windows account cannot create symlinks")
        self.assertFalse(engine.scan(self.source))
        with self.mock_bin(None) as transfer:
            self.assertTrue(engine.trash([pair], self.source)[1])
            transfer.assert_not_called()

    def test_exif_rotation_fresh_previews_and_thumbnail_clear(self):
        path = self.source / "旅程.jpg"
        exif = Image.Exif()
        exif[274], exif[272], exif[36867] = 6, "NIKON Z 8", "2024:02:29 17:22:00"
        Image.new("RGB", (400, 200), "green").save(path, exif=exif)
        shot, = engine.scan(self.source)
        info = engine.metadata(shot)
        self.assertEqual((info["camera"], info["date"]), ("NIKON Z 8", "2024-02-29"))
        self.assertEqual((info["width"], info["height"]), (200, 400))
        with ThreadPoolExecutor(max_workers=3) as pool:
            images = list(pool.map(lambda _: engine.preview(shot, 120), range(6)))
        self.assertTrue(all(im.size == (60, 120) and im.mode == "RGB" for im in images))
        self.assertEqual(len({id(im) for im in images}), len(images))
        self.assertEqual(engine.preview(shot, 0).size, (200, 400))
        sentinel = self.base / "app" / "marks"
        sentinel.write_bytes(b"unchanged")
        self.assertEqual(engine._cache().execute("SELECT count(*) FROM thumb").fetchone()[0], 1)
        engine.clear_cache()
        self.assertEqual(engine._cache().execute("SELECT count(*) FROM thumb").fetchone()[0], 0)
        self.assertEqual(sentinel.read_bytes(), b"unchanged")

    def test_unsupported_raw_can_use_tiff_embedded_jpeg(self):
        jpeg = io.BytesIO()
        Image.new("RGB", (640, 320), "white").save(jpeg, format="JPEG")
        day = b"2024:05:12 08:34:07\0"
        start = 8 + 2 + 6 * 12 + 4
        entries = [(256, 4, 1, 640), (257, 4, 1, 320), (274, 3, 1, 6),
                   (306, 2, len(day), start), (513, 4, 1, start + len(day)), (514, 4, 1, len(jpeg.getvalue()))]
        header = b"II*\0" + struct.pack("<IH", 8, len(entries))
        header += b"".join(struct.pack("<HHII", *entry) for entry in entries) + bytes(4)
        self.file("示例.NEF", header + day + jpeg.getvalue())
        shot, = engine.scan(self.source)
        self.assertEqual(engine.metadata(shot)["date"], "2024-05-12")
        self.assertEqual(engine.preview(shot, 240).size, (120, 240))

    def test_video_first_frame_and_duration(self):
        path = self.source / "sample.avi"
        writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"MJPG"), 10, (160, 120))
        self.assertTrue(writer.isOpened())
        try:
            for _ in range(10):
                writer.write(np.zeros((120, 160, 3), dtype=np.uint8))
        finally:
            writer.release()
        shot, = engine.scan(self.source)
        self.assertEqual(shot.kind, "video")
        self.assertEqual(engine.preview(shot, 80).size, (80, 60))
        info = engine.metadata(shot)
        self.assertAlmostEqual(info["duration"], 1.0, places=1)
        self.assertEqual((info["width"], info["height"]), (160, 120))

    @unittest.skipUnless(os.name == "nt" and os.getenv("LUMACULL_TEST_RECYCLE") == "1",
                         "Opt-in Windows shell test for an isolated CI runner")
    def test_windows_shell_recycles_a_fixture(self):
        self.file("LumaCull-CI.JPG", b"generated")
        self.file("LumaCull-CI.NEF", b"generated")
        pair, = engine.scan(self.source)
        self.assertEqual(engine.trash([pair], self.source), ([pair.id], []))
        self.assertFalse(list(self.source.iterdir()))


if __name__ == "__main__":
    unittest.main()
