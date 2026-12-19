"""Frame compositor checks use only in-memory RGB fixtures."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import unittest

from PIL import Image

import engine
import frames


class FrameTests(unittest.TestCase):
    def setUp(self):
        self.shot = engine.Shot("synthetic", "private filename", "photo", (Path("test.jpg"),), None,
                                "2026-01-01", 1)
        self.info = dict(make="NIKON CORPORATION", model="NIKON Z 8", lens="NIKKOR Z 24-70mm f/2.8 S",
                         focal="35 mm", aperture="f/4", iso="ISO 320", shutter="1/320 s",
                         capture_date="2024-02-29", date="2026-01-01")
        self.custom = dict(caption="室内自然光", author="摄影 / 林青", location="上海 · 黄浦")

    def test_every_frame_preserves_each_rgb_pixel(self):
        positions = {"signature": (0, 0), "paper": (71, 71), "noir": (36, 36), "film": (38, 90),
                     "split": (388, 30), "mist": (85, 81), "travel": (55, 54), "minimal": (28, 28)}
        self.assertEqual(set(positions), set(frames.DESIGNS) - {"none"})
        for w, h in [(601, 401), (353, 715), (857, 199)]:
            photo = Image.linear_gradient("L").resize((w, h)).convert("RGB")
            original = photo.tobytes()
            self.assertIs(frames.render(photo, "none", self.shot, self.info), photo)
            for style, (x, y) in positions.items():
                with self.subTest(style=style, shape=(w, h)):
                    out = frames.render(photo, style, self.shot, self.info, self.custom)
                    left, top = round(x * (w / 1200)), round(y * (w / 1200))
                    self.assertEqual(out.crop((left, top, left+w, top+h)).tobytes(), original)
                    self.assertGreater(out.height, h)
                    self.assertEqual(photo.tobytes(), original)

    def test_independent_exif_controls_and_no_invented_defaults(self):
        create = frames.Caption.from_info
        item = create(self.shot, self.info)
        self.assertEqual(item.brand, "Nikon")
        self.assertEqual(item.model, "Z 8")
        self.assertEqual(item.settings, ("35 mm", "f/4", "1/320 s", "ISO 320"))
        self.assertEqual(item.day, "2024-02-29")
        hidden = create(self.shot, self.info, dict(brand=False, lens=False, iso=False, date=False))
        self.assertEqual(hidden.camera, "Z 8")
        self.assertFalse(hidden.lens or hidden.day)
        self.assertNotIn("ISO 320", hidden.settings)
        self.assertEqual(create(self.shot, self.info, dict(camera=False)).camera, "Nikon")
        empty = create(self.shot, {"date": self.shot.date, "lens": "----", "capture_date": "2023-02-29"})
        self.assertFalse(empty.camera or empty.lens or empty.day or empty.settings or empty.location)
        self.assertFalse(create(self.shot, dict(self.info, details="1/320 s  ·  ISO 320"),
                                dict(shutter=False, iso=False, focal=False, aperture=False)).settings)

    def test_chinese_custom_notes_and_long_inputs(self):
        shot = Image.new("RGB", (371, 500), "#d9d6d2")
        for style in list(frames.DESIGNS)[1:]:
            with self.subTest(style=style):
                plain = frames.render(shot, style, self.shot, self.info)
                short = frames.render(shot, style, self.shot, self.info, self.custom)
                long = frames.render(shot, style, self.shot, dict(self.info, lens="富士" * 120),
                                     dict(location="黄浦江畔" * 15, author="L" * 60, caption="雪" * 90))
                self.assertGreater(short.height, plain.height)
                self.assertGreater(long.height, short.height)
        caption = frames.Caption.from_info(self.shot, self.info, self.custom)
        self.assertEqual(caption.author, self.custom["author"])
        self.assertEqual(caption.location, self.custom["location"])
        self.assertEqual(caption.caption, self.custom["caption"])

    def test_worker_safety_and_unknown_style(self):
        shot = Image.new("RGB", (480, 320), "#2d4660")

        def worker(_):
            return frames.render(shot, "signature", self.shot, self.info, self.custom).tobytes()

        with ThreadPoolExecutor(2) as workers:
            self.assertEqual(len(set(workers.map(worker, range(8)))), 1)
        with self.assertRaises(ValueError):
            frames.render(shot, "bad-id", self.shot, self.info)


if __name__ == "__main__":
    unittest.main()
