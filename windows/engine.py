"""Local indexing, bounded previews and paired Windows filesystem operations.

All expensive functions are blocking. Call them from worker threads.
"""
from __future__ import annotations

import hashlib
import io
import math
import os
import re
import shutil
import sqlite3
import stat
import struct
import tempfile
import threading
from collections.abc import Callable, Iterable
from contextlib import suppress
from dataclasses import dataclass
from datetime import date
from pathlib import Path

from PIL import Image, ImageOps

try:
    from pillow_heif import register_heif_opener
except ImportError:
    pass
else:
    register_heif_opener()

RAW = set("nef nrw nefx dng crw cr2 cr3 arw sr2 srf raf rw2 rwl raw orf ori pef srw erf mrw mos 3fr fff iiq kdc dcr mef x3f gpr".split())
COMPANIONS = set("jpg jpeg jpe heic hif heif".split())
VIDEOS = set("mp4 m4v mov mpg mpeg avi mkv ts mts m2ts m2v webm wmv flv 3gp 3g2 mxf nev".split())
SUPPORTED = RAW | COMPANIONS | VIDEOS | set("png tiff tif avif gif bmp webp".split())
Progress = Callable[[int], None] | None
Stamp = tuple[int, int, int, int]
_DIGITS = re.compile(r"([0-9]+)")


@dataclass(frozen=True, slots=True)
class Shot:
    id: str
    name: str
    kind: str
    files: tuple[Path, ...]
    raw: Path | None
    date: str
    size: int


def _extension(path: Path) -> str:
    return path.suffix[1:].casefold()


def _is_link(info: os.stat_result) -> bool:
    # Includes Windows directory junctions and file reparse points on Python 3.11.
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
    )


def _directory(folder: Path) -> Path:
    info = folder.lstat()
    if not stat.S_ISDIR(info.st_mode) or _is_link(info):
        raise ValueError(f"{folder} 不是可用目录，已跳过链接或重解析点")
    return folder


def _root(path: Path) -> Path:
    path = _directory(Path(os.path.abspath(path))).resolve(strict=True)
    if any(part.casefold() in {"$recycle.bin", "recycler", ".trashes", ".trash"} for part in path.parts):
        raise ValueError("请先从回收站还原素材")
    return _directory(path)


def _stamp(info: os.stat_result) -> Stamp:
    if not stat.S_ISREG(info.st_mode) or _is_link(info):
        raise ValueError("不是普通文件，已跳过")
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns


def _identity(paths: tuple[Path, ...], stamps: list[Stamp]) -> str:
    digest = hashlib.sha256()
    for path, stamp in zip(paths, stamps, strict=True):
        digest.update(os.fsencode(os.path.normcase(path)))
        digest.update(b"\0")
        digest.update(str(stamp).encode("ascii"))
    return digest.hexdigest()


def _natural(shot: Shot) -> tuple:
    parts = _DIGITS.split(shot.files[0].name.casefold())
    parts[1::2] = map(int, parts[1::2])
    return parts, str(shot.files[0])


def scan(root: Path, recursive: bool = True, progress: Progress = None) -> list[Shot]:
    """Index metadata stamps only. Progress counts physical files, not merged shots."""
    pending = [_root(root)]
    shots: list[Shot] = []
    count = 0

    def emit(*group: tuple[Path, Stamp]) -> None:
        files = tuple(pair[0] for pair in group)
        stamps = [pair[1] for pair in group]
        primary, extension = files[0], _extension(files[0])
        raw = files[-1] if _extension(files[-1]) in RAW else None
        try:
            day = date.fromtimestamp(stamps[0][3] / 1e9).isoformat()
        except (ValueError, OverflowError, OSError):
            day = "1970-01-01"
        shots.append(Shot(_identity(files, stamps), primary.stem,
                          "video" if extension in VIDEOS else "photo",
                          files, raw, day, sum(stamp[2] for stamp in stamps)))

    while pending:
        folder = _directory(pending.pop())
        groups: dict[str, list[tuple[Path, Stamp]]] = {}
        with os.scandir(folder) as directory:
            for entry in directory:
                if entry.name.startswith(".") or entry.name.casefold() in {"$recycle.bin", "recycler"}:
                    continue
                try:
                    if entry.is_symlink():
                        continue
                    is_dir = entry.is_dir(follow_symlinks=False)
                    if is_dir and not recursive:
                        continue
                    ext = entry.name.rpartition(".")[2].casefold()
                    if not is_dir and ext not in SUPPORTED:
                        continue
                    # DirEntry.stat on Windows omits the volume and file IDs used for stale-mark safety.
                    info = os.lstat(entry.path) if os.name == "nt" else entry.stat(follow_symlinks=False)
                except FileNotFoundError:
                    continue
                if _is_link(info) or getattr(info, "st_file_attributes", 0) & (
                    stat.FILE_ATTRIBUTE_SYSTEM | stat.FILE_ATTRIBUTE_HIDDEN
                ):
                    continue
                path = Path(entry.path)
                if stat.S_ISDIR(info.st_mode):
                    if recursive and ext not in {"app", "photoslibrary", "photolibrary", "bundle"}:
                        pending.append(path)
                elif stat.S_ISREG(info.st_mode) and ext in SUPPORTED:
                    candidate = path, _stamp(info)
                    if ext in RAW or ext in COMPANIONS:
                        groups.setdefault(path.stem.casefold(), []).append(candidate)
                    else:
                        emit(candidate)
                    count += 1
                    if progress and count % 256 == 0:
                        progress(count)

        for members in groups.values():
            if len(members) == 2:
                raw = next((m for m in members if _extension(m[0]) in RAW), None)
                preview_file = next((m for m in members if _extension(m[0]) in COMPANIONS), None)
                if raw is not None and preview_file is not None:
                    emit(preview_file, raw)
                    continue
            # Never guess which RAW belongs to ambiguous copies.
            for single in members:
                emit(single)
    if progress:
        progress(count)
    shots.sort(key=_natural)
    return shots


# A single, serialized thumbnail cache keeps the GUI workers' resident memory small.
# Cached images are expendable. A locked/read-only cache must not block previewing material.
_CACHE_LIMIT = 512 * 1024 * 1024
_cache_lock = threading.RLock()
_cache_db: sqlite3.Connection | None = None
_cache_folder: Path | None = None


def _cache_root() -> Path:
    base = os.getenv("LUMACULL_TEST_HOME")
    return (Path(base) if base else Path(os.getenv("LOCALAPPDATA") or Path.home()) / "LumaCull") / "thumbs"


def _cache() -> sqlite3.Connection:
    global _cache_db, _cache_folder
    folder = _cache_root()
    if _cache_db is not None and folder != _cache_folder:
        _cache_db.close()
        _cache_db = None
    if _cache_db is None:
        folder.mkdir(parents=True, exist_ok=True)
        _directory(folder)
        db = sqlite3.connect(folder / "previews-v1.sqlite", timeout=0.2, check_same_thread=False,
                             isolation_level=None)
        db.execute("PRAGMA journal_mode = WAL")
        db.execute("PRAGMA synchronous = NORMAL")
        db.execute("CREATE TABLE IF NOT EXISTS thumb(k TEXT PRIMARY KEY, image BLOB NOT NULL)")
        _cache_db, _cache_folder = db, folder
    return _cache_db


def _get_thumbnail(key: str) -> Image.Image | None:
    try:
        with _cache_lock:
            row = _cache().execute("SELECT image FROM thumb WHERE k=?", (key,)).fetchone()
        if row:
            with Image.open(io.BytesIO(row[0])) as image:
                return image.convert("RGB")
    except (OSError, ValueError, sqlite3.Error):
        pass
    return None


def _put_thumbnail(key: str, image: Image.Image) -> None:
    with suppress(OSError, ValueError, sqlite3.Error):
        stream = io.BytesIO()
        image.save(stream, format="JPEG", quality=89)
        with _cache_lock:
            db = _cache()
            db.execute("INSERT OR REPLACE INTO thumb VALUES(?,?)", (key, stream.getvalue()))
            if db.total_changes % 128 == 0:
                used = db.execute(
                    "SELECT (page_count-freelist_count)*page_size "
                    "FROM pragma_page_count, pragma_freelist_count, pragma_page_size"
                ).fetchone()[0]
                if used > _CACHE_LIMIT:
                    db.execute("DELETE FROM thumb WHERE rowid IN (SELECT rowid FROM thumb "
                               "ORDER BY rowid LIMIT (SELECT count(*)/4+1 FROM thumb))")


def clear_cache() -> None:
    """Remove just our thumbnail database contents. Never touch the source tree or decisions."""
    global _cache_db
    with _cache_lock:
        db = _cache()
        try:
            db.execute("DELETE FROM thumb")
            db.execute("VACUUM")
            db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        finally:
            db.close()
            _cache_db = None


# EXIF identifiers used across JPEG, HEIF and TIFF-based RAW containers.
_ORIENTATION, _MAKE, _MODEL, _TIME = 274, 271, 272, 306
_CAPTURE, _DIGITIZED, _ISO, _FOCAL, _FNUMBER, _EXPOSURE, _LENS = 36867, 36868, 34855, 37386, 33437, 33434, 42036
_TIFF_TAGS = {_ORIENTATION, _MAKE, _MODEL, _TIME, _CAPTURE, _DIGITIZED, _ISO,
              _FOCAL, _FNUMBER, _EXPOSURE, _LENS, 256, 257, 273, 279, 330, 513, 514, 34665, 40962, 40963}


def _raw_headers(path: Path) -> tuple[dict, list[tuple[int, int, int, int]]]:
    """Read only bounded TIFF IFD entries, including Nikon SubIFDs, never full RAW strips."""
    tags, previews = {}, []
    with path.open("rb") as f:
        header = f.read(8)
        if header == b"FUJIFILM":
            # RAF starts with a big-endian offset and length for the EXIF-bearing JPEG.
            f.seek(84)
            pair = f.read(8)
            if len(pair) == 8:
                offset, length = struct.unpack(">II", pair)
                if 96 <= offset and 128 <= length <= 48 << 20 and offset + length <= os.fstat(f.fileno()).st_size:
                    f.seek(offset)
                    with Image.open(io.BytesIO(f.read(min(length, 256 << 10)))) as im:
                        exif = im.getexif()
                        tags.update(exif)
                        tags.update(exif.get_ifd(34665))
                        previews.append((offset, length, im.width, im.height))
                        tags[256], tags[257] = im.size
            return tags, previews
        if header[4:] == b"ftyp":
            # CR3 holds separate TIFF blocks for the camera IFD and exposure IFD.
            f.seek(0)
            block = f.read(256 << 10)
            for name in (b"CMT1", b"CMT2"):
                i = block.find(name)
                if i < 4:
                    continue
                length = int.from_bytes(block[i-4:i], "big")
                if 16 <= length <= len(block) - i + 4:
                    with suppress(OSError, ValueError, SyntaxError, TypeError, struct.error):
                        exif = Image.Exif()
                        exif.load(block[i+4:i+length-4])
                        tags.update({key: exif[key] for key in _TIFF_TAGS if key in exif})
            return tags, previews
        if header[:4] not in (b"II*\x00", b"MM\x00*"):
            return {}, []
        endian = "<" if header[:2] == b"II" else ">"
        size = os.fstat(f.fileno()).st_size

        def uint(data: bytes) -> int:
            return int.from_bytes(data, "little" if endian == "<" else "big")

        def read(offset: int, length: int) -> bytes:
            if offset < 8 or offset + length > size:
                return b""
            f.seek(offset)
            return f.read(length)

        queue, seen = [uint(header[4:])], set()
        width = height = 0
        while queue and len(seen) < 16:
            pos = queue.pop()
            if not pos or pos in seen:
                continue
            seen.add(pos)
            count = uint(read(pos, 2))
            if not 0 < count <= 1024:
                continue
            table = read(pos + 2, count * 12 + 4)
            if len(table) != count * 12 + 4:
                continue
            queue.append(uint(table[-4:]))
            values = {}
            for tag, kind, length, value in struct.iter_unpack(endian + "HHI4s", table[:-4]):
                if tag not in _TIFF_TAGS or kind not in {2, 3, 4, 5, 13}:
                    continue
                n = length * {2: 1, 3: 2, 4: 4, 5: 8, 13: 4}[kind]
                if not 0 < n <= 512:
                    continue
                data = value[:n] if n <= 4 else read(uint(value), n)
                if len(data) != n:
                    continue
                if tag in (330, 34665):
                    if kind in (4, 13) and length <= 16:
                        queue.extend(v for v, in struct.iter_unpack(endian + "I", data))
                elif kind == 2:
                    values[tag] = data.rstrip(b"\0").decode("utf-8", "replace").strip()
                elif kind == 5:
                    values[tag] = uint(data[:4]) / max(1, uint(data[4:8]))
                elif length == 1:
                    values[tag] = uint(data)
            for key, val in values.items():
                tags.setdefault(key, val)
            w, h = values.get(40962, values.get(256, 0)), values.get(40963, values.get(257, 0))
            if isinstance(w, int) and isinstance(h, int) and w * h > width * height:
                width, height = w, h
            for addr, length in ((513, 514), (273, 279)):
                offset, n = values.get(addr), values.get(length)
                if (isinstance(offset, int) and isinstance(n, int) and 128 <= n <= 48 << 20
                        and offset + n <= size and read(offset, 2) == b"\xff\xd8"):
                    # Read just the SOF header so the smallest adequate JPEG can be selected.
                    # Z-series NEFs often have both a 1 MP and a 45 MP JPEG.
                    x = y = 0
                    with suppress(OSError, ValueError):
                        with Image.open(io.BytesIO(read(offset, min(n, 65536)))) as thumb:
                            x, y = thumb.size
                    previews.append((offset, n, x, y))
        previews.sort(key=lambda entry: (entry[2] * entry[3], entry[1]), reverse=True)
        if previews:
            _, _, x, y = previews[0]
            if x and y and x >= width * 0.97 and y >= height * 0.97:
                width, height = x, y  # crop away optical black margins
        tags[256], tags[257] = width, height
    return tags, previews


def _photo(image: Image.Image, side: int, orientation: int = 1) -> Image.Image:
    if side > 0:
        image.thumbnail((side, side), Image.Resampling.LANCZOS, reducing_gap=2.0)
    if orientation != 1 and image.getexif().get(_ORIENTATION, 1) == 1:
        image.getexif()[_ORIENTATION] = orientation
    upright = ImageOps.exif_transpose(image)
    return upright if upright.mode == "RGB" else upright.convert("RGB")


def _raw_preview(path: Path, side: int) -> Image.Image:
    # Camera JPEG first for fast browsing and for NEF variants unsupported by LibRaw.
    tags, previews = _raw_headers(path)

    def embedded(allow_small: bool = False) -> Image.Image | None:
        candidates = list(reversed([p for p in previews if side > 0 and max(p[2:]) >= side]))
        candidates.extend(p for p in previews if p not in candidates)
        for offset, length, _, _ in candidates:
            with suppress(OSError, ValueError):
                with path.open("rb") as f:
                    f.seek(offset)
                    with Image.open(io.BytesIO(f.read(length))) as image:
                        if allow_small or max(image.size) >= min(side, 800):
                            return _photo(image, side, tags.get(_ORIENTATION, 1))
        return None

    if side > 0:
        rendered = embedded()
        if rendered is not None:
            return rendered

    import rawpy
    try:
        # A stream preserves non-ASCII paths on Windows.
        with path.open("rb") as f, rawpy.imread(f) as raw:
            if side > 0:
                with suppress(rawpy.LibRawNoThumbnailError, rawpy.LibRawUnsupportedThumbnailError, OSError):
                    thumb = raw.extract_thumb()
                    image = (Image.open(io.BytesIO(thumb.data)) if thumb.format == rawpy.ThumbFormat.JPEG
                             else Image.fromarray(thumb.data))
                    with image:
                        if max(image.size) >= min(side, 800):
                            return _photo(image, side, {3: 3, 5: 8, 6: 6}.get(raw.sizes.flip, 1))
            half = 0 < side <= max(raw.sizes.width, raw.sizes.height) // 2
            with Image.fromarray(raw.postprocess(use_camera_wb=True, half_size=half)) as image:
                return _photo(image, side)
    except rawpy.LibRawError:
        rendered = embedded(allow_small=True)
        if rendered is None:
            raise
        return rendered


def _video(path: Path, side: int | None) -> Image.Image | tuple[int, int, float]:
    import cv2
    capture = cv2.VideoCapture(str(path))
    try:
        if not capture.isOpened():
            raise ValueError("视频格式无法解码")
        if side is None:
            fps, count = capture.get(cv2.CAP_PROP_FPS), capture.get(cv2.CAP_PROP_FRAME_COUNT)
            seconds = count / fps if fps > 0 and count > 0 else 0
            return (int(capture.get(cv2.CAP_PROP_FRAME_WIDTH)), int(capture.get(cv2.CAP_PROP_FRAME_HEIGHT)),
                    seconds if math.isfinite(seconds) else 0)
        ok, frame = capture.read()
        if not ok:
            raise ValueError("无法读取视频首帧")
        if 0 < side < max(frame.shape[:2]):
            factor = side / max(frame.shape[:2])
            frame = cv2.resize(frame, (max(1, round(frame.shape[1] * factor)),
                                       max(1, round(frame.shape[0] * factor))), interpolation=cv2.INTER_AREA)
        return Image.fromarray(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB))
    finally:
        capture.release()


def preview(shot: Shot, side: int = 512, raw: bool = False) -> Image.Image:
    """Return a fresh, upright RGB image. side=0 decodes at native resolution."""
    if side < 0:
        raise ValueError("预览尺寸必须大于或等于零")
    key = f"{shot.id}-{side}-{int(raw)}" if 0 < side <= 512 else None
    if key:
        cached = _get_thumbnail(key)
        if cached is not None:
            return cached
    path = shot.raw if raw and shot.raw else shot.files[0]
    if shot.kind == "video":
        image = _video(path, side)
    elif path == shot.raw:
        image = _raw_preview(path, side)
    else:
        try:
            with Image.open(path) as source:
                image = _photo(source, side)
        except (ValueError, OSError):
            if shot.raw is None:
                raise
            image = _raw_preview(shot.raw, side)
    if key:
        _put_thumbnail(key, image)
    return image


def _capture_day(value, fallback: str) -> str:
    with suppress(ValueError):
        return date.fromisoformat(str(value).strip()[:10].replace(":", "-")).isoformat()
    return fallback


def _parameters(tags: dict) -> dict[str, str]:
    def text(tag: int) -> str:
        value = tags.get(tag) or ""
        if isinstance(value, bytes):
            value = value.decode("utf-8", "replace")
        cleaned = str(value).strip("\0 \t\n\r")
        return cleaned if cleaned.strip("-—_ ") else ""

    parts = dict(make=text(_MAKE), model=text(_MODEL), lens=text(_LENS), focal="", aperture="",
                 shutter="", iso="", capture_date="")
    for tag in (_FOCAL, _FNUMBER, _EXPOSURE, _ISO):
        with suppress(ValueError, TypeError, OverflowError, ZeroDivisionError):
            n = float(tags.get(tag))
            if not math.isfinite(n) or n <= 0:
                continue
            if tag == _FOCAL:
                parts["focal"] = f"{n:g} mm"
            elif tag == _FNUMBER:
                parts["aperture"] = f"f/{n:g}"
            elif tag == _EXPOSURE:
                parts["shutter"] = f"1/{round(1/n)} s" if n < 0.5 else f"{n:g} s"
            else:
                parts["iso"] = f"ISO {int(n)}"
    for field in (_CAPTURE, _DIGITIZED, _TIME):
        day = _capture_day(text(field), "")
        if day:
            parts["capture_date"] = day
            break
    parts["camera"] = parts["model"] or parts["make"]
    parts["details"] = "  ·  ".join(parts[k] for k in ("lens", "focal", "aperture", "shutter", "iso") if parts[k])
    return parts


def metadata(shot: Shot) -> dict:
    path = shot.files[0]
    tags = {}
    width = height = 0
    duration = 0.0
    if shot.kind == "video":
        with suppress(ValueError, OSError, OverflowError):
            width, height, duration = _video(path, None)
    elif path != shot.raw:
        with suppress(ValueError, OSError, TypeError, SyntaxError):
            with Image.open(path) as image:
                width, height = image.size
                exif = image.getexif()
                tags.update(exif)
                tags.update(exif.get_ifd(34665))
    if shot.raw is not None:
        # Most paired JPEGs already have complete EXIF. Avoid the second disk read.
        required = (_CAPTURE, _MODEL, _MAKE, _FOCAL, _FNUMBER, _ISO, _EXPOSURE, _LENS)
        if not width or not all(tags.get(key) for key in required):
            with suppress(OSError, ValueError):
                raw_tags, _ = _raw_headers(shot.raw)
                if not width:
                    width, height = raw_tags.get(256, 0), raw_tags.get(257, 0)
                for key, value in raw_tags.items():
                    if not tags.get(key):
                        tags[key] = value
        if not width:
            import rawpy
            with suppress(OSError, rawpy.LibRawError):
                with shot.raw.open("rb") as f, rawpy.imread(f) as raw:
                    width, height = raw.sizes.width, raw.sizes.height
                    tags.setdefault(_ORIENTATION, {5: 8, 6: 6}.get(raw.sizes.flip, 1))
    if tags.get(_ORIENTATION) in (5, 6, 7, 8):
        width, height = height, width
    parameters = _parameters(tags)
    return dict(date=parameters["capture_date"] or shot.date, duration=duration, width=width, height=height,
                **parameters)


# Filesystem transactions. File IDs, timestamps, root and non-link ancestry are checked
# at operation time. A stale selection must never be applied to a replacement file.
def _descend(base: Path, parts: tuple[str, ...], create: bool = False) -> Path:
    current = _directory(base)
    for part in parts:
        if not part or part in (".", "..") or Path(part).name != part:
            raise ValueError("素材路径无效")
        current = current / part
        if create:
            current.mkdir(exist_ok=True)
        _directory(current)
    return current


def _verify(shot: Shot, root: Path) -> tuple[list[Stamp], tuple[str, ...]]:
    if not 1 <= len(shot.files) <= 2:
        raise ValueError("无效的素材组合")
    parent = shot.files[0].parent
    if any(p.parent != parent or _extension(p) not in SUPPORTED for p in shot.files):
        raise ValueError("素材已不在原文件夹内")
    if len(shot.files) == 2:
        jpg, raw = shot.files
        if (_extension(jpg) not in COMPANIONS or _extension(raw) not in RAW
                or jpg.stem.casefold() != raw.stem.casefold()):
            raise ValueError("配对信息无效，请重新扫描")
    relative = parent.relative_to(root).parts
    _descend(root, relative)
    stamps = [_stamp(p.lstat()) for p in shot.files]
    if _identity(shot.files, stamps) != shot.id:
        raise ValueError("文件已更改或被替换，请重新扫描")
    return stamps, relative


def _verify_file(path: Path, expected: Stamp) -> None:
    if _stamp(path.lstat()) != expected:
        raise ValueError(f"{path.name} 已更改，请重新扫描")


def _rename_exclusive(source: Path, target: Path) -> None:
    # On Windows os.rename is an exclusive MoveFileExW without MOVEFILE_REPLACE_EXISTING.
    if os.path.lexists(target):
        raise FileExistsError(f"{target.name} 已存在")
    source.rename(target)


def _require_recycle(root: Path) -> None:
    if os.name != "nt":
        raise OSError("此程序仅使用 Windows 系统回收站")
    import ctypes
    if ctypes.windll.kernel32.GetDriveTypeW(ctypes.c_wchar_p(root.anchor)) != 3:  # DRIVE_FIXED
        raise OSError("此位置不支持可靠回收，请先将素材复制到本地固定磁盘")


def _recycle(path: Path) -> None:
    """Use Shell recycling only. Abort if Shell proposes a permanent deletion."""
    import pythoncom
    from win32com.server.exception import COMException
    from win32com.server.policy import DesignatedWrapPolicy
    from win32com.shell import shell, shellcon

    class RecycleGuard(DesignatedWrapPolicy):
        _com_interfaces_ = [shell.IID_IFileOperationProgressSink]
        _public_methods_ = ["PreDeleteItem", "PostDeleteItem", "StartOperations",
                            "FinishOperations", "UpdateProgress", "ResetTimer",
                            "PauseTimer", "ResumeTimer"]
        received = False

        def __init__(self):
            self._wrap_(self)

        def PreDeleteItem(self, flags, item):
            if not flags & 0x80:  # TSF_DELETE_RECYCLE_IF_POSSIBLE
                # pywin32 ignores Python return codes. An exception returns a failing HRESULT.
                raise COMException(desc="拒绝永久删除", scode=-2147467260)  # E_ABORT

        def PostDeleteItem(self, flags, item, result, recycled):
            self.received = result >= 0 and recycled is not None

        def _noop(self, *args):
            pass

        StartOperations = FinishOperations = UpdateProgress = ResetTimer = PauseTimer = ResumeTimer = _noop

    def execute():
        operation = pythoncom.CoCreateInstance(shell.CLSID_FileOperation, None,
                                               pythoncom.CLSCTX_ALL, shell.IID_IFileOperation)
        recycle_on_delete, add_undo_record = 0x00080000, 0x20000000
        operation.SetOperationFlags(
            recycle_on_delete | add_undo_record | shellcon.FOFX_EARLYFAILURE
            | shellcon.FOF_SILENT | shellcon.FOF_NOERRORUI | shellcon.FOF_NOCONFIRMATION
            | shellcon.FOF_WANTNUKEWARNING | shellcon.FOF_NO_CONNECTED_ELEMENTS
        )
        guard = RecycleGuard()
        # IFileOperationProgressSink is a gateway-only COM interface in pywin32.
        # Construct its gateway directly, without querying an IDispatch wrapper.
        sink = pythoncom.WrapObject(guard, shell.IID_IFileOperationProgressSink)
        item = shell.SHCreateItemFromParsingName(str(path), None, shell.IID_IShellItem)
        operation.DeleteItem(item, sink)
        result = operation.PerformOperations()
        if result or operation.GetAnyOperationsAborted() or not guard.received:
            raise OSError("系统未确认回收，请检查回收站和原目录")

    pythoncom.CoInitializeEx(pythoncom.COINIT_APARTMENTTHREADED)
    try:
        execute()
    finally:
        pythoncom.CoUninitialize()


def _trash_one(shot: Shot, stamps: list[Stamp]) -> None:
    if len(shot.files) == 1:
        path = shot.files[0]
        _verify_file(path, stamps[0])
        _recycle(path)
        if os.path.lexists(path):
            raise OSError("回收未完成，请检查文件是否正被其他程序使用")
        return

    # Submit one directory to the Shell instead of two independent delete operations.
    # If the app is interrupted, the visible folder is beside the originals.
    parent = shot.files[0].parent
    stage = Path(tempfile.mkdtemp(prefix=f"LumaCull {shot.name[:48]} - ", dir=parent))
    moved: list[tuple[Path, Path, Stamp]] = []
    try:
        for path, stamp in zip(shot.files, stamps, strict=True):
            _directory(parent)
            _directory(stage)
            _verify_file(path, stamp)
            target = stage / path.name
            _rename_exclusive(path, target)
            moved.append((path, target, stamp))
        if {item.name for item in stage.iterdir()} != {path.name for path in shot.files}:
            raise ValueError("临时文件夹出现其他文件，操作已停止")
        for _, staged, stamp in moved:
            _verify_file(staged, stamp)
        _recycle(stage)
        if os.path.lexists(stage):
            raise OSError("回收未完成，请检查磁盘权限")
    except BaseException as error:
        if not os.path.lexists(stage):
            raise OSError(f"请检查系统回收站中的 {stage.name}") from error
        failures = []
        for original, staged, stamp in reversed(moved):
            try:
                _directory(parent)
                _directory(stage)
                _verify_file(staged, stamp)
                _rename_exclusive(staged, original)
            except (OSError, ValueError):
                failures.append(original.name)
        with suppress(OSError):
            stage.rmdir()  # Only ever removes an empty transaction folder.
        if failures:
            raise OSError(f"部分文件需要从 {stage} 手动还原，未覆盖同名文件") from error
        raise


def _export_one(shot: Shot, stamps: list[Stamp], destination: Path, reserve_xmp=False) -> None:
    def check_sidecar():
        if reserve_xmp and shot.raw:
            sidecar = (destination / shot.raw.name).with_suffix(".xmp")
            if os.path.lexists(sidecar) or os.path.lexists(sidecar.with_suffix(".XMP")):
                raise ValueError("目标已有同名 XMP，已跳过整组")

    check_sidecar()
    targets = [destination / p.name for p in shot.files]
    for target in targets:
        if os.path.lexists(target):
            raise FileExistsError(f"{target.name} 已存在")
    # Only temp copies we created and whose file IDs still match can be removed on error.
    copies: list[tuple[Path, tuple[int, int]]] = []
    try:
        for source, stamp in zip(shot.files, stamps, strict=True):
            _verify_file(source, stamp)
            _directory(destination)
            with source.open("rb") as original:
                info = os.fstat(original.fileno())
                if _stamp(info) != stamp:
                    raise ValueError("打开后文件身份已变更")
                with tempfile.NamedTemporaryFile(dir=destination, prefix=".lumacull-",
                                                 suffix=".part", delete=False) as output:
                    stage = Path(output.name)
                    copies.append((stage, _stamp(os.fstat(output.fileno()))[:2]))
                    shutil.copyfileobj(original, output, length=4 << 20)
                if _stamp(os.fstat(original.fileno())) != stamp or stage.stat().st_size != stamp[2]:
                    raise ValueError("复制过程中文件已更改，请刷新")
            os.utime(stage, ns=(info.st_atime_ns, info.st_mtime_ns))
        check_sidecar()
        for i, target in enumerate(targets):
            stage, file_id = copies[i]
            _directory(destination)
            if _stamp(stage.lstat())[:2] != file_id:
                raise ValueError("临时副本已变更")
            _rename_exclusive(stage, target)
            copies[i] = target, file_id
    except BaseException:
        for copy, file_id in copies:
            with suppress(OSError, ValueError):
                _directory(destination)
                if _stamp(copy.lstat())[:2] == file_id:
                    copy.unlink()
        raise


def _explain(error: Exception) -> str:
    if isinstance(error, FileNotFoundError):
        return "找不到文件，请刷新并检查磁盘连接"
    if isinstance(error, FileExistsError):
        return "目标内已有同名文件，已跳过整组"
    if isinstance(error, PermissionError):
        return "没有访问权限，请检查目录权限并关闭占用文件的程序"
    return str(error) or "操作失败，请检查文件夹权限"


def _process(shots: Iterable[Shot], root: Path, destination: Path | None,
             progress: Progress, reserve_xmp=()) -> tuple[list[str], list[str]]:
    completed, failures = [], []
    try:
        root = _root(root)
        if destination is None:
            _require_recycle(root)
        else:
            destination = _root(destination)
            if root.samefile(destination):
                raise ValueError("导出目录与素材目录相同，请选择其他文件夹")
    except Exception as error:
        return [], [_explain(error)]
    for index, shot in enumerate(shots, 1):
        try:
            stamps, relative = _verify(shot, root)
            if destination is None:
                _trash_one(shot, stamps)
            else:
                _export_one(shot, stamps, _descend(destination, relative, create=True), shot.id in reserve_xmp)
            completed.append(shot.id)
        except Exception as error:
            failures.append(f"{shot.name}  ·  {_explain(error)}")
        if progress:
            progress(index)
    return completed, failures


def trash(shots: list[Shot], root: Path, progress: Progress = None) -> tuple[list[str], list[str]]:
    return _process(shots, root, None, progress)


def export(shots: list[Shot], root: Path, destination: Path,
           progress: Progress = None, *, reserve_xmp=()) -> tuple[list[str], list[str]]:
    if destination is None:
        return [], ["请选择导出目录"]
    return _process(shots, root, destination, progress, reserve_xmp)
