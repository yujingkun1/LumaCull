"""LumaCull's local, non-destructive style preview and learning workspace."""
from __future__ import annotations

import io
import json
import math
import os
import re
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from threading import Event

import cv2
import numpy as np
from PIL import Image, ImageCms
from PySide6.QtCore import QEvent, QObject, QRectF, QSize, Qt, QTimer, QUrl, Signal, Slot
from PySide6.QtGui import QColor, QColorSpace, QDesktopServices, QIcon, QImage, QPainter, QPen, QPixmap
from PySide6.QtWidgets import (
    QAbstractSpinBox, QComboBox, QDialog, QDoubleSpinBox, QFileDialog, QGridLayout, QLineEdit,
    QHBoxLayout, QInputDialog, QLabel, QMessageBox, QProgressBar, QPushButton, QScrollArea,
    QSizePolicy, QSlider, QSpinBox, QToolButton, QVBoxLayout, QWidget,
)

import engine
import frames
import presets
import vision


# Label, minimum, maximum and a practical experiment for the selected control.
_CONTROLS = {
    "ev": ("曝光", -2, 2, "每增加 1 EV，模拟进光量翻倍。先看脸部亮度，再检查天空有没有变成一片白。"),
    "contrast": ("对比度", -100, 100, "向右拉开亮暗差距，向左让过渡柔和。观察黑发和衣褶是否还有纹理。"),
    "shadows": ("阴影", -100, 100, "只想看清背光的脸时，先提阴影。若黑色偏灰，就往回收一点。"),
    "highlights": ("高光", -100, 100, "向左压低亮部，观察云层和皮肤反光。纯白区域已丢失的纹理无法恢复。"),
    "warmth": ("色温", -100, 100, "向左偏冷，向右偏暖。找一处本应接近白色的物体作参照。"),
    "tint": ("色调", -100, 100, "向左偏绿，向右偏洋红。若肤色在树荫下发绿，可向右小幅修正。"),
    "saturation": ("饱和度", -100, 100, "降低色彩强度可突出明暗结构。调高时留意红色和肤色是否过艳。"),
    "fade": ("褪色", 0, 100, "抬高黑位能让暗部呈雾面质感。若画面发灰，试着减小这个值。"),
    "split": ("分离色调", -100, 100, "正值让暗部偏冷、亮部偏暖，负值反过来。对照白墙的受光面与阴影。"),
}
_SRGB = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB"))
_SRGB_BYTES = _SRGB.tobytes()


def looks() -> list[dict]:
    source = Path(__file__).with_name("Looks.json")
    if not source.is_file():
        source = source.parent.parent / "Resources" / "Looks.json"
    presets = json.loads(source.read_text(encoding="utf-8"))
    if (not any(p["id"] == "neutral" for p in presets)
            or len({p["id"] for p in presets}) != len(presets)
            or any(set(p["params"]) != set(_CONTROLS) for p in presets)):
        raise ValueError("调色预设不完整，请重新解压安装包")
    return presets


def _clamp(value, lo, hi):
    return max(lo, min(hi, value))


def _params(values: dict) -> dict:
    result = {}
    for key, (_, low, high, _) in _CONTROLS.items():
        value = float(values.get(key, 0))
        result[key] = _clamp(value, low, high) if math.isfinite(value) else 0
    return result


@dataclass(frozen=True)
class Guide:
    ids: list[str]
    tips: list[str]
    histogram: list[float]
    suggestion: dict


def guide(image: Image.Image, ai: dict | None, presets: list[dict]) -> Guide:
    """Use local visual tags and tonal measurements to propose three starting points."""
    small = image.copy()
    small.thumbnail((384, 384), Image.Resampling.BOX)
    rgb = np.asarray(small.convert("RGB"), np.float32) / 255
    y = rgb[:, :, 0] * 0.2126 + rgb[:, :, 1] * 0.7152 + rgb[:, :, 2] * 0.0722
    histogram = np.sqrt(np.histogram(y, 64, range=(0., 1.))[0])
    mean = float(y.mean())
    low, high = np.quantile(y, (0.05, 0.95))
    span = high - low
    shadow, light = float(np.mean(y < 0.12)), float(np.mean(y > 0.9))
    red, _, blue = rgb.mean(axis=(0, 1))
    saturation = float((rgb.max(axis=2) - rgb.min(axis=2)).mean())
    portrait = bool(ai and ai.get("portrait"))
    scenic = bool(ai and ai.get("landscape"))
    tags = set()
    tips = []
    grade = _params({})
    if portrait:
        tags.add("portrait")
        tips.append("检测到人物，优先尝试柔和反差，留意面部肤色。")
    if scenic:
        tags.add("landscape")
        tips.append("检测到风景，可以拉开层次，保留天空与远景的细节。")
    if not portrait and not scenic:
        tags.add("street")
    if mean < 0.36 or shadow > 0.30:
        tags.add("dark")
        grade["ev"] = round(_clamp((0.39 - mean) * 1.6, 0, 0.5), 2)
        grade["shadows"] = round(min(28, 10 + shadow * 25))
        tips.append(f"暗部占 {shadow:.0%}，试着把阴影提高到 +{grade['shadows']}，再判断是否保留夜色。")
    if mean > 0.68 or light > 0.13:
        tags.add("bright")
        grade["highlights"] = -round(min(35, 10 + light * 45))
        grade["ev"] = round(_clamp((0.65 - mean) * 1.2, -0.32, 0), 2)
        tips.append(f"亮部占 {light:.0%}，把高光调至 {grade['highlights']}，观察最亮处的过渡。")
    if span < 0.55:
        tags.add("flat")
        grade["contrast"] = 9 if portrait else 16
        tips.append(f"明暗范围较窄，试试对比度 +{grade['contrast']}，让主体更突出。")
    elif span > 0.85:
        tags.add("contrast")
        grade["contrast"] = -9
        tips.append("反差较强，稍降对比度，看看阴影和亮部能否同时保留层次。")
    if abs(red - blue) > 0.075:
        tags.add("warm" if red > blue else "cool")
        grade["warmth"] = -5 if red > blue else 5
        tips.append(f"画面偏{'暖' if red > blue else '冷'}，可微调色温。日落或蓝调时刻也可保留原色。")
    if saturation > 0.31 or portrait:
        grade["saturation"] = -5
    elif saturation < 0.13 and scenic:
        grade["saturation"] = 7
    if len(tips) < 2:
        tips.append(f"平均亮度 {mean:.0%}，先比较柔和与高反差风格，再调整强度。")
    if len(tips) < 2:
        tips.append("画面明暗分布均衡。用分屏对照，留意暗部质感和亮部颜色。")

    weights = {"portrait": 5., "landscape": 4., "street": 1.4, "warm": 0.75, "cool": 0.75}

    def suitability(preset):
        reference = _params(preset["params"])
        matched = tags.intersection(preset["tags"])
        score = sum(weights.get(tag, 1.8) for tag in matched)
        # Prefer a look that also addresses the measured exposure and contrast.
        score -= abs(reference["ev"] - grade["ev"]) * 0.65
        score -= abs(reference["contrast"] - grade["contrast"]) / 55
        score -= abs(reference["shadows"] - grade["shadows"]) / 70
        score -= abs(reference["highlights"] - grade["highlights"]) / 70
        return score

    choices = sorted((p for p in presets if p["id"] != "neutral"), key=suitability, reverse=True)
    return Guide([p["id"] for p in choices[:3]], tips[:4], (histogram / histogram.max()).tolist(), grade)


def _apply(rgb: np.ndarray, g: dict, amount: float) -> np.ndarray:
    """Compute in sRGB with smooth luminance masks and quantize only at the end."""
    channels = cv2.split(rgb.astype(np.float32) / 255)
    y = channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722
    ev = 2.0 ** (g["ev"] / 2.2)
    contrast = 1.0 + g["contrast"] / 100
    exposed = y * ev
    mask = np.clip(exposed, 0., 1.)
    tone = (exposed - 0.45) * contrast + 0.45
    tone += (g["shadows"] * 0.0035) * (1 - mask)**3
    tone += (g["highlights"] * 0.0035) * mask**3
    chroma = ev * contrast * (1.0 + g["saturation"] / 100)
    split = (2 * mask - 1) * (g["split"] * 0.0018)
    fade = g["fade"] * 0.003
    output = np.empty_like(rgb)
    for i, original in enumerate(channels):
        result = (original - y) * chroma + tone
        result += split * (1., 0.15, -1.)[i]
        result += g["warmth"] * 0.0016 * (1., 0.12, -1.)[i]
        result += g["tint"] * 0.001 * (0.55, -1., 0.55)[i]
        result *= 1 - fade
        result += fade
        np.clip(result, 0., 1., out=result)
        result *= amount
        result += original * (1 - amount)
        output[:, :, i] = np.rint(result * 255).astype(np.uint8)
    return output


def render(image: Image.Image, grade: dict, strength: float = 1.) -> Image.Image:
    """Apply the same grade to a small preview or a full-resolution source in strips."""
    g = _params(grade)
    amount = _clamp(float(strength), 0., 1.)
    if image.mode != "RGB":
        image = image.convert("RGB")
    if not amount or not any(g.values()):
        return image.copy()
    output = Image.new("RGB", image.size)
    rows = max(1, 260_000 // image.width)
    for y in range(0, image.height, rows):
        region = (0, y, image.width, min(y + rows, image.height))
        with image.crop(region) as part:
            output.paste(Image.fromarray(_apply(np.asarray(part), g, amount)), (0, y))
    return output


def _source(shot: engine.Shot, side: int) -> Image.Image:
    if shot.kind != "photo":
        raise ValueError("调色仅支持照片")
    engine._verify(shot, shot.files[0].parent)
    # Use the same RAW development pipeline for preview and export. JPEG pairs use the JPEG.
    raw_only = shot.files[0] == shot.raw
    image = engine.preview(shot, 0 if raw_only else side)
    if side and raw_only:
        image.thumbnail((side, side), Image.Resampling.LANCZOS, reducing_gap=2)
    profile = image.info.get("icc_profile")
    if profile:
        try:
            source = ImageCms.ImageCmsProfile(io.BytesIO(profile))
            ImageCms.profileToProfile(image, source, _SRGB, outputMode="RGB", inPlace=True)
        except (ImageCms.PyCMSError, OSError, ValueError):
            # Some grayscale sources carry a profile incompatible with their RGB preview.
            # Treat the decoded RGB channels as sRGB, the same default as untagged files.
            pass
    image.info.clear()
    return image


def save(shot: engine.Shot, grade: dict, strength: float, name: str, into: Path,
         frame: str = "none", fields: dict | None = None, long_edge: int = 0, quality: int = 94) -> Path:
    """Export a new JPEG only. Exclusive creation protects existing names and original media."""
    presets.output_settings(long_edge, quality)
    folder = engine._root(Path(into))
    if frame != "none":
        name += "-" + frames.DESIGNS[frame]
    suffix = re.sub(r"[^\w-]+", "-", name).strip("-")[:32] or "拾光"
    stem = shot.files[0].stem[:120].rstrip(" .")
    with _source(shot, long_edge) as photo:
        rendered = render(photo, grade, strength)
    if frame != "none":
        # Read EXIF separately for every file when applying one style to a batch.
        with rendered:
            rendered = frames.render(rendered, frame, shot, engine.metadata(shot), fields)
    with rendered:
        for index in range(1, 10001):
            ending = "" if index == 1 else f"-{index}"
            path = folder / f"{stem}-{suffix}{ending}.jpg"
            try:
                stream = path.open("xb")
            except FileExistsError:
                continue
            stamp = os.fstat(stream.fileno())
            try:
                with stream:
                    rendered.save(stream, "JPEG", quality=quality, subsampling=0, icc_profile=_SRGB_BYTES)
                return path
            except Exception:
                if path.exists() and os.path.samestat(path.lstat(), stamp):
                    path.unlink()
                raise
    raise FileExistsError("重名文件过多，请改选导出文件夹")


def _image(photo: Image.Image) -> QImage:
    pixels = photo.tobytes("raw", "RGB")
    value = QImage(pixels, photo.width, photo.height, photo.width * 3, QImage.Format.Format_RGB888).copy()
    value.setColorSpace(QColorSpace(QColorSpace.NamedColorSpace.SRgb))
    return value


def _preview(image, params, strength, frame, shot, metadata, fields):
    with render(image, params, strength) as adjusted:
        result = _image(adjusted)
        if frame == "none":
            return result, QImage()
        with frames.render(adjusted, frame, shot, metadata, fields) as framed:
            return result, _image(framed)


def _thumbnails(image, presets):
    small = image.copy()
    small.thumbnail((256, 160), Image.Resampling.LANCZOS)
    return {p["id"]: _image(render(small, p["params"])) for p in presets}


def _advice(image, ai, presets):
    if ai is None:
        try:
            ai = vision.analyze(image)
        except Exception:
            ai = None
    return guide(image, ai, presets), ai is not None


def _box(parent=None, horizontal=False, margin=0, gap=7):
    item = (QHBoxLayout if horizontal else QVBoxLayout)(parent)
    item.setSpacing(gap)
    item.setContentsMargins(margin, margin, margin, margin)
    return item


def _row(parent, gap=7):
    row = _box(horizontal=True, gap=gap)
    parent.addLayout(row)
    return row


def _label(box, text, style="", wrap=False, fill=False):
    label = QLabel(text)
    label.setObjectName(style)
    label.setTextFormat(Qt.TextFormat.PlainText)
    label.setWordWrap(wrap)
    if fill:
        label.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
    box.addWidget(label, int(fill))
    return label


def _button(box, text, callback, style="", checked=False):
    button = QPushButton(text)
    button.setAutoDefault(False)
    button.setObjectName(style)
    button.setCheckable(checked)
    button.setCursor(Qt.CursorShape.PointingHandCursor)
    button.clicked.connect(lambda _=False: callback())
    box.addWidget(button)
    return button


class _Viewer(QWidget):
    def __init__(self):
        super().__init__()
        self.before = self.after = self.framed = QImage()
        self.mode = "after"
        self.position = 0.5
        self.held = False
        self.message = "正在读取照片…"
        self.setMinimumSize(210, 160)
        self.setAccessibleName("照片调色预览")

    def paintEvent(self, _):
        p = QPainter(self)
        p.fillRect(self.rect(), QColor("#0c0d0f"))
        if self.before.isNull():
            p.setPen(QColor("#bdc0c7"))
            p.drawText(self.rect().adjusted(15, 15, -15, -15),
                       Qt.AlignmentFlag.AlignCenter | Qt.TextFlag.TextWordWrap, self.message)
            return
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
        mode = "before" if self.held else self.mode
        picture = self.before if mode == "before" else self.after
        if mode == "after" and not self.framed.isNull():
            picture = self.framed
        size = picture.size().scaled(self.width() - 30, self.height() - 30,
                                     Qt.AspectRatioMode.KeepAspectRatio)
        area = QRectF((self.width() - size.width()) / 2, (self.height() - size.height()) / 2,
                      size.width(), size.height())
        p.drawImage(area, picture)
        if mode == "split":
            x = area.x() + area.width() * self.position
            p.save()
            p.setClipRect(QRectF(area.x(), area.y(), x - area.x(), area.height()))
            p.drawImage(area, self.before)
            p.restore()
            p.setPen(QPen(QColor("#f7eee0"), 1.5))
            p.drawLine(round(x), round(area.top()), round(x), round(area.bottom()))
            p.fillRect(round(x) - 3, self.height() // 2 - 13, 7, 26, QColor("#f7eee0"))
            for label, edge in (("原图", area.left() + 6), ("效果", area.right() - 55)):
                rect = QRectF(edge, area.top() + 6, 49, 23)
                p.fillRect(rect, QColor(10, 10, 10, 165))
                p.setPen(QColor("#fafafc"))
                p.drawText(rect, Qt.AlignmentFlag.AlignCenter, label)

    def mouseMoveEvent(self, event):
        if self.mode == "split" and not self.before.isNull() and event.buttons() & Qt.MouseButton.LeftButton:
            size = self.before.size().scaled(self.width() - 30, self.height() - 30,
                                             Qt.AspectRatioMode.KeepAspectRatio)
            self.position = _clamp((event.position().x() - (self.width() - size.width()) / 2)
                                   / max(1, size.width()), 0., 1.)
            self.update()

    mousePressEvent = mouseMoveEvent


class _Histogram(QWidget):
    def __init__(self):
        super().__init__()
        self.setFixedHeight(46)
        self.setToolTip("原图亮度分布，左侧为暗部，右侧为亮部。越高表示这个亮度区间的像素越多。")
        self.values = []

    def paintEvent(self, _):
        p = QPainter(self)
        p.fillRect(self.rect(), QColor("#15161a"))
        for k in (0.25, 0.5, 0.75):
            p.fillRect(int(k * self.width()), 0, 1, self.height(), QColor("#32343a"))
        for i, value in enumerate(self.values):
            width = self.width() / len(self.values)
            height = (self.height() - 4) * value
            p.fillRect(QRectF(i * width, self.height() - height, width, height), QColor("#c4b29a"))


class _Slider(QSlider):
    restored = Signal()

    def mouseDoubleClickEvent(self, event):
        self.restored.emit()
        event.accept()

    def wheelEvent(self, event):
        event.ignore()


class _Number(QDoubleSpinBox):
    def wheelEvent(self, event):
        event.ignore()


class _Adjustment(QWidget):
    changed = Signal(str, float)

    def __init__(self, key, title, minimum, maximum, hint):
        super().__init__()
        self.key = key
        self.scale = 100 if key == "ev" else 1
        self.initial = 0.
        box = _box(self, True, gap=6)
        label = _label(box, title)
        label.setFixedWidth(58)
        self.slider = _Slider(Qt.Orientation.Horizontal)
        self.slider.setRange(minimum * self.scale, maximum * self.scale)
        self.slider.setAccessibleName(title)
        self.slider.setMinimumWidth(100)
        self.slider.setSingleStep(5 if key == "ev" else 1)
        box.addWidget(self.slider, 1)
        self.number = _Number()
        self.number.setAccessibleName(title + "数值")
        self.number.setDecimals(2 if key == "ev" else 0)
        self.number.setSingleStep(0.05 if key == "ev" else 1)
        self.number.setRange(minimum, maximum)
        self.number.setAlignment(Qt.AlignmentFlag.AlignRight)
        self.number.setButtonSymbols(QAbstractSpinBox.ButtonSymbols.NoButtons)
        self.number.setFixedWidth(55)
        self.number.setKeyboardTracking(False)
        if key == "strength":
            self.number.setSuffix("%")
        box.addWidget(self.number)
        self.setToolTip(hint + "\n双击滑杆恢复预设值")
        self.slider.valueChanged.connect(lambda value: self._edit(value / self.scale))
        self.number.valueChanged.connect(self._edit)
        self.slider.restored.connect(lambda: self._edit(self.initial))

    def _edit(self, value):
        self.set_value(value)
        self.changed.emit(self.key, self.number.value())

    def set_value(self, value, initial=False):
        if initial:
            self.initial = value
        self.slider.blockSignals(True)
        self.number.blockSignals(True)
        self.slider.setValue(round(value * self.scale))
        self.number.setValue(value)
        self.number.blockSignals(False)
        self.slider.blockSignals(False)


class _Worker(QObject):
    ready = Signal(str, int, object, object)
    progress = Signal(int, int)

    def __init__(self):
        super().__init__()
        self.pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="color")
        self.closed = Event()
        self.stop = Event()

    def submit(self, key, callback, version=0):
        def run():
            try:
                result = callback()
            except Exception as error:
                if not self.closed.is_set():
                    self.ready.emit(key, version, None, str(error))
            else:
                if not self.closed.is_set():
                    self.ready.emit(key, version, result, None)
        self.pool.submit(run)

    def export(self, shots, grade, strength, name, folder, frame="none", fields=None, long_edge=0, quality=94):
        self.stop.clear()

        def write():
            saved, failed = [], []
            for index, shot in enumerate(shots):
                if self.stop.is_set():
                    break
                try:
                    saved.append(save(shot, grade, strength, name, folder, frame, fields, long_edge, quality))
                except Exception as exc:
                    failed.append(f"{shot.name} · {exc}")
                self.progress.emit(index + 1, len(shots))
            return saved, failed, len(shots) - len(saved) - len(failed)

        self.submit("export", write)

    def close(self):
        self.closed.set()
        self.stop.set()
        self.pool.shutdown(wait=False, cancel_futures=True)


_STYLE = """
QDialog#lab { background:#191a1d; }
QWidget#sliders { background:#202126; }
QLabel#muted { font-size:12px; color:#aeb1ba; }
QLabel#lesson { font-size:12px; color:#dcdbd5; }
QLabel#styleName { font-size:16px; font-weight:600; color:#f6ba71; }
QPushButton#ref { padding:0; background:transparent; text-align:left; font-size:12px; color:#e6b679; border:none; }
QPushButton#ref:hover { color:#ffcd90; }
QPushButton#small { padding:3px 7px; min-height:16px; font-size:12px; }
QDoubleSpinBox { color:#ecebea; background:#15161a; border:1px solid #35383f; border-radius:4px;
font-size:12px; padding:3px; min-height:17px; }
QDoubleSpinBox:focus { border-color:#e3ac65; }
QToolButton { color:#b8bbc6; border:1px solid transparent; border-radius:5px; background:#191a1d; padding:3px; }
QToolButton:hover { background:#37393e; }
QToolButton:checked { color:#ffbc72; border-color:#f5b563; background:#3a3028; }
QScrollArea#styles, QWidget#styles { background:#191a1d; border:none; }
QFrame#rule { background:#37393f; max-height:1px; }
"""


class ColorLab(QDialog):
    """Keyboard-friendly style preview. Only export writes files, always new JPEGs."""

    def __init__(self, parent, shot, selected, analysis=None):
        super().__init__(parent)
        self.setWindowTitle("拾光  ·  调色与边框")
        self.setObjectName("lab")
        self.setStyleSheet(_STYLE)
        self.setMinimumSize(780, 545)
        available = self.screen().availableGeometry()
        self.resize(min(1220, available.width() - 60), min(850, available.height() - 80))
        self.shot = shot
        self.selected = list({s.id: s for s in selected if s.kind == "photo"}.values())
        self.ai = analysis
        self.presets = {p["id"]: p for p in looks()}
        self.current = self.presets["neutral"]
        self.library = presets.Library()
        self.named = None
        self.grade = _params({})
        self.strength = 1.0
        self.photo = None
        self.metadata = {}
        self.recommendation = None
        self.exporting = self.rendering = False
        self.version = 0
        self.worker = _Worker()
        self.worker.ready.connect(self._receive, Qt.ConnectionType.QueuedConnection)
        self.worker.progress.connect(self._progress, Qt.ConnectionType.QueuedConnection)
        self.timer = QTimer(self)
        self.timer.setSingleShot(True)
        self.timer.timeout.connect(self._render)
        root = _box(self, gap=0)
        self.body = QWidget()
        root.addWidget(self.body, 1)
        body = _box(self.body, True, gap=0)
        left = _box(gap=0)
        body.addLayout(left, 1)
        header = QWidget()
        bar = _box(header, True, margin=11)
        left.addWidget(header)
        _label(bar, "调色与边框", "title")
        filename = _label(bar, "  " + shot.files[0].name, "sub", fill=True)
        filename.setToolTip(shot.files[0].name)
        self.modes = {}
        self.viewer = _Viewer()
        for key, title in (("before", "原图"), ("split", "分屏"), ("after", "效果")):
            self.modes[key] = _button(bar, title, lambda k=key: self.show_mode(k), "small", True)
        self.modes["split"].setToolTip("拖动画面中的分界线，左侧原图，右侧效果")
        self.show_mode("after")
        left.addWidget(self.viewer, 1)
        self._style_strip(left)
        self._sidebar(body)
        self._footer(root)
        self._select("neutral")
        self._enable(False)
        for widget in self.findChildren(QWidget):
            widget.installEventFilter(self)
        self.worker.submit("photo", lambda: (_source(shot, 1440), engine.metadata(shot)))

    def _style_strip(self, left):
        area = QWidget()
        left.addWidget(area)
        styles = _box(area, margin=9, gap=5)
        heading = _row(styles)
        self.category = QComboBox()
        self.category.addItem("全部风格")
        self.category.addItems(list(dict.fromkeys(p["category"] for p in self.presets.values())))
        heading.addWidget(self.category)
        _label(heading, "  参数边框", "muted")
        self.frame_menu = QComboBox()
        self.frame_menu.setAccessibleName("参数边框")
        for key, title in frames.DESIGNS.items():
            self.frame_menu.addItem(title, key)
        self.frame_menu.setToolTip("保留自然原色可单独添加边框。批量导出时，每张照片读取自己的拍摄参数。")
        self.frame_menu.currentIndexChanged.connect(self._frame_changed)
        heading.addWidget(self.frame_menu)
        self.configure = _button(heading, "参数与文字", self._show_fields, "small", True)
        self.configure.setEnabled(False)
        self.configure.setToolTip("选好边框后，可单独选择参数，添加地点、署名与题注")
        self.modes["before"].setToolTip("按住空格快速对照原图")
        self.space_hint = _label(heading, "按住空格看原图", "muted", fill=True)
        _button(heading, "‹", lambda: self._move_strip(-1), "small")
        _button(heading, "›", lambda: self._move_strip(1), "small")
        self.strip = QScrollArea()
        self.strip.setObjectName("styles")
        self.strip.setFixedHeight(112)
        self.strip.setWidgetResizable(True)
        self.strip.setVerticalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        styles.addWidget(self.strip)
        inner = QWidget()
        inner.setObjectName("styles")
        row = _box(inner, True, gap=5)
        row.setAlignment(Qt.AlignmentFlag.AlignLeft)
        self.cards = {}
        for key, preset in self.presets.items():
            card = QToolButton()
            card.setCheckable(True)
            card.setText(preset["name"])
            card.setToolTip(preset["lesson"])
            card.setToolButtonStyle(Qt.ToolButtonStyle.ToolButtonTextUnderIcon)
            card.setFixedSize(104, 94)
            card.setIconSize(QSize(94, 63))
            card.setCursor(Qt.CursorShape.PointingHandCursor)
            card.clicked.connect(lambda _, k=key: self._select(k))
            self.cards[key] = card
            row.addWidget(card)
        self.strip.setWidget(inner)
        self.category.currentIndexChanged.connect(self._filter)

    def _sidebar(self, body):
        self.panel = QScrollArea()
        self.panel.setFixedWidth(342)
        self.panel.setWidgetResizable(True)
        self.panel.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        body.addWidget(self.panel)
        inner = QWidget()
        inner.setObjectName("sliders")
        box = _box(inner, margin=15, gap=7)
        line = _row(box)
        _button(line, "我的预设", self._browse, "small").setToolTip("应用、收藏、重命名或分享预设")
        self.save_new = _button(line, "保存预设", self._save_new, "small")
        self.save_new.setToolTip("保存调色、边框、文字和输出尺寸   Ctrl + S")
        self.update_named = _button(line, "更新", self._update_named, "small")
        self.update_named.hide()
        output = _row(box)
        _label(output, "长边", "muted")
        self.edge = QComboBox()
        self.edge.setAccessibleName("输出照片长边")
        self.edge.setToolTip("添加边框前限制照片长边，不放大原图")
        for edge, name in presets.EDGES.items():
            self.edge.addItem(name, edge)
        output.addWidget(self.edge, 1)
        _label(output, "JPEG 品质", "muted")
        self.quality = QSpinBox()
        self.quality.setAccessibleName("JPEG 品质")
        self.quality.setRange(60, 100)
        self.quality.setValue(94)
        self.quality.setFixedWidth(70)
        output.addWidget(self.quality)
        _label(box, "", "rule").setFixedHeight(1)
        self._field_editor(box)
        top = _row(box)
        self.heading = _label(top, "AI 推荐", "gold")
        top.addStretch()
        _label(top, "原图亮度分布", "muted")
        self.histogram = _Histogram()
        box.addWidget(self.histogram)
        self.tip = _label(box, "正在分析画面…", "lesson", wrap=True)
        recommendations = _row(box, 4)
        self.suggested = []
        for n in range(3):
            button = _button(recommendations, "", lambda i=n: self._select(self.recommendation.ids[i]), "small")
            button.hide()
            self.suggested.append(button)
        self.correct = _button(box, "应用建议参数", self._correction, "good")
        self.correct.setToolTip("从原图出发，根据这张照片的亮度、色偏和反差设置参数")
        self.correct.setEnabled(False)
        _label(box, "", "rule").setFixedHeight(1)
        heading = _row(box)
        self.name_label = _label(heading, "", "styleName", fill=True)
        _button(heading, "重置参数", self._reset, "small")
        self.lesson = _label(box, "", "lesson", wrap=True)
        self.reference = _button(box, "", self._open_source, "ref")
        self.mix = _Adjustment("strength", "强度", 0, 100, "与原图混合，0% 完全使用原图。")
        self.mix.changed.connect(self._edited)
        box.addWidget(self.mix)
        _label(box, "", "rule").setFixedHeight(1)
        controls = _row(box)
        _label(controls, "手动调整", "section")
        controls.addStretch()
        _label(controls, "双击滑杆复位", "muted")
        self.adjustments = {}
        for key, definition in _CONTROLS.items():
            control = _Adjustment(key, *definition)
            self.adjustments[key] = control
            control.changed.connect(self._edited)
            box.addWidget(control)
        self.learning = _label(box, "", "muted", wrap=True)
        self.learning.setMinimumHeight(35)
        _label(box, "风格为原创近似效果，非相机官方配方。", "muted", wrap=True)
        box.addStretch()
        self.panel.setWidget(inner)

    def _field_editor(self, parent):
        self.field_box = QWidget()
        self.field_box.hide()
        parent.addWidget(self.field_box)
        box = _box(self.field_box, gap=9)
        heading = _row(box)
        _label(heading, "边框内容", "gold")
        heading.addStretch()
        _button(heading, "全选", lambda: self._check_all(True), "small")
        _button(heading, "仅文字", lambda: self._check_all(False), "small")
        _button(heading, "收起", self.configure.click, "small")
        grid = QGridLayout()
        grid.setHorizontalSpacing(7)
        grid.setVerticalSpacing(9)
        box.addLayout(grid)
        self.toggles = {}
        for i, (key, title) in enumerate((
                ("brand", "品牌"), ("camera", "机型"), ("lens", "镜头"), ("focal", "焦距"),
                ("aperture", "光圈"), ("shutter", "快门"), ("iso", "ISO"), ("date", "日期"))):
            toggle = QPushButton(title)
            toggle.setObjectName("small")
            toggle.setCheckable(True)
            toggle.setAutoDefault(False)
            toggle.setCursor(Qt.CursorShape.PointingHandCursor)
            toggle.setChecked(True)
            toggle.toggled.connect(self._frame_changed)
            grid.addWidget(toggle, i // 4, i % 4)
            self.toggles[key] = toggle
        self.texts = {}
        for key, title, placeholder in (("location", "地点", "手动填写拍摄地点"),
                                        ("author", "署名", "手动填写摄影者名字"),
                                        ("caption", "题注", "给这组照片写一句话")):
            line = _row(box)
            _label(line, title)
            field = QLineEdit()
            field.setAccessibleName(title)
            field.setPlaceholderText(placeholder)
            # Qt counts UTF-16 code units. The portable format counts Unicode scalars.
            limit = presets.TEXTS[key]
            field.setMaxLength(2 * limit)
            field.textChanged.connect(lambda text, box=field, n=limit: box.setText(text[:n]) if len(text) > n else None)
            field.textChanged.connect(self._frame_changed)
            line.addWidget(field, 1)
            self.texts[key] = field
        _label(box, "可选填文字。批量导出时文字相同，参数逐张读取。缺失的拍摄参数会跳过。", "muted", wrap=True)
        _label(box, "", "rule").setFixedHeight(1)

    def _show_fields(self):
        visible = self.configure.isChecked() and self.frame_menu.currentData() != "none"
        self.field_box.setVisible(visible)
        if visible:
            self.panel.verticalScrollBar().setValue(0)
            self.show_mode("after")

    def _check_all(self, checked):
        for button in self.toggles.values():
            button.blockSignals(True)
            button.setChecked(checked)
            button.blockSignals(False)
        self._frame_changed()

    def _fields(self):
        return {**{key: control.isChecked() for key, control in self.toggles.items()},
                **{key: control.text() for key, control in self.texts.items()}}

    def _snapshot(self, name):
        return presets.create(name, self.grade, self.strength, self.frame_menu.currentData(),
                              self._fields(), self.edge.currentData(), self.quality.value())

    def _browse(self):
        from preset_ui import PresetDialog
        try:
            dialog = PresetDialog(self, self.library, current=self.named)
            if dialog.exec():
                self._apply_named(dialog.chosen())
            elif self.named:
                # Renaming, starring or deleting must not reset unsaved slider edits.
                current = next((p for p in dialog.items if p["id"] == self.named["id"]), None)
                self._link(current)
            dialog.deleteLater()
        except Exception as exc:
            QMessageBox.warning(self, "无法读取预设", str(exc))

    def _save_new(self):
        name, ok = QInputDialog.getText(self, "保存预设", "预设名称（最多 48 个字符）",
                                        text=self.name_label.text())
        if ok:
            try:
                self._apply_named(self.library.add([self._snapshot(name)])[0])
                self.status.setText("已保存预设  ·  " + self.named["name"])
            except Exception as exc:
                QMessageBox.warning(self, "无法保存预设", str(exc))

    def _update_named(self):
        if not self.named:
            return
        if QMessageBox.question(self, "更新预设", "将当前调色、边框文字和输出设置写入已选预设？",
                                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.Cancel,
                                QMessageBox.StandardButton.Cancel) != QMessageBox.StandardButton.Yes:
            return
        try:
            new = self._snapshot(self.named["name"])
            new["favorite"] = self.named["favorite"]
            self._apply_named(self.library.update(self.named, **new))
            self.status.setText("已更新预设  ·  " + self.named["name"])
        except Exception as exc:
            QMessageBox.warning(self, "无法更新预设", str(exc))

    def _link(self, item):
        self.named = item
        self.update_named.setVisible(bool(item))
        self.save_new.setText("另存为" if item else "保存预设")
        name = item["name"] if item else "自定义"
        self.name_label.setText(name)
        self.name_label.setToolTip(name)

    def _apply_named(self, item):
        self._link(item)
        for card in self.cards.values():
            card.setChecked(False)
        self.lesson.setText("已载入调色、边框与输出设置。改好后可更新预设或另存为新版本。")
        self.reference.hide()
        self.learning.setText("双击滑杆可恢复预设中的参数。")
        self.edge.setCurrentIndex(self.edge.findData(item["longEdge"]))
        self.quality.setValue(item["quality"])
        for key, toggle in self.toggles.items():
            toggle.setChecked(item["fields"][key])
        for key, line in self.texts.items():
            line.setText(item["fields"][key])
        self.frame_menu.setCurrentIndex(self.frame_menu.findData(item["frame"]))
        self._settings(item["grade"], item["strength"])
        self.show_mode("after")

    def _reset(self):
        if self.named:
            self._apply_named(self.named)
        else:
            self._select(self.current["id"])

    def _footer(self, root):
        self.progress = QProgressBar()
        self.progress.hide()
        root.addWidget(self.progress)
        footer = QWidget()
        footer.setObjectName("bar")
        root.addWidget(footer)
        bar = _box(footer, True, margin=12)
        self.exit_button = _button(bar, "关闭", self.reject, "flat")
        self.status = _label(bar, "读取照片中…", "muted", fill=True)
        self.reveal = _button(bar, "打开文件夹", lambda: QDesktopServices.openUrl(
            QUrl.fromLocalFile(str(self.destination))), "flat")
        self.reveal.hide()
        self.stop = _button(bar, "停止导出", self._stop, "bad")
        self.stop.hide()
        self.batch = _button(bar, f"批量导出 {len(self.selected)} 张…", lambda: self._save(self.selected))
        self.batch.setVisible(len(self.selected) > 1)
        self.single = _button(bar, "导出 JPEG…", lambda: self._save([self.shot]), "primary")

    def _enable(self, enabled):
        self.single.setEnabled(enabled)
        self.batch.setEnabled(enabled)
        self.body.setEnabled(enabled)

    def _move_strip(self, direction):
        bar = self.strip.horizontalScrollBar()
        bar.setValue(bar.value() + direction * max(109, self.strip.width() - 109))

    def _filter(self):
        for key, button in self.cards.items():
            button.setVisible(self.category.currentIndex() == 0
                              or self.presets[key]["category"] == self.category.currentText())
        self.strip.horizontalScrollBar().setValue(0)

    def _select(self, key):
        self._link(None)
        self.current = self.presets[key]
        if self.category.currentIndex() and self.category.currentText() != self.current["category"]:
            self.category.setCurrentIndex(0)
        for identifier, card in self.cards.items():
            card.setChecked(identifier == key)
        self.strip.ensureWidgetVisible(self.cards[key], 8, 0)
        self.name_label.setText(self.current["name"])
        self.name_label.setToolTip(self.current["name"])
        self.lesson.setText(self.current["lesson"])
        reference = "参考  ·  " + self.current["source"]
        self.reference.setText(self.reference.fontMetrics().elidedText(
            reference, Qt.TextElideMode.ElideRight, 275) + "  ↗")
        self.reference.setToolTip(reference + "\n" + self.current["url"])
        self.reference.setVisible(bool(self.current["url"]))
        self._settings(self.current["params"])
        self.learning.setText("移动滑杆，查看对应的调色方法。")

    def _correction(self):
        if not self.recommendation:
            return
        self._select("neutral")
        self.name_label.setText("画面校正")
        self.lesson.setText("根据原图亮度与颜色做轻微调整，先对照明暗变化，再微调肤色。")
        self._settings(self.recommendation.suggestion)
        self.learning.setText("滑杆显示了这张照片的校正值。双击滑杆可恢复到建议值。")

    def _settings(self, values, strength=1.):
        self.strength = strength
        self.grade = _params(values)
        self.mix.set_value(100 * strength, initial=True)
        for name, item in self.adjustments.items():
            item.set_value(self.grade[name], initial=True)
        self._changed()

    def _open_source(self):
        url = QUrl(self.current.get("url", ""))
        if url.isValid() and url.scheme() == "https" and url.host():
            QDesktopServices.openUrl(url)

    def _edited(self, key, value):
        if key == "strength":
            self.strength = value / 100.
            self.learning.setText("强度控制调色效果与原图的混合比例。想保留原色，可先试 60%。")
        else:
            self.grade[key] = value
            self.learning.setText(_CONTROLS[key][3])
        self._changed()

    def _frame_changed(self):
        framed = self.frame_menu.currentData() != "none"
        self.configure.setEnabled(framed)
        if not framed:
            self.configure.setChecked(False)
            self.field_box.hide()
        self.show_mode("after")
        self._changed()

    def _changed(self):
        if self.viewer.mode == "before":
            self.show_mode("after")
        self.version += 1
        if self.photo is not None:
            self.timer.start(24)

    def _render(self):
        if self.rendering or self.photo is None or self.worker.closed.is_set():
            return
        self.rendering = True
        image, params, amount = self.photo, self.grade.copy(), self.strength
        frame, shot, metadata = self.frame_menu.currentData(), self.shot, self.metadata
        options = self._fields()
        self.worker.submit("preview", lambda: _preview(image, params, amount, frame, shot, metadata, options),
                           self.version)

    def show_mode(self, mode):
        self.viewer.mode = mode
        if hasattr(self, "status") and self.photo is not None:
            if self.frame_menu.currentData() != "none":
                self.status.setText("边框仅在效果视图和导出文件中显示，分屏可对照调色。")
            else:
                self.status.setText("另存为 sRGB JPEG，保留原片和已有文件。")
        self.viewer.setCursor(Qt.CursorShape.SplitHCursor if mode == "split" else Qt.CursorShape.ArrowCursor)
        for key, button in self.modes.items():
            button.setChecked(key == mode)
        self.viewer.update()

    def _save(self, shots):
        if self.exporting or self.photo is None:
            return
        folder = QFileDialog.getExistingDirectory(self, "选择 JPEG 副本的保存位置", str(self.shot.files[0].parent))
        if not folder:
            return
        if len(shots) > 1:
            response = QMessageBox.question(
                self, "批量导出", f"将当前参数和 {self.strength:.0%} 强度应用到 {len(shots)} 张照片？"
                "\n\n每张保存为独立的 sRGB JPEG，不覆盖原片或已有文件。",
                QMessageBox.StandardButton.Ok | QMessageBox.StandardButton.Cancel,
                QMessageBox.StandardButton.Cancel)
            if response != QMessageBox.StandardButton.Ok:
                return
        self.destination = Path(folder)
        self.exporting = True
        self._enable(False)
        self.reveal.hide()
        self.exit_button.hide()
        self.stop.show()
        self.stop.setEnabled(True)
        self.progress.show()
        self._progress(0, len(shots))
        self.worker.export(shots, self.grade.copy(), self.strength, self.name_label.text(),
                           self.destination, self.frame_menu.currentData(), self._fields(),
                           self.edge.currentData(), self.quality.value())

    def _stop(self):
        self.worker.stop.set()
        self.stop.setEnabled(False)
        self.status.setText("将在当前照片导出完成后停止…")

    @Slot(int, int)
    def _progress(self, done, count):
        self.progress.setRange(0, count)
        self.progress.setValue(done)
        if not self.worker.stop.is_set():
            self.status.setText(f"正在导出 JPEG   ·   {done} / {count}")

    def _exported(self, result, error):
        self.exporting = False
        self.stop.hide()
        self.progress.hide()
        self.exit_button.show()
        self._enable(True)
        saved, failed, skipped = result if result is not None else ([], [error], 0)
        self.reveal.setVisible(bool(saved))
        parts = [f"已导出 {len(saved)} 张"]
        if skipped:
            parts.append(f"已停止，跳过 {skipped} 张")
        if failed:
            parts.append(f"失败 {len(failed)} 张")
        if len(saved) == 1:
            parts.append(saved[0].name)
        self.status.setText("   ·   ".join(parts))
        self.status.setToolTip(str(self.destination))
        if failed:
            QMessageBox.warning(self, "部分照片未能导出", "\n".join(failed[:8]))

    @Slot(str, int, object, object)
    def _receive(self, key, version, result, error):
        if self.worker.closed.is_set():
            return
        if key == "preview":
            self.rendering = False
            if version != self.version:
                self.timer.stop()
                self._render()
            elif error:
                self.status.setText(f"无法预览 · {error}")
            else:
                self.viewer.after, self.viewer.framed = result
                self.viewer.update()
        elif key == "export":
            self._exported(result, error)
        elif key == "photo":
            if error:
                self.viewer.message = f"无法打开照片\n{error}"
                self.status.setText("请关闭调色窗口，重新扫描文件夹。")
                self.viewer.update()
                return
            self.photo, self.metadata = result
            self.viewer.before = self.viewer.after = _image(self.photo)
            self.viewer.update()
            self._enable(True)
            self.status.setText("另存为 sRGB JPEG，保留原片和已有文件。")
            presets = list(self.presets.values())
            ai, photo = self.ai, self.photo
            self.worker.submit("cards", lambda: _thumbnails(photo, presets))
            self.worker.submit("advice", lambda: _advice(photo, ai, presets))
        elif key == "cards" and result:
            for identifier, image in result.items():
                pix = QPixmap.fromImage(image).scaled(
                    188, 126, Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                    Qt.TransformationMode.SmoothTransformation)
                icon = pix.copy((pix.width() - 188) // 2, (pix.height() - 126) // 2, 188, 126)
                self.cards[identifier].setIcon(QIcon(icon))
        elif key == "advice":
            if error:
                self.tip.setText("画面建议暂不可用，可直接选择风格。")
                return
            self.recommendation, has_ai = result
            self.heading.setText("AI 推荐" if has_ai else "画面建议")
            self.histogram.values = self.recommendation.histogram
            self.histogram.update()
            self.tip.setText(" ".join(self.recommendation.tips))
            for button, identifier in zip(self.suggested, self.recommendation.ids):
                button.setText(self.presets[identifier]["name"])
                button.setToolTip(self.presets[identifier]["lesson"])
                button.show()
            self.correct.setEnabled(True)

    def resizeEvent(self, event):
        super().resizeEvent(event)
        if hasattr(self, "space_hint"):
            self.space_hint.setVisible(self.width() >= 950)

    def _hold(self, event, pressed):
        if event.key() != Qt.Key.Key_Space or self.exporting:
            return False
        if not event.isAutoRepeat():
            self.viewer.held = pressed
            self.viewer.update()
        return True

    def eventFilter(self, target, event):
        if not isinstance(target, QLineEdit) and event.type() in (QEvent.Type.KeyPress, QEvent.Type.KeyRelease):
            if self._hold(event, event.type() == QEvent.Type.KeyPress):
                return True
        return super().eventFilter(target, event)

    def keyPressEvent(self, event):
        if (event.key() == Qt.Key.Key_S and event.modifiers() & Qt.KeyboardModifier.ControlModifier
                and self.photo is not None and not self.exporting):
            if not event.isAutoRepeat():
                self._save_new()
            return
        if not self._hold(event, True):
            super().keyPressEvent(event)

    def keyReleaseEvent(self, event):
        if not self._hold(event, False):
            super().keyReleaseEvent(event)

    def done(self, result):
        if self.exporting:
            self._stop()
            return
        self.timer.stop()
        self.worker.close()
        super().done(result)
