"""Offline regression tests for the bundled models and matching rules."""
import json
import unittest
from concurrent.futures import ThreadPoolExecutor

import numpy as np
from PIL import Image

import vision


def _face(index, size=0.15, shift=0.0):
    v = [0.0] * 128
    v[index] = 1.0
    v[-1] = shift
    return {"box": [0.2 * index, 0.1, size, size], "vector": v}


def _pattern(offset=0):
    pixels = np.full((240, 320, 3), 72 + offset, dtype=np.uint8)
    pixels[30:190, 20:100] = [30, 120, 220]
    pixels[30:160, 130:300] = [210, 120, 10]
    pixels[150:204, ::10] = 255
    return Image.fromarray(pixels)


class VisionTests(unittest.TestCase):
    def test_bundled_models_and_cache_roundtrip(self):
        with ThreadPoolExecutor(2) as workers:
            results = list(workers.map(vision.analyze, [
                _pattern(), _pattern(1), Image.new("L", (320, 240), 0)]))
        cached = json.loads(json.dumps(results, allow_nan=False))
        shot = cached[0]
        self.assertIsInstance(shot["portrait"], bool)
        self.assertIsInstance(shot["landscape"], bool)
        self.assertIsInstance(shot["faces"], list)
        self.assertIsInstance(shot["score"], int)
        self.assertTrue(0 <= shot["score"] <= 100)
        self.assertTrue(shot["reasons"])
        self.assertTrue(1 <= shot["aesthetic"] <= 10)
        self.assertGreater(shot["score"], cached[-1]["score"])
        self.assertIsNotNone(vision._Scene.unpack(shot["scene"]))
        expected = ["a", "b"] if shot["score"] >= cached[1]["score"] else ["b", "a"]
        self.assertEqual(vision.groups({"a": shot, "b": cached[1], "c": cached[-1]}), [expected])

    def test_duplicate_fingerprint_and_keeper(self):
        shot = vision.analyze(_pattern())
        shots = {"first": dict(shot, score=48), "best": dict(shot, score=99),
                 "bad": {"scene": "corrupt"}, "empty": {}, "last": dict(shot, score=50)}
        self.assertEqual(vision.groups(shots), [["best", "last", "first"]])

    def test_semantic_similarity_alone_does_not_mean_duplicate(self):
        v = np.ones(1280, dtype=np.float32)
        scene_a = vision._scene_data(np.asarray(_pattern()), v)
        scene_b = vision._scene_data(np.full((240, 320, 3), 255, np.uint8), v)
        self.assertFalse(vision.groups({"a": {"score": 10, "scene": scene_a},
                                        "b": {"score": 20, "scene": scene_b}}))

    def test_persons_in_group_photos_and_cover(self):
        first = {"score": 65, "faces": [_face(1), _face(2)]}
        records = {"group": first,
                   "portrait": {"score": 88, "faces": [_face(1, size=0.35, shift=0.20)]},
                   "stranger": {"score": 72, "faces": [_face(3)]}}
        clusters = vision.people(records)
        self.assertEqual(len(clusters), 3)
        self.assertEqual(clusters[0]["members"], ["group", "portrait"])
        self.assertEqual(clusters[0]["cover"], "portrait")
        self.assertEqual(clusters[0]["box"][2], 0.35)
        self.assertEqual(sum("group" in p["members"] for p in clusters), 2)
        self.assertEqual(clusters[0]["id"], vision.people({"group": first})[0]["id"])

    def test_two_faces_in_one_shot_cannot_merge(self):
        empty = {"vector": [0.0] * 128, "box": [0, 0, 0.4, 0.4]}
        clusters = vision.people({"group": {"score": 50, "faces": [_face(0), _face(0, shift=.03), empty]}})
        self.assertEqual(len(clusters), 2)
        self.assertNotEqual(clusters[0]["id"], clusters[1]["id"])
        self.assertFalse(vision.people({}))
        self.assertFalse(vision.groups({}))


if __name__ == "__main__":
    unittest.main()
