"""Resolution-independent print frames. No network, GUI objects or writes to originals."""
from __future__ import annotations

from dataclasses import dataclass
from datetime import date
from functools import lru_cache
import os
from pathlib import Path
import re
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps
import engine

DESIGNS = {
    "none": "无边框", "signature": "相机签名", "paper": "留白画廊",
    "noir": "黑金夜幕", "film": "胶片印样", "split": "分栏杂志",
    "mist": "雾面衬底", "travel": "旅行明信片", "minimal": "极简细线",
}

# Typography uses local system fonts, not platform-dependent Qt painting on worker threads.
_FONT_FILES = {
    "sans": ("segoeui.ttf", "Arial.ttf", "DejaVuSans.ttf"),
    "bold": ("segoeuib.ttf", "Arial Bold.ttf", "DejaVuSans-Bold.ttf"),
    "black": ("ariblk.ttf", "Arial Black.ttf", "DejaVuSans-Bold.ttf"),
    "italic": ("arialbi.ttf", "Arial Bold Italic.ttf", "DejaVuSans-BoldOblique.ttf"),
    "serif": ("georgia.ttf", "Georgia.ttf", "DejaVuSerif.ttf"),
    "roman": ("georgiab.ttf", "Georgia Bold.ttf", "DejaVuSerif-Bold.ttf"),
    "script": ("georgiai.ttf", "Georgia Italic.ttf", "DejaVuSerif-Italic.ttf"),
    "mono": ("consola.ttf", "Courier New Bold.ttf", "DejaVuSansMono.ttf"),
    "cjk": ("msyh.ttc", "../Hiragino Sans GB.ttc", "NotoSansCJK-Regular.ttc"),
}


@lru_cache(maxsize=12)
def _font_file(style: str):
    win, mac, linux = _FONT_FILES[style]
    if sys.platform == "win32":
        path = Path(os.environ.get("WINDIR", "C:/Windows")) / "Fonts" / win
    elif sys.platform == "darwin":
        path = Path("/System/Library/Fonts/Supplemental") / mac
    else:
        path = Path("/usr/share/fonts/truetype/dejavu") / linux
    return str(path) if path.is_file() else ""


def _text(value) -> str:
    # Treat EXIF as untrusted input, including multiline metadata, corrupt tags and controls.
    if not isinstance(value, str):
        return ""
    return " ".join("".join(c if c.isprintable() else " " for c in value[:240]).split())


@dataclass(frozen=True)
class Caption:
    brand: str
    model: str
    lens: str
    day: str
    settings: tuple[str, ...]
    location: str
    author: str
    caption: str

    @classmethod
    def from_info(cls, shot: engine.Shot, info: dict, fields: dict | None = None):
        fields = fields or {}
        make, model = _text(info.get("make")), _text(info.get("model") or info.get("camera"))
        brand = re.sub(r"\s+(corporation|inc\.?|co\.,? ltd\.?)$", "", make, flags=re.I)
        for word in ("Nikon", "Canon", "SONY", "FUJIFILM", "Leica", "Hasselblad", "Panasonic",
                     "OLYMPUS", "RICOH", "PENTAX", "DJI", "Apple", "Kodak", "SIGMA", "OM SYSTEM"):
            if any(re.match(rf"^{re.escape(word)}(?:\s|$)", value, re.I) for value in (make, model)):
                brand = word
                break
        if brand:
            model = re.sub(rf"^{re.escape(brand)}(?:\s+|$)", "", model, flags=re.I).strip()
        if make and (model.casefold() == make.casefold() or _text(info.get("camera")) == make and not info.get("model")):
            model = ""
        lens = _text(info.get("lens"))
        if lens.casefold() in {"unknown", "none", "n/a", "manual lens no cpu", "----"}:
            lens = ""
        params = ("focal", "aperture", "shutter", "iso")
        values = [_text(info.get(k)) for k in params if fields.get(k, True)]
        settings = tuple(v for v in values if v)
        if (not settings and not lens and info.get("details")
                and all(fields.get(k, True) for k in (*params, "lens"))):
            settings = tuple(t for s in _text(info["details"]).split("·") if (t := s.strip()))
        # Never print a fallback file date as a camera capture date.
        try:
            day = date.fromisoformat(_text(info.get("capture_date"))).isoformat()
        except ValueError:
            day = ""
        return cls(brand if fields.get("brand", True) else "",
                   model if fields.get("camera", True) else "",
                   lens if fields.get("lens", True) else "",
                   day if fields.get("date", True) else "", settings,
                   _text(fields.get("location"))[:60], _text(fields.get("author"))[:60],
                   _text(fields.get("caption"))[:90])

    @property
    def camera(self):
        return "  ".join(x for x in (self.brand, self.model) if x)

    @property
    def exposure(self):
        return "     ".join(self.settings)


class _Print:
    """Design coordinates use a 1200-unit photo width. The photo is pasted last, unscaled."""
    def __init__(self, image: Image.Image, style: str, caption: Caption):
        self.src, self.c = image, caption
        self.scale = image.width / 1200
        self.h = image.height / self.scale
        self.style = style
        self.has_exif = bool(caption.camera or caption.lens or caption.settings or caption.day)
        self.fonts = {}

    def px(self, n):
        return round(n * self.scale)

    def mat(self, left, top, right, bottom, color):
        if not self.has_exif:
            bottom = {"signature": 36, "noir": 42, "paper": 78, "film": 70, "split": 42,
                      "mist": 81, "travel": 58, "minimal": 32}[self.style]
            if self.style == "split":
                left = 91
            if self.style == "film":
                top = 56
        self.origin = self.px(left), self.px(top)
        self.total_width = left + 1200 + right
        self.notes_at = self.h + top + bottom - {"film": 64, "travel": 39}.get(self.style, 20)
        self.extra = self.plan_notes()
        size = (self.src.width + self.px(left) + self.px(right),
                self.src.height + self.px(top) + self.px(bottom + self.extra))
        if color:
            self.out = Image.new("RGB", size, color)
        else:
            # Blur only a small backdrop. The foreground keeps every original pixel.
            down = min(1., 860 / max(self.src.size))
            dims = tuple(max(1, round(v * down)) for v in self.src.size)
            tiny = self.src.resize(dims, Image.Resampling.BILINEAR)
            down = min(1., 720 / max(size))
            tiny = ImageOps.fit(tiny.convert("RGB"), tuple(max(1, round(v * down)) for v in size))
            tiny = tiny.filter(ImageFilter.GaussianBlur(max(1, min(tiny.size) * .06))).point(lambda x: int(x * .58 + 9))
            self.out = tiny.resize(size, Image.Resampling.BILINEAR)
        self.d = ImageDraw.Draw(self.out)
        self.bottom = self.h + top

    def line(self, x, y, r, b, color, weight=1):
        self.d.line((self.px(x), self.px(y), self.px(r), self.px(b)), fill=color, width=max(1, self.px(weight)))

    def box(self, x, y, w, h, color, *, stroke=False, width=1, radius=0):
        xy = (self.px(x), self.px(y), self.px(x+w), self.px(y+h))
        self.d.rounded_rectangle(xy, radius=self.px(radius), fill=None if stroke else color,
                                 outline=color if stroke else None, width=max(1, self.px(width)))

    def typeface(self, name, size):
        key = (name, max(1, self.px(size)))
        if key not in self.fonts:
            path = _font_file(name)
            try:
                font = ImageFont.truetype(path, key[1]) if path else ImageFont.load_default(size=key[1])
            except OSError:
                font = ImageFont.load_default(size=key[1])
            self.fonts[key] = font
        return self.fonts[key]

    def text(self, value, x, y, width, size, color, style="sans", align="left"):
        """Shrink to fit naturally. Extremely long, nonstandard tags get a safe ellipsis."""
        if not value or width <= 0:
            return
        if any(ord(ch) > 0x2FFF for ch in value) and _font_file("cjk"):
            style = "cjk"
        font = self.typeface(style, size)
        target = max(1, self.px(width))
        l, t, r, b = self.d.textbbox((0, 0), value, font=font)
        if r-l > target:
            font = self.typeface(style, max(size * .6, size * target / (r-l) * .98))
            l, t, r, b = self.d.textbbox((0, 0), value, font=font)
            if r-l > target:
                lo, hi = 0, len(value)
                while hi > lo + 1:
                    middle = (lo + hi) // 2
                    if self.d.textlength(value[:middle] + "…", font=font) <= target:
                        lo = middle
                    else:
                        hi = middle
                value = value[:lo] + "…"
                l, t, r, b = self.d.textbbox((0, 0), value, font=font)
        shift = {"left": 0, "center": .5, "right": 1}[align] * (target - (r-l))
        self.d.text((round(self.px(x)+shift-l), round(self.px(y)-(b+t)/2)), value, fill=color, font=font)

    def wordmark(self, x, y, w, height, ink, color=True):
        mark = self.c.brand
        if not mark:
            return
        style = {"Nikon": "italic", "Canon": "roman", "SONY": "roman", "Leica": "script",
                 "Hasselblad": "italic", "FUJIFILM": "black"}.get(mark, "bold")
        if mark == "Nikon" and color:
            self.box(x, y-height*.5, w, height, "#ffda1c")
            ink = "#141414"
        elif mark == "Canon" and color:
            ink = "#b6222b"
        elif mark == "Leica" and color:
            self.box(x, y-height*.5, w, height, "#c92926", radius=height*.45)
            ink = "#ffffff"
        elif mark in ("SONY", "FUJIFILM") and color:
            self.line(x+2, y+height*.44, x+w-2, y+height*.44,
                      "#d85834" if mark == "SONY" else "#bd232d", 3)
        self.text(mark, x+5, y, w-10, height*.61, ink, style, "center")

    def signature(self):
        self.mat(0, 0, 0, 144, "#ffffff")
        y, c = self.bottom + 72, self.c
        origin = 38
        if c.brand:
            self.wordmark(38, y, 158, 70, "#181a1f")
            if c.model or c.lens:
                self.line(220, y-29, 220, y+29, "#d0d2d5", 2)
            origin = 244
        self.text(c.model, origin, y-15 if c.lens else y, 584-origin, 34, "#1b1d22", "bold")
        self.text(c.lens, origin, y+22 if c.model else y, 595-origin, 19, "#696d72")
        self.text(c.exposure, 614, y-15 if c.day else y, 548, 26, "#202226", "bold", "right")
        self.text(c.day.replace("-", "."), 620, y+23 if c.settings else y, 542, 19, "#6b6c72", "mono", "right")

    def paper(self):
        self.mat(71, 71, 71, 222, "#f7f4ed")
        y, c = self.bottom, self.c
        if self.has_exif:
            self.line(632, y+40, 710, y+40, "#a8845e", 2)
        self.text(c.camera, 120, y+83, 1102, 37, "#2e2a25", "serif", "center")
        lower = "      ·      ".join(s for s in (c.lens, c.day.replace("-", " / ")) if s)
        self.text(lower, 121, y+125, 1100, 20, "#877461", "script", "center")
        self.text(c.exposure, 121, y+166 if lower else y+133, 1100, 19, "#514f47", "mono", "center")

    def noir(self):
        self.mat(36, 36, 36, 166, "#151516")
        y, c = self.bottom, self.c
        gold = "#dcb77a"
        self.box(29, 29, 1214, self.h+14, "#786241", stroke=True, width=1.5)
        if c.camera or c.lens:
            self.line(45, y+54, 45, y+117, gold, 4)
        self.text(c.camera, 68, y+64 if c.lens else y+85, 500, 35, gold, "roman")
        self.text(c.lens, 68, y+107, 500, 20, "#cecbc2", "serif")
        self.text(c.exposure, 581, y+65 if c.day else y+84, 646, 25, "#f3efe5", "mono", "right")
        self.text(c.day.replace("-", "   /   "), 581, y+108 if c.settings else y+85, 646, 18, gold, "mono", "right")

    def film(self):
        self.mat(38, 90, 38, 140, "#171515")
        y, c = self.bottom, self.c
        amber = "#f3a94a"
        for x in range(40, 1240, 60):
            for top in (14, y+(95 if self.has_exif else 24)+self.extra):
                self.box(x, top, 32, 28, "#e8dcc2", radius=5)
        self.text(c.camera.upper(), 39, 67, 810, 23, amber, "mono")
        self.text(c.day.replace("-", " "), 864, 67, 370, 20, amber, "mono", "right")
        self.text(c.lens.upper(), 40, y+43, 490, 18, amber, "mono")
        self.text(c.exposure, 540, y+43, 695, 22, amber, "mono", "right")
        if self.has_exif:
            self.line(40, y+72+self.extra, 1236, y+72+self.extra, "#6a4933", 1)

    def split(self):
        self.mat(388, 30, 30, 30, "#f3f0e9")
        y, c = self.bottom, self.c
        k = min(1., (self.h+60) / 590)
        ink, accent = "#262829", "#a74c30"
        if not self.has_exif:
            self.line(34, 30, 34, y, ink, 2)
            self.line(34, 30, 34, min(y, 132), accent, 9)
            return
        self.line(38, 32*k, 348, 32*k, ink, 2)
        self.box(38, 52*k, 42, 11*k, accent)
        self.text(c.brand.upper(), 38, 116*k, 312, 41*k, accent, "black")
        self.text(c.model, 38, (170 if c.brand else 122)*k, 312, 44*k, ink, "serif")
        self.text(c.lens, 39, 228*k, 308, 22*k, "#67615a", "script")
        start = y + 30 - 250*k
        if c.settings:
            self.line(38, start, 348, start, "#9b9991")
        for i, setting in enumerate(c.settings[:4]):
            self.text(setting, 40, start+(33+i*40)*k, 300, 24*k, ink, "mono")
        self.line(38, y+30-69*k, 348, y+30-69*k, ink, 2)
        self.text(c.day.replace("-", "   /   "), 38, y+30-36*k, 309, 19*k, accent, "mono")

    def mist(self):
        self.mat(85, 81, 85, 205, None)
        y, c = self.bottom, self.c
        self.box(80, 76, 1210, self.h+10, "#f4f4f0")
        self.text(c.camera, 85, y+69, 1200, 34, "#ffffff", "bold", "center")
        self.text(c.exposure, 85, y+116, 1200, 25, "#f7f6f1", "mono", "center")
        sub = "     ·     ".join(s for s in (c.lens, c.day) if s)
        self.text(sub, 85, y+158, 1200, 19, "#e7e7e4", "sans", "center")

    def travel(self):
        self.mat(55, 54, 55, 186, "#fcf7ea")
        y, c = self.bottom, self.c
        red, blue = "#a9483c", "#243e54"
        edge = y + (181 if self.has_exif else 53) + self.extra
        for index, x in enumerate(range(6, 1288, 33)):
            self.line(x, edge, x+14, edge-14, red if index % 2 == 0 else blue, 9)
        self.text(c.camera, 58, y+55, 890, 39, blue, "script")
        self.text(c.lens, 60, y+100, 888, 19, "#82725f")
        self.text(c.exposure, 60, y+131 if c.lens else y+106, 888, 21, blue, "mono")
        if c.day:
            self.box(990, y+38, 261, 91, red, stroke=True, width=2, radius=8)
            self.box(997, y+45, 247, 77, red, stroke=True, width=1, radius=4)
            self.text(c.day.replace("-", "·"), 1004, y+83, 233, 34, red, "mono", "center")

    def minimal(self):
        self.mat(28, 28, 28, 92, "#ffffff")
        y, c = self.bottom, self.c
        self.box(18, 18, 1220, self.h+20, "#898989", stroke=True)
        self.text(c.camera, 27, y+38 if c.lens else y+50, 375, 21, "#222222", "bold")
        self.text(c.lens, 27, y+63 if c.camera else y+50, 375, 15, "#626468")
        self.text(c.exposure, 407, y+50, 510, 18, "#3f4142", "mono", "center")
        self.text(c.day.replace("-", "."), 935, y+50, 293, 17, "#656869", "mono", "right")

    def wrap(self, text, width, size, style):
        """Wrap custom notes by glyph width, including Chinese without word breaks."""
        if not text:
            return []
        if any(ord(ch) > 0x2FFF for ch in text) and _font_file("cjk"):
            style = "cjk"
        font = self.typeface(style, size)
        lines, line = [], ""
        for token in re.findall(r"[A-Za-z0-9]+|.", text):
            # A long single word can still wrap without getting clipped.
            pieces = list(token) if font.getlength(token) > self.px(width) else [token]
            for piece in pieces:
                if line and font.getlength(line + piece) > self.px(width):
                    lines.append(line.rstrip())
                    line = ""
                line += piece
                line = line.lstrip()
        if line:
            lines.append(line.rstrip())
        return lines

    def plan_notes(self):
        c = self.c
        width = self.total_width - 104
        self.long_note = self.wrap(c.caption, width, 25, "serif")
        self.info_width = width / 2 - 15 if c.location and c.author else width
        self.location = self.wrap(c.location, self.info_width, 20, "sans")
        self.credit = self.wrap(c.author, self.info_width, 20, "sans")
        body = 36 * len(self.long_note) + 29 * max(len(self.location), len(self.credit))
        return (body + 26) if body else 0

    def notes(self):
        if not self.extra:
            return
        accent, secondary, rule = {
            "paper": ("#352f2d", "#786852", "#cbb89d"),
            "noir": ("#e6ca9c", "#d4d0c9", "#5c4f3c"),
            "film": ("#ffbc6c", "#e5ccaa", "#62452b"),
            "mist": ("#ffffff", "#f5f5f5", "#b8b8b8"),
            "travel": ("#243e54", "#a9483c", "#c8b898"),
            "split": ("#262829", "#a74c30", "#b3b0a7"),
        }.get(self.style, ("#202226", "#5a6166", "#d6d7d9"))
        start = self.notes_at
        width = self.total_width
        if self.has_exif:
            self.line(48, start+4, width-48, start+4, rule)
        y = start + 35
        for line in self.long_note:
            self.text(line, 52, y, width-104, 25, accent, "serif", "center")
            y += 36
        for n, line in enumerate(self.location):
            self.text(line, 52, y+n*29, self.info_width, 20, secondary)
        for n, line in enumerate(self.credit):
            self.text(line, width-52-self.info_width, y+n*29, self.info_width, 20, secondary, align="right")

    def draw(self):
        getattr(self, self.style)()
        self.notes()
        self.out.paste(self.src, self.origin)
        return self.out


def render(image: Image.Image, frame: str, shot: engine.Shot, info: dict, fields: dict | None = None) -> Image.Image:
    """Decorate an already oriented/graded image, preserving its entire pixel rectangle."""
    if frame == "none":
        return image
    if frame not in DESIGNS:
        raise ValueError("边框样式不存在")
    if image.width < 1 or image.height < 1:
        raise ValueError("照片尺寸无效")
    return _Print(image, frame, Caption.from_info(shot, info, fields)).draw()

