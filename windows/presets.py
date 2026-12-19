"""Portable LumaCull presets. Only validated, non-executable settings cross devices."""
from __future__ import annotations

import json
import os
import sqlite3
import unicodedata
from contextlib import contextmanager
from pathlib import Path
from uuid import UUID, uuid4

import frames

MAX_BYTES = 2 * 1024 * 1024
MAX_COUNT = 500
EDGES = {0: "原始尺寸", 4096: "4096 px", 2560: "2560 px", 2048: "2048 px", 1080: "1080 px"}
FLAGS = ("brand", "camera", "lens", "focal", "aperture", "shutter", "iso", "date")
TEXTS = {"location": 60, "author": 60, "caption": 90}
RANGES = {"ev": (-2, 2), "fade": (0, 100),
          **dict.fromkeys(("contrast", "shadows", "highlights", "warmth", "tint", "saturation", "split"),
                          (-100, 100))}


def _check(condition, message="预设文件格式不正确"):
    if not condition:
        raise ValueError(message)


def _text(value, limit):
    _check(isinstance(value, str) and len(value) <= limit and not any(
        unicodedata.category(c) in {"Cc", "Cf", "Cs", "Zl", "Zp"} for c in value),
        f"请使用 {limit} 个字符以内的单行文字")
    return value


def _number(value, low, high):
    _check(type(value) in (int, float) and low <= value <= high, "调色参数超出范围")
    return float(value)


def output_settings(edge, quality):
    _check(type(edge) is int and edge in EDGES, "不支持的输出尺寸")
    _check(type(quality) is int and 60 <= quality <= 100, "JPEG 品质应为 60 至 100")


def validate(p):
    """Return a canonical copy. Drop unknown properties, never forward arbitrary input."""
    _check(isinstance(p, dict))
    try:
        raw_id = p["id"]
        _check(isinstance(raw_id, str) and len(raw_id) == 36)
        identifier = str(UUID(raw_id)).upper()
        _check(identifier == raw_id.upper())
        _check(isinstance(p["name"], str))
        name = _text(p["name"].strip(), 48)
        _check(bool(name), "请填写预设名称")
        _check(isinstance(p["grade"], dict) and isinstance(p["fields"], dict))
        grade = {k: _number(p["grade"][k], *bounds) for k, bounds in RANGES.items()}
        strength = _number(p["strength"], 0, 1)
        _check(isinstance(p["frame"], str) and p["frame"] in frames.DESIGNS, "无法识别此边框")
        output_settings(p["longEdge"], p["quality"])
        fields = {k: p["fields"][k] for k in FLAGS}
        _check(all(type(v) is bool for v in [p["favorite"], *fields.values()]))
        fields.update({k: _text(p["fields"][k], n) for k, n in TEXTS.items()})
        return dict(id=identifier, name=name, favorite=p["favorite"], grade=grade, strength=strength,
                    frame=p["frame"], fields=fields, longEdge=p["longEdge"], quality=p["quality"])
    except KeyError as exc:
        raise ValueError(f"预设缺少必要字段 {exc.args[0]}") from exc


def create(name, grade, strength, frame, fields, long_edge=0, quality=94):
    return validate(dict(id=str(uuid4()), name=name, favorite=False, grade=grade, strength=strength,
                         frame=frame, fields=fields, longEdge=long_edge, quality=quality))


def _unique_keys(pairs):
    values = dict(pairs)
    _check(len(values) == len(pairs), "预设文件包含重复字段")
    return values


def read(path):
    with Path(path).open("rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    _check(len(data) <= MAX_BYTES, "预设文件不能超过 2 MB")
    try:
        root = json.loads(data.decode("utf-8-sig"), object_pairs_hook=_unique_keys)
    except (UnicodeError, ValueError, RecursionError) as exc:
        raise ValueError("无法读取 JSON 预设文件") from exc
    _check(isinstance(root, dict) and root.get("format") == "LumaCullPresets"
           and type(root.get("version")) is int and root["version"] == 1, "需要 LumaCull 版本 1 的预设文件")
    items = root.get("presets")
    _check(isinstance(items, list) and 1 <= len(items) <= MAX_COUNT, "每个文件可包含 1 至 500 个预设")
    return [validate(p) for p in items]


def write(path, items, hide_text=True):
    _check(1 <= len(items) <= MAX_COUNT, "请一次导出 1 至 500 个预设")
    copies = [validate(p) for p in items]
    if hide_text:
        for p in copies:
            p["fields"].update(dict.fromkeys(TEXTS, ""))
    data = json.dumps(dict(format="LumaCullPresets", version=1, presets=copies),
                      ensure_ascii=False, indent=2).encode("utf-8")
    _check(len(data) <= MAX_BYTES, "文件超过 2 MB，请减少预设数量")
    target = Path(path)
    with target.open("xb") as stream:
        stamp = os.fstat(stream.fileno())
        try:
            stream.write(data)
            stream.flush()
        except OSError:
            stream.close()
            if target.exists() and os.path.samestat(stamp, target.lstat()):
                target.unlink()
            raise


def _fold(name):
    return unicodedata.normalize("NFC", name).casefold()


def _available(name, occupied):
    if _fold(name) not in occupied:
        return name
    for n in range(2, len(occupied) + 3):
        suffix = f" ({n})"
        candidate = name[:48-len(suffix)].rstrip() + suffix
        if _fold(candidate) not in occupied:
            return candidate


class Library:
    """Use short transactions so simultaneous app windows cannot lose each other's imports."""

    def __init__(self, home=None):
        root = home or os.getenv("LUMACULL_TEST_HOME") or Path(os.getenv("LOCALAPPDATA") or Path.home()) / "LumaCull"
        self.path = Path(root) / "presets.sqlite3"

    @contextmanager
    def _transaction(self):
        self.path.parent.mkdir(exist_ok=True, parents=True)
        db = sqlite3.connect(str(self.path))
        try:
            with db:
                db.execute("BEGIN IMMEDIATE")
                db.execute("CREATE TABLE IF NOT EXISTS presets (id TEXT PRIMARY KEY, payload TEXT NOT NULL)")
                yield db
        finally:
            db.close()

    @staticmethod
    def _items(db):
        return [validate(json.loads(payload)) for payload, in db.execute("SELECT payload FROM presets")]

    def items(self):
        if not self.path.exists():
            return []
        with self._transaction() as db:
            return sorted(self._items(db), key=lambda p: (not p["favorite"], _fold(p["name"])))

    def add(self, items):
        """Imports, copies and new saves get fresh IDs and unique names. All or nothing."""
        added = []
        with self._transaction() as db:
            occupied = {_fold(p["name"]) for p in self._items(db)}
            _check(len(occupied) + len(items) <= MAX_COUNT, "预设库最多保存 500 个预设，请先整理预设库")
            for source in items:
                p = validate(source)
                p["id"] = str(uuid4()).upper()
                p["name"] = _available(p["name"], occupied)
                db.execute("INSERT INTO presets VALUES(?,?)", (p["id"], json.dumps(p)))
                occupied.add(_fold(p["name"]))
                added.append(p)
        return added

    def update(self, old, **changes):
        p = validate({**old, **changes, "id": old["id"]})
        with self._transaction() as db:
            existing = {v["id"]: v for v in self._items(db)}
            _check(existing.pop(p["id"], None) == old, "该预设已变动，请重新打开预设库")
            _check(_fold(p["name"]) not in {_fold(v["name"]) for v in existing.values()}, "已有同名预设")
            db.execute("UPDATE presets SET payload=? WHERE id=?", (json.dumps(p), p["id"]))
        return p

    def remove(self, old):
        with self._transaction() as db:
            _check(old in self._items(db), "该预设已变动，请重新打开预设库")
            db.execute("DELETE FROM presets WHERE id=?", (old["id"],))
