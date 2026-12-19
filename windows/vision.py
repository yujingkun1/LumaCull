"""Local photo ranking, near-duplicate discovery and anonymous face grouping.

No paths to original media are required. Call analyze with upright RGB previews from
the engine, then give groups and people the cached results in filename order.
"""
from __future__ import annotations

import base64
import binascii
import math
from collections import defaultdict, deque
from dataclasses import dataclass
from pathlib import Path
from threading import Lock

import cv2
import numpy as np
from PIL import Image

# Leave cores available to the viewer while the app's two indexing workers run.
cv2.setNumThreads(min(3, max(1, cv2.getNumThreads())))
_MODELS = Path(__file__).resolve().parent / "models"
_INIT_LOCK = Lock()
_models = None
_MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
_STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)
_RATINGS = np.arange(1, 11, dtype=np.float32)
# ImageNet natural features, plus built landscapes such as bridges and castles.
_NATURE = [970, 972, 973, 974, 975, 976, 977, 978, 979, 980]
_BUILT = [425, 449, 483, 497, 500, 525, 536, 562, 649, 663, 668, 698, 718, 821, 832, 839]


def _read(filename: str) -> np.ndarray:
    # Passing ONNX bytes also supports non-ASCII installation paths on Windows.
    path = _MODELS / filename
    if not path.is_file():
        raise FileNotFoundError(f"缺少本地模型 {filename}，请重新解压完整安装包")
    return np.frombuffer(path.read_bytes(), dtype=np.uint8)


class _Networks:
    """Load one set per process. Each stateful network has its own inference lock."""

    def __init__(self):
        empty = np.empty(0, dtype=np.uint8)
        self.detector = cv2.FaceDetectorYN.create(
            "onnx", _read("face_detection_yunet_2023mar.onnx"), empty,
            (640, 640), 0.78, 0.3, 500)
        self.recognizer = cv2.FaceRecognizerSF.create(
            "onnx", _read("face_recognition_sface_2021dec.onnx"), empty)
        self.classifier = cv2.dnn.readNetFromONNX(_read("image_classification_mobilenetv2_2022apr.onnx"))
        self.nima = cv2.dnn.readNetFromONNX(_read("nima_ava.onnx"))
        self.detect_lock = Lock()
        self.encode_lock = Lock()
        self.classify_lock = Lock()
        self.nima_lock = Lock()

    def aesthetic(self, thumb: np.ndarray) -> float:
        blob = cv2.dnn.blobFromImage(thumb, 1 / 127.5, (224, 224), (127.5,) * 3)
        with self.nima_lock:
            self.nima.setInput(blob)
            distribution = self.nima.forward().ravel()
        return float(distribution @ _RATINGS)

    def scene(self, thumb: np.ndarray) -> tuple[bool, np.ndarray]:
        normalized = (thumb.astype(np.float32) / 255 - _MEAN) / _STD
        with self.classify_lock:
            self.classifier.setInput(normalized.transpose(2, 0, 1)[None])
            features, logits = self.classifier.forward(["onnx_node!GlobalAveragePool_97", "output"])
        probability = np.exp(logits.ravel() - logits.max())
        probability /= probability.sum()
        scenic = probability[_NATURE].sum() > 0.15 or probability[_BUILT].sum() > 0.38
        return bool(scenic), _unit(features.ravel())

    def faces(self, rgb: np.ndarray) -> tuple[list[dict], bool, list[float]]:
        height, width = rgb.shape[:2]
        if min(width, height) < 30:
            return [], False, []
        bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
        scale = min(1.5, 640 / max(width, height))
        size = max(32, round(width * scale)), max(32, round(height * scale))
        down = cv2.resize(bgr, size, interpolation=cv2.INTER_AREA)
        with self.detect_lock:
            self.detector.setInputSize(size)
            _, detections = self.detector.detect(down)
        if detections is None:
            return [], False, []

        faces, focus = [], []
        for row in detections:
            # Restore all five landmarks as well as the box to the original preview.
            row[:14:2] *= width / size[0]
            row[1:14:2] *= height / size[1]
            x, y, w, h = map(float, row[:4])
            left, top = max(0., x / width), max(0., y / height)
            right, bottom = min(1., (x + w) / width), min(1., (y + h) / height)
            if min((right - left) * width, (bottom - top) * height) < 30:
                continue
            with self.encode_lock:
                aligned = self.recognizer.alignCrop(bgr, row)
                vector = _unit(self.recognizer.feature(aligned).ravel())
            if not np.any(vector):
                continue
            focus.append(_sharpness(cv2.cvtColor(aligned[20:97, 18:94], cv2.COLOR_BGR2GRAY)))
            faces.append({"box": [left, top, right - left, bottom - top],
                          "vector": [round(float(v), 6) for v in vector]})
        faces.sort(key=lambda f: (-f["box"][2] * f["box"][3], f["box"][0]))
        return faces, True, focus


def _networks() -> _Networks:
    global _models
    with _INIT_LOCK:
        if _models is None:
            _models = _Networks()
        return _models


def _unit(vector: np.ndarray) -> np.ndarray:
    length = float(np.linalg.norm(vector))
    if not math.isfinite(length) or length < 1e-7:
        return np.zeros_like(vector)
    return vector / length


def _sharpness(gray: np.ndarray) -> float:
    # A bounded Laplacian energy reduces the reward for isolated contrast spikes.
    laplacian = cv2.Laplacian(gray, cv2.CV_32F)
    np.clip(laplacian, -90, 90, out=laplacian)
    energy = float(np.mean(laplacian * laplacian))
    return 1 - math.exp(-math.sqrt(energy) / 14)


def _rate(gray: np.ndarray, aesthetic: float, face_focus: list[float]) -> tuple[int, list[str]]:
    shadow = float(np.mean(gray < 9))
    highlight = float(np.mean(gray > 246))
    bias = max(0., abs(float(gray.mean()) - 127.5) - 53) / 75
    exposure = max(0., 1 - 0.8 * (shadow + highlight) - 0.5 * bias)
    clarity = _sharpness(gray)
    # AVA means cluster near five. Rescale the useful range for within-shoot ranking.
    beauty = min(1., max(0., (aesthetic - 3.2) / 3.2))
    score = 0.59 * beauty + 0.25 * clarity + 0.16 * exposure
    reasons = []
    if face_focus:
        focus = sum(face_focus) / len(face_focus)
        score += 0.16 * (focus - 0.58)
        if focus > 0.75:
            reasons.append("人脸清晰")
        elif focus < 0.30:
            reasons.append("人脸细节偏弱")
    if shadow > 0.33:
        reasons.append("暗部偏多")
    if highlight > 0.33:
        reasons.append("高光偏多")
    if clarity < 0.30:
        reasons.append("细节偏软")
    if beauty > 0.70:
        reasons.append("美感评分高")
    if clarity > 0.80:
        reasons.append("细节清晰")
    if exposure > 0.89:
        reasons.append("曝光均衡")
    return round(max(0., min(1., score)) * 100), reasons[:3] or ["综合评分中等"]


def _scene_data(rgb: np.ndarray, vector: np.ndarray) -> str:
    grid = cv2.resize(rgb, (9, 8), interpolation=cv2.INTER_AREA)
    gray = cv2.cvtColor(grid, cv2.COLOR_RGB2GRAY)
    edges = np.packbits(gray[:, :-1] > gray[:, 1:])
    quantized = np.clip(np.rint(vector * 800), 0, 255).astype(np.uint8)
    raw = b"\x01" + edges.tobytes() + grid.tobytes() + quantized.tobytes()
    return base64.b64encode(raw).decode("ascii")


def analyze(image: Image.Image) -> dict:
    """Return JSON-safe local ranking, tags and embeddings for a single shot."""
    if not image.width or not image.height:
        raise ValueError("图片尺寸无效")
    rgb = np.asarray(image if image.mode == "RGB" else image.convert("RGB"))
    networks = _networks()
    thumb = cv2.resize(rgb, (224, 224), interpolation=cv2.INTER_AREA)
    faces, portrait, focus = networks.faces(rgb)
    landscape, vector = networks.scene(thumb)
    aesthetic = networks.aesthetic(thumb)
    gray = cv2.cvtColor(cv2.resize(rgb, (288, 256), interpolation=cv2.INTER_AREA), cv2.COLOR_RGB2GRAY)
    score, reasons = _rate(gray, aesthetic, focus)
    return {"score": score, "reasons": reasons, "portrait": portrait, "landscape": landscape,
            "faces": faces, "scene": _scene_data(rgb, vector), "aesthetic": round(aesthetic, 4)}


@dataclass(slots=True)
class _Scene:
    edges: int
    colors: np.ndarray
    vector: np.ndarray

    @classmethod
    def unpack(cls, text: str) -> _Scene | None:
        try:
            data = base64.b64decode(text, validate=True)
        except (ValueError, binascii.Error):
            return None
        if len(data) != 1505 or data[0] != 1:
            return None
        pixels = np.frombuffer(data, dtype=np.uint8)
        vector = _unit(pixels[225:].astype(np.float32))
        return cls(int.from_bytes(data[1:9], "little"), pixels[9:225].astype(np.float32), vector)

    def distance(self, other: _Scene, nearby: bool) -> float:
        # Cheap tests first. Similar subject labels alone do not indicate a duplicate.
        hamming = (self.edges ^ other.edges).bit_count()
        if hamming > (27 if nearby else 20):
            return math.inf
        delta = self.colors - other.colors
        color = math.sqrt(float(delta @ delta) / delta.size) / 255
        if color > (0.18 if nearby else 0.12):
            return math.inf
        cosine = min(1., float(self.vector @ other.vector))
        difference = 1 - cosine + color * 0.6 + hamming / 320
        if cosine > 0.985 and color < 0.085:
            return difference
        if cosine < (0.86 if nearby else 0.92):
            return math.inf
        return difference if difference < (0.235 if nearby else 0.158) else math.inf


def groups(items: dict[str, dict]) -> list[list[str]]:
    """Find matching scenes using recent frames and capped difference-hash bands.

    Keep one fixed reference per cluster. This limits drift across pans. Exact
    duplicate fingerprints still match even across an arbitrarily long interval.
    """
    anchors: list[_Scene] = []
    clusters: list[list[str]] = []
    exact: dict[str, int] = {}
    bands: dict[int, deque] = defaultdict(lambda: deque(maxlen=12))
    for asset_id, item in items.items():
        encoded = item.get("scene")
        if not isinstance(encoded, str) or not encoded:
            continue
        if encoded in exact:
            clusters[exact[encoded]].append(asset_id)
            continue
        scene = _Scene.unpack(encoded)
        if scene is None:
            continue
        keys = [band * 256 + ((scene.edges >> (band * 8)) & 255) for band in range(8)]
        count = len(anchors)
        candidates = set(range(max(0, count - 16), count))
        for key in keys:
            candidates.update(bands[key])
        best, match = math.inf, count
        for index in candidates:
            distance = scene.distance(anchors[index], nearby=count - index <= 16)
            if distance < best or (distance == best < math.inf and index < match):
                best, match = distance, index
        if match == count:
            anchors.append(scene)
            clusters.append([])
            for key in keys:
                bands[key].append(match)
        clusters[match].append(asset_id)
        exact[encoded] = match

    return [sorted(group, key=lambda key: items[key]["score"], reverse=True)
            for group in clusters if len(group) > 1]


def people(items: dict[str, dict]) -> list[dict]:
    """Form anonymous SFace clusters. Each shot can belong to multiple people."""
    capacity = sum(len(item.get("faces", [])) for item in items.values())
    if not capacity:
        return []
    sums = np.empty((capacity, 128), dtype=np.float32)
    centers = np.empty_like(sums)
    clusters: list[dict] = []
    cover_scores: list[float] = []
    for asset_id, item in items.items():
        assigned = []
        for position, face in enumerate(item.get("faces", [])):
            vector = np.asarray(face.get("vector", []), dtype=np.float32)
            box = face.get("box", [])
            if vector.shape != (128,) or len(box) != 4 or min(box[2:]) <= 0:
                continue
            vector = _unit(vector)
            if not np.any(vector):
                continue
            size = len(clusters)
            index = size
            if size:
                # Compare to running cluster means, not a quadratic face matrix.
                similarity = np.einsum("ij,j->i", centers[:size], vector)
                # Two faces in a single frame cannot absorb each other.
                similarity[assigned] = -1.
                candidate = int(similarity.argmax())
                if similarity[candidate] > 0.45:
                    index = candidate
            cover_score = item["score"] / 100 + min(1., math.sqrt(box[2] * box[3]) * 3)
            assigned.append(index)
            if index == size:
                clusters.append({"id": f"{asset_id}:{position}", "members": [asset_id],
                                 "cover": asset_id, "box": box})
                cover_scores.append(cover_score)
                sums[index] = vector
                centers[index] = vector
            else:
                sums[index] += vector
                centers[index] = _unit(sums[index])
                cluster = clusters[index]
                cluster["members"].append(asset_id)
                if cover_score > cover_scores[index]:
                    cluster.update(cover=asset_id, box=box)
                    cover_scores[index] = cover_score
    return sorted(clusters, key=lambda entry: (-len(entry["members"]), entry["id"]))
