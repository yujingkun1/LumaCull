"""Mobile marks are matched against desktop inventory, never read as paths."""
import tempfile
import unittest
from pathlib import Path

import engine
import phone_import


class ImportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.path = root / "LumaCull-list.txt"
        self.media = root / "media"
        self.media.mkdir()
        self.sources = {}
        for name, size in (("DSC_1.JPG", 10), ("DSC_1.NEF", 20), ("clip.MOV", 30), ("café.jpg", 40),
                           ("a/test.jpg", 50), ("b/Test.jpg", 50), ("c/test.jpg", 70), ("03.png", 60)):
            path = self.media / name
            path.parent.mkdir(exist_ok=True)
            self.sources[path] = b"x"*size
            path.write_bytes(self.sources[path])
        self.shots = engine.scan(self.media)
        self.by_size = {s.size: s.id for s in self.shots if s.kind == "photo"}
        self.pair = next(s.id for s in self.shots if s.raw)
        self.video = next(s.id for s in self.shots if s.kind == "video")

    def review(self, *lines, marks=None):
        self.path.write_bytes(("\ufeff" + phone_import.HEADER + "\r\n" + "\r\n".join(lines)).encode())
        return phone_import.prepare(self.path, self.shots, marks or {})

    def test_pair_physical_sizes_unicode_stars_and_video(self):
        report = self.review("DCIM/DSC_1.JPG\t保留\t5\t照片\t10",
                             "outside\\dsc_1.nef\t保留\t5\t照片\t20",
                             "cafe\u0301.jpg\t保留\t1\t照片\t40",
                             "clip.mov\t未标记\t2\t视频\t30",
                             marks={self.by_size[40]: (0, 4), self.video: (1, 0)})
        self.assertEqual(report.changes, {self.pair: (1, 5), self.by_size[40]: (1, 4), self.video: (1, 2)})
        self.assertEqual((report.picked, report.raised, report.rows), (2, 2, 4))
        self.assertEqual(report.before[self.pair], (0, 0))
        self.assertTrue(all(path.read_bytes() == data for path, data in self.sources.items()))

    def test_ambiguous_physical_names_incoming_duplicates_and_mismatches(self):
        report = self.review("a/test.jpg\t保留\t5\t照片\t50",
                             "test.jpg\t保留\t4\t照片\t70",
                             "DSC_1.JPG\t保留\t3\t照片\t30",
                             "03.png\t保留\t4\t照片\t60",
                             "file/03.PNG\t保留\t2\t照片\t60",
                             "clip.mov\t保留\t5\t照片\t30",
                             "../../unknown.NEF\t保留\t4\t照片\t1")
        self.assertEqual(report.changes, {self.by_size[70]: (1, 4)})
        self.assertEqual((report.ambiguous, report.missing), (3, 3))

    def test_protected_rejections_ignored_mobile_reject_and_no_downgrade(self):
        old = {self.pair: (-1, 0), self.video: (1, 5), self.by_size[40]: (0, 4)}
        report = self.review("DSC_1.NEF\t保留\t5\t照片\t20",
                             "03.png\t待复核\t5\t照片\t60",
                             "clip.mov\t未标记\t1\t视频\t30",
                             "café.jpg\t未标记\t0\t照片\t40", marks=old)
        self.assertEqual(report.changes, {})
        self.assertEqual((report.ignored, report.protected, report.unchanged), (2, 1, 1))

    def test_disagreeing_decisions_protect_the_whole_pair(self):
        for other in ("未标记\t0", "待复核\t4", "保留\t1"):
            report = self.review("DSC_1.JPG\t保留\t4\t照片\t10", f"DSC_1.NEF\t{other}\t照片\t20")
            self.assertEqual(report.changes, {})
            self.assertEqual(report.ambiguous, 2)

    def test_bad_header_size_encoding_invalid_rows_and_stale_inventory(self):
        (self.media / "03.png").write_bytes(b"changed")
        plan = self.review("03.png\t保留\t3\t照片\t60")
        self.assertEqual((plan.missing, plan.changes), (1, {}))
        for invalid in ("clip.MOV\t保留\t6\t视频\t30", "bad row"):
            with self.assertRaises(ValueError):
                self.review("DSC_1.JPG\t保留\t5\t照片\t10", invalid)
        for content in (b"bad header", b"\xff\xff"):
            self.path.write_bytes(content)
            with self.assertRaises(ValueError):
                phone_import.prepare(self.path, self.shots, {})
        with self.path.open("wb") as stream:
            stream.truncate(phone_import.LIMIT + 1)
        with self.assertRaises(ValueError):
            phone_import.prepare(self.path, self.shots, {})


if __name__ == "__main__":
    unittest.main()
