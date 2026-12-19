"""Run with Python 3.11 and windows/requirements.txt installed.

    python -B qa/cross_platform.py

Exercises the Windows code on any supported host. On macOS it also builds the
Swift checker in a temporary directory and compares actual saved JPEG pixels.
All media, preset libraries, profile data and exported copies are disposable.
"""
import copy
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

import numpy as np
from PIL import Image

QA = Path(__file__).resolve().parent
PROJECT = QA.parent
sys.path.insert(0, str(PROJECT / "windows"))


def write_cases(folder, canonical):
    """Use the same files for both readers, including a valid prefix and a bad final row."""
    folder.mkdir()
    rows = canonical["presets"]
    item = rows[0]

    def emit(title, data, valid=False):
        name = ("valid-" if valid else "invalid-") + title + ".json"
        if not isinstance(data, bytes):
            data = json.dumps(data, ensure_ascii=False).encode()
        (folder / name).write_bytes(data)

    emit("reference", canonical, True)
    emit("partial", dict(canonical, presets=rows + [dict(item, grade={})]))
    emit("empty", dict(canonical, presets=[]))
    emit("type", dict(canonical, version=True))
    emit("broken", b"{")
    for count in (500, 501):
        many = [dict(item, id=str(uuid.uuid4()), name=f"天空 {i}") for i in range(count)]
        emit(f"count-{count}", dict(canonical, presets=many), count == 500)
    payload = json.dumps(canonical).encode()
    for n in (0, 1):
        emit(f"size-{n}", payload.ljust(2 * 1024 * 1024 + n), n == 0)
    for group in (None, "fields", "grade"):
        parts = item if group is None else item[group]
        for key in parts:
            data = copy.deepcopy(canonical)
            p = data["presets"][0]
            del (p if group is None else p[group])[key]
            emit("missing-" + key, data)
    for key, value in {
        "id": "not-a-uuid", "name": "冷\n暖", "favorite": 1, "strength": -0.02,
        "frame": "other", "longEdge": 999, "quality": 100.1,
        "fields": dict(item["fields"], iso=1), "grade": dict(item["grade"], ev=2.01),
    }.items():
        emit("bad-" + key, dict(canonical, presets=[dict(item, **{key: value})]))


def fixtures(folder):
    folder.mkdir()
    for i, (w, h, orientation) in enumerate(((1440, 960, 1), (1305, 870, 6), (300, 200, 3))):
        rgb = np.empty((h, w, 3), dtype=np.uint8)
        rgb[..., 0] = np.linspace(0, 255, w)
        rgb[..., 1] = np.linspace(0, 255, h)[:, None]
        rgb[..., 2] = 190
        exif = Image.Exif()
        exif[274], exif[272] = orientation, "NIKON Z 8"
        Image.fromarray(rgb).save(folder / f"图_{i}.JPG", quality=97, exif=exif)
    (folder / "图_0.NEF").write_bytes(b"synthetic paired file")
    (folder / "图_0.xmp").write_bytes(b"untouched sidecar")


def digests(folder):
    return {p.name: hashlib.sha256(p.read_bytes()).digest() for p in folder.iterdir()}


def compare(root, windows, records):
    import presets

    sources = PROJECT / "Sources" / "LumaCull"
    command = ["swiftc", "-parse-as-library", "-j", "4", "-o", root / "audit",
               QA / "PresetAudit.swift", "Models.swift", "Catalog.swift", "Media/LibraryIO.swift",
               "Viewer/Preview.swift", "Viewer/PreviewCache.swift", "Color/Frames.swift",
               "Color/Grading.swift", "Color/Presets.swift"]
    subprocess.run(command, cwd=sources, check=True)
    subprocess.run([root / "audit", root], check=True)
    roundtrip = presets.read(root / "mac.json")
    assert len(roundtrip) == len(records)
    for original, imported in zip(records, roundtrip):
        assert imported["id"] != original["id"]
        assert imported == dict(original, id=imported["id"])
    for item in presets.read(root / "redacted.json"):
        assert not any(item["fields"][k] for k in ("author", "location", "caption"))
    manifest = json.loads((root / "mac-files.json").read_bytes())
    assert manifest.keys() == windows.keys()
    for key, filename in manifest.items():
        with Image.open(root / "mac" / filename) as mac, Image.open(windows[key]) as win:
            if not key.startswith("图_"):
                # Border widths and native typefaces vary across platforms.
                assert mac.width >= 1080 and mac.height >= 720
                assert (key == "none") == (mac.size == (1080, 720))
                continue
            assert mac.size == win.size
            delta = np.abs(np.asarray(mac, np.float32) - np.asarray(win, np.float32))
            assert delta.mean() < 4 and np.quantile(delta, .99) < 12, key
            print(f"{key} mean absolute channel difference {delta.mean():.2f}/255")
    print("Windows → macOS → Windows preset exchange and JPEG comparison passed")


def run(root):
    os.environ.update(LUMACULL_TEST_HOME=str(root / "profile"), QT_QPA_PLATFORM="offscreen")
    import colorlab
    import engine
    import presets

    cases, media, output = root / "cases", root / "input", root / "windows"
    output.mkdir()
    fixtures(media)
    before = digests(media)
    write_cases(cases, json.loads((QA / "presets.json").read_bytes()))
    for path in cases.iterdir():
        try:
            presets.read(path)
        except ValueError:
            assert path.name.startswith("invalid-"), path.name
        else:
            assert path.name.startswith("valid-"), path.name

    example = presets.read(QA / "presets.json")[0]
    fields = dict(example["fields"], author="测试", location="上海", caption="日落 & 微光")
    frames = "none signature paper noir film split mist travel minimal".split()
    records = [dict(example, name=f"试片 {frame}", frame=frame, longEdge=1080,
                    fields=fields, id=str(uuid.uuid4()).upper()) for frame in frames]
    library = presets.Library(root / "profile")
    saved = library.add(records)
    assert presets.Library(root / "profile").items() == library.items()
    presets.write(root / "windows.json", saved, hide_text=False)
    assert presets.read(root / "windows.json") == saved
    photos = engine.scan(media)
    assert len(photos) == 3 and sum(bool(p.raw) for p in photos) == 1

    def save(shot, style):
        return colorlab.save(shot, style["grade"], style["strength"], style["name"], output,
                             style["frame"], style["fields"], style["longEdge"], style["quality"])

    windows = {}
    for shot, size in zip(photos, [(1080, 720), (720, 1080), (300, 200)]):
        path = windows[shot.name] = save(shot, saved[0])
        content = path.read_bytes()
        assert save(shot, saved[0]) != path and path.read_bytes() == content
        with Image.open(path) as image:
            assert image.size == size and image.format == "JPEG"
    for style in saved:
        path = windows[style["frame"]] = save(photos[0], style)
        with Image.open(path) as image:
            assert image.width >= 1080 and image.height >= 720
            assert (style["frame"] == "none") == (image.size == (1080, 720))
    print("Windows preset validation, storage and JPEG checks passed")
    if sys.platform == "darwin":
        compare(root, windows, saved)
    assert before == digests(media), "Original files changed"


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O to enable assertions")
    with tempfile.TemporaryDirectory(prefix="LumaCull-audit-") as temp:
        run(Path(temp).resolve())
