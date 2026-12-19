"""Read-only matching for LumaCull-list.txt. Imported text is never resolved as a local path."""
from __future__ import annotations

import io
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

import engine

LIMIT = 16 * 1024 * 1024
HEADER = "文件名\t标记\t星级\t类型\t字节数"
KINDS = {"照片": "photo", "视频": "video"}


@dataclass
class Plan:
    rows: int = 0
    ignored: int = 0
    missing: int = 0
    ambiguous: int = 0
    protected: int = 0
    unchanged: int = 0
    picked: int = 0
    raised: int = 0
    before: dict = field(default_factory=dict)
    changes: dict = field(default_factory=dict)


def _name(text):
    return unicodedata.normalize("NFC", text).lower()


def _sizes(candidates):
    by_size = {}
    for shot, index in candidates:
        try:
            stamps, _ = engine._verify(shot, shot.files[0].parent)
        except (OSError, ValueError):
            # An inaccessible duplicate could have the same size. Do not guess.
            return {}
        size = stamps[index][2]
        by_size[size] = shot if size not in by_size else None
    return by_size


def prepare(path, shots, marks):
    path = Path(path)
    if not path.is_file() or path.stat().st_size > LIMIT:
        raise ValueError("请选择不超过 16 MB 的手机选片清单")
    with path.open("rb") as stream:
        payload = stream.read(LIMIT + 1)
    if len(payload) > LIMIT:
        raise ValueError("选片清单不能大于 16 MB")
    try:
        with io.TextIOWrapper(io.BytesIO(payload), encoding="utf-8-sig") as rows:
            return _plan(rows, shots, marks)
    except UnicodeError as exc:
        raise ValueError("清单需要使用 UTF-8 编码") from exc


def _plan(rows, shots, marks):
    if next(rows, "").rstrip("\n") != HEADER:
        raise ValueError("无法识别清单，请选择手机端导出的 LumaCull-list.txt")
    report = Plan()
    files = {}
    for shot in shots:
        for index, path in enumerate(shot.files):
            files.setdefault(_name(path.name), []).append((shot, index))
    lookup, matches, uses = {}, {}, {}
    keys, conflicts = set(), set()
    for line in rows:
        if line == "\n":
            continue
        report.rows += 1
        parts = line.rstrip("\n").split("\t", 5) if len(line) <= 8192 else []
        if len(parts) != 5:
            raise ValueError("清单包含不完整的记录，未更改选片结果")
        filename, mark, stars, kind, size = parts
        # Mobile browsers can include webkitRelativePath. Only its literal last component is compared.
        name = _name(filename.replace("\\", "/").rsplit("/", 1)[-1])
        if (not name or not name.isprintable() or mark not in ("保留", "未标记", "待复核")
                or len(stars) != 1 or stars not in "012345" or kind not in KINDS
                or not 1 <= len(size) <= 19 or not size.isascii() or not size.isdigit()
                or int(size) > 2**63-1):
            raise ValueError("清单包含错误的记录，未更改选片结果")
        size = int(size)
        if name not in files:
            report.missing += 1
            continue
        if name not in lookup:
            lookup[name] = _sizes(files[name])
        if size not in lookup[name]:
            report.missing += 1
            continue
        shot = lookup[name][size]
        if shot is None:
            report.ambiguous += 1
            continue
        key = (name, size)
        action = (mark, int(stars), shot.kind == KINDS[kind])
        if key in keys or shot.id in matches and matches[shot.id] != action:
            conflicts.add(shot.id)
        matches[shot.id] = action
        uses[shot.id] = uses.get(shot.id, 0) + 1
        keys.add(key)

    if not report.rows:
        raise ValueError("选片清单不含素材记录")
    # Mobile emits the same decision for each physical member of a pair. Never resolve conflicts by guessing.
    for key, (mark, stars, kind_matches) in matches.items():
        if key in conflicts:
            report.ambiguous += uses[key]
            continue
        if not kind_matches:
            report.missing += uses[key]
            continue
        if mark == "待复核" or mark == "未标记" and not stars:
            report.ignored += uses[key]
            continue
        flag = int(mark == "保留")
        old = marks.get(key, (0, 0))
        if old[0] == -1:
            report.protected += 1
            continue
        new = max(flag, old[0]), max(stars, old[1])
        if old == new:
            report.unchanged += 1
            continue
        report.picked += new[0] > old[0]
        report.raised += new[1] > old[1]
        report.before[key] = old
        report.changes[key] = new
    return report
