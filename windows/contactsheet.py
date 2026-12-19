"""A4 JPEG proof sheets. One page and one decoded thumbnail in memory at a time."""
from __future__ import annotations

import io
import math
import os
from dataclasses import dataclass, field
from pathlib import Path

from PIL import Image, ImageCms, ImageDraw, ImageFont, ImageOps

import engine
import frames

A4 = (2480, 3508)
LAYOUTS = {20: (4, 5), 12: (3, 4)}
PAPER, TILE, INK, GOLD = "#FCFBF8", "#EEECE7", "#222326", "#A76725"
_SRGB = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB"))


def scopes(shots, visible, selected, marks):
    """Freeze the displayed ordering before opening the dialog; pair and video filtering is by shot."""
    def allowed(shot):
        return shot.kind == "photo" and marks.get(shot.id, (0, 0))[0] != -1

    filtered = [s for s in visible if allowed(s)]
    return [("当前选择", [s for s in filtered if s.id in selected]),
            ("全部已保留", [s for s in shots if s.kind == "photo" and marks.get(s.id, (0, 0))[0] == 1]),
            ("当前筛选结果", filtered)]


def _thumbnail(shot, size, preview):
    engine._verify(shot, shot.files[0].parent)
    side = 256 if preview else max(size)
    with engine.preview(shot, side) as photo:
        profile = photo.info.get("icc_profile")
        if profile:
            try:
                source = ImageCms.ImageCmsProfile(io.BytesIO(profile))
                ImageCms.profileToProfile(photo, source, _SRGB, outputMode="RGB", inPlace=True)
            except (ImageCms.PyCMSError, OSError, ValueError):
                pass
        return ImageOps.contain(photo, size, Image.Resampling.LANCZOS)


def _star(draw, cx, cy, radius):
    points = []
    for i in range(10):
        angle = i * math.pi / 5
        r = radius if i % 2 == 0 else radius * .47
        points.append((cx + math.sin(angle) * r, cy - math.cos(angle) * r))
    draw.polygon(points, fill=GOLD)


class _Page:
    def __init__(self, count, page, capacity, preview):
        self.scale = .25 if preview else 1.
        self.image = Image.new("RGB", tuple(self.px(n) for n in A4), PAPER)
        self.draw = ImageDraw.Draw(self.image)
        self.fonts = {}
        self.cols, rows = LAYOUTS[capacity]
        self.width = (A4[0] - 2*128 - (self.cols-1)*48) // self.cols
        self.height = (A4[1] - 302 - 222 - (rows-1)*52) // rows
        self.offset = (page-1) * capacity
        self.text("Contact sheet", 128, 153, 95, "roman")
        self.text(f"PAGE  {page:02d}  /  {math.ceil(count/capacity):02d}", 2352, 176, 44,
                  "mono", right=True)
        self.line(128, 247, 2352, "#CBC6BE", 3)
        self.line(128, 247, 351, GOLD, 8)
        self.line(128, 3340, 2352, "#CBC6BE", 3)
        self.text(f"{self.offset+1:03d}  —  {min(page*capacity, count):03d}", 128, 3412, 38, "mono")
        self.text(f"{count:,}  {'PHOTOS' if count != 1 else 'PHOTO'}", 2352, 3412, 36, "bold", right=True)

    def px(self, n):
        return round(n * self.scale)

    def line(self, x, y, end, color, width):
        self.draw.line((self.px(x), self.px(y), self.px(end), self.px(y)), fill=color, width=max(1, self.px(width)))

    def text(self, text, x, y, size, style, color=INK, right=False, limit=None):
        path = frames._font_file(style)
        if any(ord(c) > 0x2FFF for c in text):
            path = frames._font_file("cjk") or path
        key = (path, self.px(size))
        if key not in self.fonts:
            try:
                self.fonts[key] = ImageFont.truetype(*key) if path else ImageFont.load_default(size=key[1])
            except OSError:
                self.fonts[key] = ImageFont.load_default(size=key[1])
        font = self.fonts[key]
        if limit and self.draw.textlength(text, font=font) > self.px(limit):
            # Retain the identifying sequence number at the end of long camera filenames.
            lo, hi = 1, len(text)
            while lo + 1 < hi:
                mid = (lo + hi) // 2
                value = text[:mid//2] + "…" + text[-((mid+1)//2):]
                if self.draw.textlength(value, font=font) <= self.px(limit):
                    lo = mid
                else:
                    hi = mid
            text = text[:lo//2] + "…" + text[-((lo+1)//2):]
        self.draw.text((self.px(x), self.px(y)), text, fill=color, font=font, anchor="rm" if right else "lm")

    def add(self, index, shot, stars):
        x = 128 + index % self.cols * (self.width + 48)
        y = 302 + index // self.cols * (self.height + 52)
        h = self.height - 80
        left, top = self.px(x), self.px(y)
        w_px, h_px = self.px(self.width), self.px(h)
        self.draw.rectangle((left, top, left+w_px-1, top+h_px-1), fill=TILE)
        issue = None
        try:
            with _thumbnail(shot, (w_px, h_px), self.scale < 1) as thumb:
                self.image.paste(thumb, (left + (w_px-thumb.width)//2, top + (h_px-thumb.height)//2))
        except Exception as exc:
            issue = f"{shot.files[0].name} · {exc}"
            self.text("UNAVAILABLE", x + 40, y+h/2, 38, "bold", "#954634")
        mid = y + h + 45
        number = f"{self.offset+index+1:03d}"
        indent = 87 + (len(number)-3)*23
        self.text(number, x, mid, 36, "mono", GOLD)
        stars = min(max(0, stars), 5)
        self.text(frames._text(shot.name), x + indent, mid, 37, "bold",
                  limit=self.width - indent - (35*stars + 14 if stars else 0))
        for i in range(stars):
            _star(self.draw, self.px(x+self.width-16-35*i), self.px(mid), self.px(16))
        return issue


@dataclass
class Result:
    pages: list[Path] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)
    printed: int = 0
    stopped: bool = False


def render(shots, ratings, page=1, capacity=20, *, preview=False, stop=None, progress=None):
    """Return a PIL page, failed slots and their explanations. Cancellation discards incomplete pages."""
    if capacity not in LAYOUTS or not 1 <= page <= math.ceil(len(shots) / capacity):
        raise ValueError("联系表页码或布局无效")
    sheet = _Page(len(shots), page, capacity, preview)
    errors = []
    try:
        for i, shot in enumerate(shots[sheet.offset:sheet.offset + capacity]):
            if stop and stop.is_set():
                sheet.image.close()
                return None, []
            if shot.kind != "photo":
                raise ValueError("联系表仅支持照片")
            if issue := sheet.add(i, shot, ratings.get(shot.id, 0)):
                errors.append(issue)
            if progress:
                progress(sheet.offset + i + 1, len(shots))
        return sheet.image, errors
    except Exception:
        sheet.image.close()
        raise


def _save(image, folder, page):
    for index in range(1, 10001):
        extra = "" if index == 1 else f"-{index}"
        path = folder / f"LumaCull-Contact-{page:03d}{extra}.jpg"
        try:
            output = path.open("xb")
        except FileExistsError:
            continue
        with output:
            stamp = os.fstat(output.fileno())
            try:
                image.save(output, "JPEG", quality=95, subsampling=0, dpi=(300, 300), icc_profile=_SRGB.tobytes())
                output.flush()
            except Exception:
                output.close()
                if path.exists() and os.path.samestat(stamp, path.lstat()):
                    path.unlink()
                raise
        return path
    raise FileExistsError("重名文件过多，请选择其他输出目录")


def export(shots, ratings, folder, capacity=20, *, stop=None, progress=None):
    if not shots or capacity not in LAYOUTS or any(s.kind != "photo" for s in shots):
        raise ValueError("请选择照片和有效的联系表布局")
    directory = engine._root(folder)
    result = Result()
    for page in range(1, math.ceil(len(shots) / capacity) + 1):
        try:
            image, errors = render(shots, ratings, page, capacity, stop=stop, progress=progress)
            if image is None or (stop and stop.is_set()):
                if image is not None:
                    image.close()
                result.stopped = True
                break
            result.errors.extend(errors)
            count = min(capacity, len(shots) - (page-1)*capacity) - len(errors)
            with image:
                if count:
                    result.pages.append(_save(image, directory, page))
                    result.printed += count
        except Exception as exc:
            result.errors.append(f"第 {page} 页无法保存，已停止导出 · {exc}")
            break
    return result
