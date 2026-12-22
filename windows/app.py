"""LumaCull for Windows. Only the explicit review action can move originals."""
from __future__ import annotations

import json
import math
import os
import sqlite3
import sys
import tempfile
import time
import traceback
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path, PureWindowsPath
from threading import Event

# Set the test profile before importing modules that resolve cache locations on import.
_SMOKE = "--smoke-test" in sys.argv
if _SMOKE:
    os.environ["QT_QPA_PLATFORM"] = "offscreen"
    _test_root = tempfile.TemporaryDirectory(prefix="LumaCull-smoke-")
    os.environ["LUMACULL_TEST_HOME"] = str(Path(_test_root.name) / "profile")

from PySide6.QtCore import (
    QDate, QEvent, QObject, QPoint, QPointF, QRect, QRectF, QSize, Qt, QTimer, QUrl, Signal,
)
from PySide6.QtGui import (
    QColor, QDesktopServices, QFont, QFontMetrics, QIcon, QImage, QPainter, QPainterPath,
    QPalette, QPen, QPixmap,
)
from PySide6.QtMultimedia import QAudioOutput, QMediaPlayer
from PySide6.QtMultimediaWidgets import QVideoWidget
from PySide6.QtWidgets import (
    QAbstractScrollArea, QAbstractSpinBox, QApplication, QCheckBox, QComboBox, QDateEdit,
    QDialog, QFileDialog, QFrame, QHBoxLayout, QInputDialog, QLabel,
    QLineEdit, QMainWindow, QMenu, QMessageBox, QPlainTextEdit, QProgressBar, QPushButton, QRadioButton,
    QSizePolicy, QSlider, QSpinBox, QSplitter, QStackedWidget,
    QVBoxLayout, QWidget,
)
import engine
import vision

NAME = "LumaCull · 拾光"
FLAG_KEYS = {
    Qt.Key.Key_A: 1, Qt.Key.Key_S: -1, Qt.Key.Key_D: 0,
    Qt.Key.Key_P: 1, Qt.Key.Key_X: -1, Qt.Key.Key_U: 0, Qt.Key.Key_Delete: -1,
}
ICON = Path(__file__).with_name("LumaCull.ico")
GOLD, MINT, CORAL = "#f5b563", "#85d9af", "#ff8882"
PAGES = {"all": "全部素材", "pick": "已保留", "reject": "待删除", "neutral": "未标记",
         "top": "智能精选", "similar": "相似照片", "portrait": "人像",
         "landscape": "风景", "person": "人物"}
SMART = {"top", "similar", "portrait", "landscape", "person"}
HOME = Path(os.getenv("LUMACULL_TEST_HOME") or (Path(os.getenv("LOCALAPPDATA") or Path.home()) / "LumaCull"))
CENTER = Qt.AlignmentFlag.AlignCenter
LEFT = Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter
HORIZONTAL = Qt.Orientation.Horizontal
NO_SCROLL = Qt.ScrollBarPolicy.ScrollBarAlwaysOff
NO_FOCUS = Qt.FocusPolicy.NoFocus
EXPAND = QSizePolicy.Policy.Expanding
STYLE = """
QWidget { color:#e5e5e7; font-size:13px; }
QMainWindow, QDialog, QMessageBox, QMenu, QComboBox QAbstractItemView { background:#191a1d; }
QWidget#surface { background:#131417; }
QWidget#panel { background:#1d1e22; }
QWidget#bar { background:#232429; }
QWidget#screen { background:#0b0c0e; }
QLabel { background:transparent; }
QLabel#title { color:#f6f5f1; font-size:19px; font-weight:650; }
QLabel#sub { font-size:12px; color:#a8abb5; }
QLabel#section { font-size:12px; color:#92959f; font-weight:600; }
QLabel#gold { color:#f5b563; font-weight:600; }
QLabel#hero { font-size:26px; font-weight:650; }
QPushButton, QComboBox, QSpinBox, QLineEdit, QDateEdit, QPlainTextEdit {
  border-radius:6px; border:1px solid #393b42; background:#2b2d32;
  padding:6px 10px; min-height:18px; color:#e8e9ea;
}
QPushButton:hover, QComboBox:hover, QMenu::item:selected { background:#3b3d44; }
QPushButton:pressed { background:#45474e; }
QPushButton:checked { color:#f9be76; background:#403429; border-color:#685038; }
QPushButton#nav { background:transparent; text-align:left; border:0; padding:8px 11px; }
QPushButton#nav:hover { background:#2d2f35; }
QPushButton#nav:checked { background:#423528; color:#ffbe70; font-weight:600; }
QPushButton#flat { background:transparent; border-color:transparent; }
QPushButton#flat:hover { background:#33353a; }
QPushButton#primary { background:#f5b563; border-color:#f5b563; color:#241b12; font-weight:600; }
QPushButton#primary:hover { background:#ffca84; }
QPushButton#good { color:#85d9af; background:#24352f; border-color:#34473c; }
QPushButton#good:hover { background:#2f493c; }
QPushButton#bad { color:#ff938b; background:#3c292b; border-color:#573538; }
QPushButton#bad:hover { background:#593339; }
QPushButton#danger { color:#fff; background:#b74444; border-color:#c84a4a; font-weight:600; }
QPushButton#danger:hover { background:#d74c48; }
QPushButton:disabled, QComboBox:disabled, QCheckBox:disabled { color:#74767e; background:#232428; border-color:#313238; }
QLineEdit, QPlainTextEdit { background:#16171a; selection-background-color:#77562d; }
QLineEdit:focus, QSpinBox:focus, QDateEdit:focus { border-color:#d39b58; }
QComboBox { padding-right:18px; }
QComboBox::drop-down { border:none; width:20px; }
QComboBox QAbstractItemView { selection-background-color:#433628; selection-color:#f5b563; outline:0; }
QMenu { padding:4px; border:1px solid #41444b; }
QMenu::item { padding:6px 26px 6px 12px; }
QMenu::separator { height:1px; background:#3a3b40; margin:5px; }
QCheckBox { spacing:6px; }
QScrollArea { background:transparent; border:none; }
QSplitter::handle { background:#303137; }
QScrollBar { background:transparent; border:0; }
QScrollBar:vertical { width:10px; }
QScrollBar:horizontal { height:10px; }
QScrollBar::handle { background:#4d5058; border-radius:4px; min-height:32px; min-width:32px; }
QScrollBar::add-line, QScrollBar::sub-line { width:0; height:0; }
QScrollBar::add-page, QScrollBar::sub-page { background:none; }
QSlider::groove:horizontal { background:#41444c; height:4px; border-radius:2px; }
QSlider::sub-page:horizontal { background:#d9a664; border-radius:2px; }
QSlider::handle:horizontal { background:#f5b563; margin:-4px 0; width:12px; border-radius:6px; }
QProgressBar { background:#35363c; border:none; border-radius:2px; max-height:4px; }
QProgressBar::chunk { background:#f5b563; border-radius:2px; }
QToolTip { background:#36383e; color:#f6f6f7; border:1px solid #46484f; padding:5px; }
"""


def layout(widget, horizontal=False, margin=0, gap=8):
    box = (QHBoxLayout if horizontal else QVBoxLayout)(widget)
    box.setContentsMargins(margin, margin, margin, margin)
    box.setSpacing(gap)
    return box


def row(box, style="", margin=0, gap=8):
    bar = QWidget()
    bar.setObjectName(style)
    box.addWidget(bar)
    return bar, layout(bar, True, margin, gap)


def label(box, text, style="", stretch=0):
    item = QLabel(text)
    item.setTextFormat(Qt.TextFormat.PlainText)
    item.setObjectName(style)
    if stretch:
        item.setMinimumWidth(1)
        item.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
    box.addWidget(item, stretch)
    return item


def button(box, text, callback, style="", tip="", *, check=False):
    item = QPushButton(text)
    item.setObjectName(style)
    item.setCheckable(check)
    item.setCursor(Qt.CursorShape.PointingHandCursor)
    item.setFocusPolicy(NO_FOCUS)
    item.setToolTip(tip)
    item.clicked.connect(lambda _=False: callback())
    box.addWidget(item)
    return item


class DropDown(QComboBox):
    def paintEvent(self, event):
        super().paintEvent(event)
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        p.setPen(QPen(QColor("#bdc0ca" if self.isEnabled() else "#757780"), 1.3))
        x, y = self.width() - 15, self.height() // 2
        p.drawLine(x - 3, y - 1, x, y + 2)
        p.drawLine(x, y + 2, x + 3, y - 1)
        p.end()


def combo(box, values, tip=""):
    item = DropDown()
    item.addItems(values)
    item.setFocusPolicy(NO_FOCUS)
    item.setToolTip(tip)
    box.addWidget(item)
    return item


def clock(seconds):
    n = max(0, int(seconds or 0))
    return f"{n//3600}:{n//60%60:02}:{n%60:02}" if n >= 3600 else f"{n//60}:{n%60:02}"


def file_size(count):
    for unit in ("B", "KB", "MB", "GB"):
        if count < 1024:
            return f"{count:.1f} {unit}"
        count /= 1024
    return f"{count:.1f} TB"


def write_ratings(rows, root, destination, completed, ratings):
    """Write only beside successfully exported RAW copies. Never replace sidecars."""
    eligible = set(completed)
    count, skipped = 0, []
    if not eligible or not ratings:
        return count, skipped
    try:
        source, target = engine._root(root), engine._root(destination)
        if source.samefile(target):
            raise ValueError("原目录与导出目录相同")
    except (OSError, ValueError) as error:
        return 0, [f"无法创建 XMP，{error}"]
    for shot in rows:
        stars = ratings.get(shot.id, 0)
        if shot.id not in eligible or not shot.raw or stars not in range(1, 6):
            continue
        try:
            relative = shot.raw.relative_to(source)
            folder = engine._descend(target, relative.parts[:-1])
            copy = folder / shot.raw.name
            engine._stamp(copy.lstat())  # Reject links and Windows reparse points.
            if copy.samefile(shot.raw) or copy.stat().st_size != shot.raw.stat().st_size:
                raise ValueError("无法确认导出副本")
            xml = ('<?xml version="1.0" encoding="UTF-8"?>\n'
                   '<x:xmpmeta xmlns:x="adobe:ns:meta/">\n'
                   '  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n'
                   '    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" '
                   f'xmp:Rating="{stars}"/>\n  </rdf:RDF>\n</x:xmpmeta>\n')
            if os.path.lexists(copy.with_suffix(".XMP")):
                raise FileExistsError()
            with copy.with_suffix(".xmp").open("xb") as stream:
                stream.write(xml.encode("utf-8"))
            count += 1
        except FileExistsError:
            skipped.append(f"{shot.name}  ·  XMP 已存在，未覆盖")
        except (ValueError, OSError) as error:
            skipped.append(f"{shot.name}  ·  未写入 XMP，{error}")
    return count, skipped


class PickCopyDialog(QDialog):
    """Review the current pick set. No destination is created before acceptance."""
    def __init__(self, owner):
        super().__init__(owner)
        self.owner = owner
        self.destination = None
        self.signature = None
        self.changed = False
        self.setWindowTitle("拾光  ·  复制已保留")
        self.setFixedWidth(506)
        self.setStyleSheet("""
            QPushButton#primary:disabled { background:#33343a; border-color:#38393e; color:#9799a0; }
            QRadioButton::indicator { width:12px; height:12px; border-radius:7px; border:1px solid #858790; }
            QRadioButton::indicator:checked { background:#f5b563; border-color:#f5b563; }
            QCheckBox::indicator:unchecked { border:1px solid #858790; border-radius:3px; }
        """)
        box = layout(self, margin=20, gap=12)
        label(box, "复制已保留", "title")
        _, scope = row(box)
        self.everything, self.filtered = QRadioButton(), QRadioButton()
        scope.addWidget(self.everything)
        scope.addWidget(self.filtered)
        self.everything.setChecked(True)
        self.summary = label(box, "", "gold")
        self.details = label(box, "", "sub")
        label(box, "目标文件夹", "section")
        _, target = row(box)
        self.path = QLineEdit()
        self.path.setReadOnly(True)
        self.path.setPlaceholderText("请选择保存副本的位置")
        target.addWidget(self.path, 1)
        self.choose = button(target, "选择文件夹…", self.pick_folder)
        _, create = row(box)
        self.create = QCheckBox("新建子文件夹")
        create.addWidget(self.create)
        self.new_name = QLineEdit("已保留")
        self.new_name.setAccessibleName("新建子文件夹名称")
        self.new_name.setVisible(False)
        create.addWidget(self.new_name, 1)
        self.create.toggled.connect(self.new_name.setVisible)
        self.create.toggled.connect(self.adjustSize)
        self.xmp = QCheckBox()
        self.xmp.setChecked(owner.db.read("xmp", False))
        box.addWidget(self.xmp)
        hint = label(box, "保留目录结构，RAW 与照片一起复制。同名冲突跳过整组，已有 XMP 不覆盖。原片和标记保持不变。", "sub")
        hint.setWordWrap(True)
        self.notice = label(box, "", "gold")
        self.notice.setWordWrap(True)
        self.notice.hide()
        _, footer = row(box)
        footer.addStretch()
        self.cancel = button(footer, "取消", self.reject, "flat")
        self.cancel.setDefault(True)
        self.confirm = button(footer, "开始复制", self.accept, "primary")
        self.confirm.setAutoDefault(False)
        self.filtered.toggled.connect(self.select_scope)
        self.sync()

    def pick_folder(self):
        target = QFileDialog.getExistingDirectory(self, "选择保存副本的文件夹",
                                                   str(self.destination or self.owner.root.parent))
        if target:
            self.destination = Path(target)
            self.path.setText(target)
            self.path.setToolTip(target)
            self.choose.setText("更改…")
            self.sync()

    def select_scope(self):
        self.signature = None
        self.changed = False
        self.sync()

    def message(self, text):
        self.notice.setText(text)
        self.notice.setVisible(bool(text))
        if self.isVisible():
            self.adjustSize()

    def sync(self):
        owner = self.owner
        picks = [s for s in owner.shots if owner.marks.get(s.id, (0, 0))[0] == 1]
        visible = [s for s in picks if s.id in owner.pos]
        self.everything.setText(f"全部已保留    {len(picks):,} 项")
        self.filtered.setText(f"当前筛选的已保留    {len(visible):,} 项")
        rows = visible if self.filtered.isChecked() else picks
        state = {s.id: owner.marks[s.id] for s in rows}
        if self.signature is not None and self.signature != state:
            self.changed = True
        self.signature, self.rows = state, rows
        photos = sum(s.kind == "photo" for s in rows)
        pairs = sum(len(s.files) == 2 for s in rows)
        count = sum(len(s.files) for s in rows)
        total = file_size(sum(s.size for s in rows))
        rated = sum(bool(s.raw and state[s.id][1]) for s in rows)
        self.summary.setText(f"{len(rows):,} 项素材    ·    {count:,} 个原片文件    ·    {total}")
        self.details.setText(f"照片 {photos:,} 张，其中 RAW 配对 {pairs:,} 组    ·    视频 {len(rows)-photos:,} 段")
        self.xmp.setText(f"为已评星的 RAW 副本附加星级 XMP（{rated:,} 个）")
        self.xmp.setEnabled(bool(rated))
        self.confirm.setEnabled(bool(rows) and self.destination is not None)
        self.confirm.setText("核对更新" if self.changed else f"复制 {len(rows):,} 项")
        self.message("此范围内没有已保留素材。" if not rows else
                     "保留标记或星级已变化，请核对最新数量。" if self.changed else "")

    def accept(self):
        self.sync()
        if not self.rows or self.destination is None:
            return
        if self.changed:
            self.changed = False
            self.sync()
            self.message("已更新复制范围，确认无误后再开始复制。")
            return
        name = self.new_name.text().strip() if self.create.isChecked() else None
        try:
            parent = engine._root(self.destination)
            if name is not None:
                if (not name or name.endswith(".") or PureWindowsPath(name).is_reserved()
                        or any(c in '<>:"/\\|?*' or ord(c) < 32 for c in name)):
                    raise ValueError("请输入有效的子文件夹名称。")
                if os.path.lexists(parent / name):
                    raise ValueError("此名称已存在，请换一个名称或直接选择已有文件夹。")
            elif parent.samefile(self.owner.root):
                raise ValueError("请选择其他目标文件夹，或勾选新建子文件夹。")
        except (OSError, ValueError) as exc:
            self.message(str(exc))
            return
        self.owner.process(self.rows, parent, include_xmp=self.xmp.isChecked(), new_folder=name)
        super().accept()


class Catalog:
    """Flags are committed immediately. Bulky, reconstructible metadata is written in batches."""
    def __init__(self, directory):
        directory.mkdir(parents=True, exist_ok=True)
        self.path = directory / "catalog.sqlite3"
        self.db = sqlite3.connect(self.path)
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS marks(id TEXT PRIMARY KEY, flag INTEGER NOT NULL, stars INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS info(id TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS analysis_v1(id TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """)

    def read(self, key, default=None):
        value = self.db.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        return json.loads(value[0]) if value else default

    def set(self, key, value):
        with self.db:
            self.db.execute("REPLACE INTO settings VALUES (?,?)", (key, json.dumps(value)))

    def save_marks(self, rows):
        with self.db:
            self.db.executemany("REPLACE INTO marks VALUES (?,?,?)", rows)

    def save_data(self, table, items):
        with self.db:
            self.db.executemany(f"REPLACE INTO {table} VALUES (?,?)",
                                ((key, json.dumps(value, separators=(",", ":"))) for key, value in items))

    def load(self, shots, stop):
        marks, info, analyses = {}, {}, {}
        with closing(sqlite3.connect(self.path)) as db:
            for start in range(0, len(shots), 400):
                if stop.is_set():
                    break
                ids = [s.id for s in shots[start:start + 400]]
                where = " WHERE id IN (" + ",".join("?" for _ in ids) + ")"
                for i, f, n in db.execute("SELECT * FROM marks" + where, ids):
                    marks[i] = (f, n)
                for table, target in (("info", info), ("analysis_v1", analyses)):
                    for i, payload in db.execute("SELECT * FROM " + table + where, ids):
                        try:
                            target[i] = json.loads(payload)
                        except ValueError:
                            pass
        return marks, info, analyses


class Dispatcher(QObject):
    """Worker callbacks arrive on the UI thread. Bounded decode pools keep browsing responsive."""
    finished = Signal(object, object)
    progress = Signal(int, str)

    def __init__(self):
        super().__init__()
        self.finished.connect(self._deliver, Qt.ConnectionType.QueuedConnection)
        self.pools = {name: ThreadPoolExecutor(workers, thread_name_prefix=name)
                      for name, workers in {"io": 1, "thumb": 3, "image": 2, "meta": 2, "ai": 2, "group": 1}.items()}
        self.closed = False

    def submit(self, pool, job, callback):
        future = self.pools[pool].submit(job)

        def finish(task):
            if not task.cancelled() and not self.closed:
                self.finished.emit(callback, task)
        future.add_done_callback(finish)
        return future

    def _deliver(self, callback, result):
        if not self.closed:
            err = result.exception()
            callback(None if err else result.result(), err)

    def close(self):
        self.closed = True
        for pool in self.pools.values():
            pool.shutdown(wait=False, cancel_futures=True)


def decode(shot, size, raw=False):
    image = engine.preview(shot, size, raw)
    if image.mode != "RGB":
        image = image.convert("RGB")
    return QImage(image.tobytes(), image.width, image.height, image.width * 3,
                  QImage.Format.Format_RGB888).copy()


class Images:
    """Per-window memory budget and a newest-visible-first thumbnail queue."""
    def __init__(self, owner):
        self.owner = owner
        self.thumbs = OrderedDict()
        self.full = OrderedDict()
        self.cost = [0, 0]
        self.todo = OrderedDict()
        self.running = set()
        self.failed = set()
        self.generation = 0

    def reset(self):
        self.generation += 1
        self.thumbs.clear()
        self.full.clear()
        self.cost = [0, 0]
        self.todo.clear()
        self.failed.clear()

    def store(self, key, image, large=False):
        memory = self.full if large else self.thumbs
        if key in memory:
            self.cost[large] -= memory.pop(key).sizeInBytes()
        if image is None:
            self.failed.add(key)
            return
        self.cost[large] += image.sizeInBytes()
        memory[key] = image
        while self.cost[large] > ((320 if large else 144) << 20) and memory:
            self.cost[large] -= memory.popitem(last=False)[1].sizeInBytes()

    def get(self, shot):
        key = shot.id
        if key in self.thumbs:
            self.thumbs.move_to_end(key)
            return self.thumbs[key]
        if key not in self.running and key not in self.failed:
            self.todo[key] = shot
            self.todo.move_to_end(key)
            if len(self.todo) > 180:
                self.todo.popitem(last=False)
            self._pump()
        return None

    def _pump(self):
        while self.todo and len(self.running) < 3:
            key, shot = self.todo.popitem()
            self.running.add(key)
            # On a 4K contact sheet hundreds of tiles may be visible. Use a smaller
            # tier so the visible working set stays inside the decoded-image budget.
            side = 256 if self.owner.width() > 2450 and self.owner.tile_size <= 220 else 512
            self.owner.work.submit("thumb", lambda s=shot, n=side: decode(s, n),
                                   lambda value, err, k=key, g=self.generation: self._receive(k, g, value))

    def _receive(self, key, generation, image):
        self.running.discard(key)
        if generation == self.generation:
            self.store(key, image)
        self._pump()
        self.owner.paint_grids()


class Sheet(QAbstractScrollArea):
    """A contact sheet costs O(visible cells) QPainter calls and zero per-file widgets."""
    def __init__(self, owner, kind, strip=False):
        super().__init__()
        self.owner, self.kind, self.strip = owner, kind, strip
        self.items = []
        self.setFocusPolicy(NO_FOCUS)
        self.setFrameShape(QFrame.Shape.NoFrame)
        self.setVerticalScrollBarPolicy(NO_SCROLL if strip else Qt.ScrollBarPolicy.ScrollBarAsNeeded)
        self.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAsNeeded if strip else NO_SCROLL)
        self.setSizePolicy(EXPAND, EXPAND)
        self.bar = self.horizontalScrollBar() if strip else self.verticalScrollBar()
        self.columns, self.w, self.h = 1, 160, 120
        self.viewport().setMouseTracking(True)
        self.viewport().setAttribute(Qt.WidgetAttribute.WA_OpaquePaintEvent)
        if strip:
            self.setFixedHeight(96)

    def set_items(self, value):
        self.items = value
        self.reshape()

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.reshape()

    def reshape(self):
        width, height = self.viewport().width(), self.viewport().height()
        if self.strip:
            self.columns, self.w, self.h = max(1, len(self.items)), 120, min(86, height)
            length, visible = len(self.items) * self.w, width
        else:
            self.columns = max(1, round(width / self.owner.tile_size))
            self.w = max(1, width // self.columns)
            self.h = round(self.w * (.57 if self.kind == "video" else .67)) + 30
            length = math.ceil(len(self.items) / self.columns) * self.h
            visible = height
        self.bar.setRange(0, max(0, length - visible))
        self.bar.setPageStep(max(1, visible))
        self.bar.setSingleStep(40)
        self.viewport().update()

    def scrollContentsBy(self, dx, dy):
        self.viewport().update()

    def ensure(self, pos):
        if pos < 0 or pos >= len(self.items):
            return
        if self.strip:
            self.bar.setValue(pos * self.w - (self.viewport().width() - self.w) // 2)
        else:
            top = pos // self.columns * self.h
            if top < self.bar.value():
                self.bar.setValue(top)
            elif top + self.h > self.bar.value() + self.viewport().height():
                self.bar.setValue(top + self.h - self.viewport().height())

    def wheelEvent(self, event):
        if self.strip:
            direction = event.angleDelta().y() or event.angleDelta().x()
            self.bar.setValue(self.bar.value() - direction)
        else:
            super().wheelEvent(event)

    def hit(self, point):
        x, y = point.x(), point.y()
        if self.strip:
            return (x + self.bar.value()) // self.w
        if x // self.w >= self.columns:
            return -1
        return (y + self.bar.value()) // self.h * self.columns + x // self.w

    def mousePressEvent(self, event):
        i = self.hit(event.pos())
        if 0 <= i < len(self.items):
            item = self.items[i]
            if event.button() == Qt.MouseButton.RightButton:
                if item.id not in self.owner.selected:
                    self.owner.select(item)
                self.owner.context_menu(item, event.globalPosition().toPoint())
            else:
                self.owner.select(item, event.modifiers())
            self.owner.setFocus()

    def mouseDoubleClickEvent(self, event):
        i = self.hit(event.pos())
        if 0 <= i < len(self.items) and not self.strip:
            self.owner.select(self.items[i])
            self.owner.show_viewer()

    def paintEvent(self, event):
        p = QPainter(self.viewport())
        p.fillRect(self.viewport().rect(), QColor("#121316"))
        try:
            if not self.items:
                p.setPen(QColor("#8b8d95"))
                message = "当前没有匹配的照片" if self.kind == "photo" else "当前没有匹配的视频"
                if self.owner.page in SMART and not self.owner.analyses:
                    message = "正在分析照片…" if self.owner.ai_running else "点击「分析照片」开始本机分析"
                p.drawText(self.viewport().rect(), CENTER, message)
                return
            p.setRenderHint(QPainter.RenderHint.Antialiasing)
            p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
            offset = self.bar.value()
            if self.strip:
                first = offset // self.w
                last = (offset + self.viewport().width()) // self.w + 1
            else:
                first = offset // self.h * self.columns
                last = ((offset + self.viewport().height()) // self.h + 1) * self.columns
            for i in range(first, min(len(self.items), last)):
                x = (i % self.columns) * self.w - (offset if self.strip else 0)
                y = (i // self.columns) * self.h - (0 if self.strip else offset)
                self.tile(p, QRect(x + 4, y + 4, self.w - 8, self.h - 8), self.items[i])
        finally:
            p.end()

    def tile(self, p, rect, item):
        if rect.width() < 16 or rect.height() < 16:
            return
        app = self.owner
        flag, stars = app.marks.get(item.id, (0, 0))
        active = item.id in app.selected
        focused = item.id == app.current
        photo = rect.adjusted(0, 0, 0, 0 if self.strip else -25)
        p.save()
        clip = QPainterPath()
        clip.addRoundedRect(QRectF(rect), 6, 6)
        p.setClipPath(clip)
        p.fillRect(rect, QColor("#090a0c"))
        im = app.images.get(item)
        if im:
            area = QRect(QPoint(), im.size().scaled(photo.size(), Qt.AspectRatioMode.KeepAspectRatio))
            area.moveCenter(photo.center())
            if flag < 0 and app.page != "reject" and not focused:
                p.setOpacity(.49)
            p.drawImage(area, im)
            p.setOpacity(1)
        else:
            p.setPen(QColor("#888b96"))
            p.drawText(photo, CENTER, "无法预览" if item.id in app.images.failed else "···")
        font = QFont(self.font())
        font.setPixelSize(11)
        font.setWeight(QFont.Weight.DemiBold)
        p.setFont(font)

        def badge(text, x, y, color="#e5e5ea", bg="#cb141518"):
            width = QFontMetrics(font).horizontalAdvance(text) + 11
            box = QRect(x if x else photo.right() - width - 5, y, width, 18)
            p.setBrush(QColor(bg))
            p.setPen(Qt.PenStyle.NoPen)
            p.drawRoundedRect(box, 4, 4)
            p.setPen(QColor(color))
            p.drawText(box, CENTER, text)

        if not self.strip:
            badge("RAW+" if len(item.files) > 1 else item.files[0].suffix[1:].upper(),
                  None, photo.y() + 6, GOLD if len(item.files) > 1 else "#efefef")
            if item.kind == "video":
                duration = app.info.get(item.id, {}).get("duration")
                badge("▶ " + (clock(duration) if duration else ""), photo.x() + 6, photo.y() + 6)
            tail = rect.adjusted(0, rect.height() - 25, 0, 0)
            p.fillRect(tail, QColor("#4b3724" if active else "#24262b"))
            score = app.analyses.get(item.id, {}).get("score")
            suffix = f"★ {stars}" if stars else (f"{score} 分" if score is not None else "")
            if suffix:
                p.setPen(QColor(GOLD if stars else "#bbc0c9"))
                p.drawText(tail.adjusted(0, 0, -8, 0), Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter, suffix)
            font.setPixelSize(12)
            p.setFont(font)
            name = QFontMetrics(font).elidedText(item.name, Qt.TextElideMode.ElideMiddle,
                                                 max(12, rect.width() - (59 if suffix else 16)))
            p.setPen(QColor(GOLD if active else "#e2e3e6"))
            p.drawText(tail.adjusted(8, 0, -4, 0), LEFT, name)
        group = app.group_for.get(item.id) if app.page == "similar" and not self.strip else None
        if flag or group is not None:
            best = group is not None and app.groups[group][0] == item.id
            tint = MINT if flag == 1 else CORAL if flag == -1 else GOLD if best else "#ccd0d8"
            text = {1: "保留", -1: "待删", 0: "优选" if best else "相似"}[flag]
            if group is not None:
                text = f"#{group+1}  {text}"
            badge(("✓" if flag == 1 else "×") if self.strip else text,
                  photo.x() + 6, photo.bottom() - 24, "#191a1c", tint)
        p.setClipping(False)
        p.setBrush(Qt.BrushStyle.NoBrush)
        p.setPen(QPen(QColor(GOLD if active else "#33353a"), 2 if focused else 1))
        p.drawRoundedRect(rect, 6, 6)
        p.restore()


class Photo(QWidget):
    def __init__(self, owner, reference=False):
        super().__init__()
        self.owner = owner
        self.reference = reference
        self.image = None
        self.message = ""
        self.zoom = 0.
        self.offset = QPointF()
        self.anchor = QPointF()
        self.setSizePolicy(EXPAND, EXPAND)

    def change(self, image, message=""):
        self.image = image
        self.message = message
        self.update()

    def set_zoom(self, value):
        was_fit = not self.zoom
        self.zoom = min(12, max(.05, value)) if value else 0.
        if not self.zoom:
            self.offset = QPointF()
        if self.reference:
            if was_fit and self.zoom and self.owner.reference:
                self.owner.load_reference()
        else:
            self.owner.zoom_button.setText(f"{self.zoom:.0%}  ·  适应" if self.zoom else "100%")
            if was_fit and self.zoom:
                self.owner.load_photo()
            if self.owner.reference:
                self.owner.ref_photo.set_zoom(self.zoom)
        self.update()

    def paintEvent(self, event):
        p = QPainter(self)
        p.fillRect(self.rect(), QColor("#0a0b0d"))
        im = self.image
        if im:
            scale = self.zoom / self.devicePixelRatioF() if self.zoom else min(
                self.width() / im.width(), self.height() / im.height())
            width, height = im.width() * scale, im.height() * scale
            x, y = (self.width() - width) * .5, (self.height() - height) * .5
            self.offset = QPointF(min(max(0, -x), max(min(0, x), self.offset.x())),
                                  min(max(0, -y), max(min(0, y), self.offset.y())))
            p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, scale < 1)
            p.drawImage(QRectF(x + self.offset.x(), y + self.offset.y(), width, height), im)
        if self.reference and self.owner.reference:
            p.setPen(QColor(GOLD))
            box = QRect(10, 10, 195, 25)
            p.fillRect(box, QColor("#da16171a"))
            p.drawText(box, CENTER, p.fontMetrics().elidedText("参考  ·  " + self.owner.reference.name,
                                                               Qt.TextElideMode.ElideMiddle, 184))
        if self.message:
            p.setPen(QColor("#f0efed"))
            box = QRect(0, self.height() - 34, self.width(), 34) if im else self.rect()
            if im:
                p.fillRect(box, QColor("#bd121316"))
            p.drawText(box, CENTER, self.message)
        p.end()

    def mousePressEvent(self, event):
        self.anchor = event.position()
        self.owner.setFocus()

    def mouseMoveEvent(self, event):
        if self.zoom and event.buttons() & Qt.MouseButton.LeftButton:
            self.offset += event.position() - self.anchor
            self.anchor = event.position()
            self.update()

    def mouseDoubleClickEvent(self, event):
        self.set_zoom(0 if self.zoom else 1)

    def wheelEvent(self, event):
        if not self.image:
            return
        start = self.zoom or min(self.width() / self.image.width(), self.height() / self.image.height()) * self.devicePixelRatioF()
        self.set_zoom(start * (1.2 if event.angleDelta().y() > 0 else 1 / 1.2))


class Video(QWidget):
    def __init__(self, owner):
        super().__init__()
        self.owner = owner
        self.item = None
        box = layout(self, gap=0)
        self.player = QMediaPlayer(self)
        self.audio = QAudioOutput(self)
        self.player.setAudioOutput(self.audio)
        self.viewport = QVideoWidget(self)
        self.viewport.setMinimumSize(80, 60)
        self.viewport.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Ignored)
        self.player.setVideoOutput(self.viewport)
        box.addWidget(self.viewport, 1)
        self.error, error = row(box, "bar", 8)
        label(error, "当前编码无法在应用中播放", "sub", 1)
        button(error, "默认播放器打开", lambda: QDesktopServices.openUrl(QUrl.fromLocalFile(str(self.item.files[0]))))
        self.error.hide()
        _, controls = row(box, "bar", 6)
        self.toggle_button = button(controls, "播放", self.toggle)
        self.bar = QSlider(HORIZONTAL)
        self.bar.setFocusPolicy(NO_FOCUS)
        self.bar.setRange(0, 0)
        self.bar.sliderMoved.connect(self.player.setPosition)
        self.bar.sliderReleased.connect(lambda: self.player.setPosition(self.bar.value()))
        self.bar.actionTriggered.connect(lambda _: self.player.setPosition(self.bar.sliderPosition())
                                         if not self.bar.isSliderDown() else None)
        controls.addWidget(self.bar, 1)
        self.time = label(controls, "0:00 / 0:00", "sub")
        self.speed = combo(controls, ["0.5×", "1×", "1.5×", "2×"], "播放速度")
        self.speed.setCurrentIndex(1)
        self.speed.currentIndexChanged.connect(lambda n: self.player.setPlaybackRate((.5, 1, 1.5, 2)[n]))
        self.mute = button(controls, "静音", lambda: self.audio.setMuted(self.mute.isChecked()), check=True)
        self.mute.setChecked(owner.db.read("muted", True))
        self.audio.setMuted(self.mute.isChecked())
        self.mute.toggled.connect(lambda x: owner.db.set("muted", x))
        self.auto = QCheckBox("连播")
        self.auto.setChecked(owner.db.read("playnext", False))
        self.auto.toggled.connect(lambda x: owner.db.set("playnext", x))
        controls.addWidget(self.auto)
        self.player.durationChanged.connect(lambda duration: self.bar.setRange(0, max(0, duration)))
        self.player.positionChanged.connect(self.position)
        self.player.playbackStateChanged.connect(lambda state: self.toggle_button.setText(
            "暂停" if state == QMediaPlayer.PlaybackState.PlayingState else "播放"))
        self.player.errorOccurred.connect(lambda *_: self.error.setVisible(self.item is not None))
        self.player.mediaStatusChanged.connect(self.status)

    def status(self, state):
        if state == QMediaPlayer.MediaStatus.EndOfMedia and self.auto.isChecked() and self.item:
            current = self.item.id
            QTimer.singleShot(0, lambda: self.owner.step(1) if self.owner.current == current and self.owner.viewing else None)

    def position(self, ms):
        if not self.bar.isSliderDown():
            self.bar.setValue(ms)
        self.time.setText(f"{clock(ms / 1000)} / {clock(self.player.duration() / 1000)}")

    def toggle(self):
        if self.player.isPlaying():
            self.player.pause()
        else:
            self.player.play()

    def play(self, item):
        self.item = item
        self.error.hide()
        self.player.setSource(QUrl.fromLocalFile(str(item.files[0])))
        self.player.play()

    def stop(self):
        if self.item:
            self.item = None
            self.player.stop()
            self.player.setSource(QUrl())


class Window(QMainWindow):
    live_command = Signal(object)
    picks_changed = Signal()

    def __init__(self):
        super().__init__()
        self.db = Catalog(HOME)
        self.work = Dispatcher()
        self.work.progress.connect(self.report)
        self.images = Images(self)
        self.root = None
        self.epoch = 0
        self.stop = Event()
        self.live = None
        self.confirming_delete = False
        self.live_command.connect(self._live_edit, Qt.ConnectionType.QueuedConnection)
        self.live_timer = QTimer(self)
        self.live_timer.setInterval(1000)
        self.live_timer.timeout.connect(self._live_tick)
        self.io = self.scanning = self.ai_running = self.meta_running = self.grouping = False
        self.group_token = self.ai_token = 0
        self.errors = []
        self.shots, self.groups, self.people, self.undo = [], [], [], []
        self.items, self.marks, self.info, self.analyses, self.group_for = {}, {}, {}, {}, {}
        self.visible, self.pos = {"photo": [], "video": []}, {}
        self.current, self.selected, self.anchor = None, set(), None
        self.page, self.start, self.end = "all", "", ""
        self.person = None
        self.person_index = {}
        self.names = self.db.read("names", {})
        self.tile_size = self.db.read("tile", 190)
        self.viewing = False
        self.image_task, self.prefetch = None, []
        self.reference_task = self.reference = None
        self.slides = QTimer(self)
        self.slides.setInterval(2400)
        self.slides.timeout.connect(self.slide_next)
        self.large_request = None
        self.setWindowTitle(NAME)
        self.resize(1390, 875)
        self.setMinimumSize(1010, 640)
        self.setAcceptDrops(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.build()
        self.update_labels()
        self.search_timer = QTimer(self)
        self.search_timer.setSingleShot(True)
        self.search_timer.timeout.connect(self.refresh)
        self.search.textChanged.connect(lambda: self.search_timer.start(120))
        self.tick = QTimer(self)
        self.tick.timeout.connect(self.flush)
        self.tick.start(240)
        self.results = {"info": [], "analysis_v1": []}
        QApplication.instance().installEventFilter(self)

    def build(self):
        root = QWidget()
        self.setCentralWidget(root)
        root.setObjectName("surface")
        outer = layout(root, gap=1)
        _, header = row(outer, "bar", 12, 10)
        icon = label(header, "")
        if ICON.exists():
            icon.setPixmap(QIcon(str(ICON)).pixmap(32, 32))
        label(header, "LumaCull", "title")
        label(header, "拾光", "gold")
        header.addSpacing(16)
        self.open_button = button(header, "打开文件夹", self.choose, "primary", "Ctrl + O")
        self.rescan = button(header, "刷新", self.reload, "", "刷新素材   F5")
        self.subfolders = QCheckBox("含子文件夹")
        self.subfolders.setChecked(self.db.read("recursive", True))
        self.subfolders.setFocusPolicy(NO_FOCUS)
        self.subfolders.toggled.connect(self.change_recursive)
        header.addWidget(self.subfolders)
        self.folder = label(header, "尚未打开文件夹", "sub", 1)
        self.phone_button = button(header, "手机选片", self.phone, tip="通过同一 Wi-Fi 在手机浏览器打开拾光")
        self.preset_button = button(header, "预设出片", self.preset_export,
                                    tip="调色预设库与批量 JPEG 导出   Ctrl + Shift + E\n也可拖入预设 JSON 文件")
        self.export_button = button(header, "导出副本", self.export_menu)
        self.review_button = button(header, "复核待删", self.review, "bad")
        button(header, "快捷键", self.help, "flat", "帮助   F1")
        self.live_bar, sharing = row(outer, "sharing", 6, 12)
        self.live_bar.setStyleSheet("QWidget#sharing { background:#1c342f; }")
        self.live_bar.hide()
        live_badge = label(sharing, "  ●  正在共享当前图库", "gold")
        live_badge.setStyleSheet("color:#8ae0bd;")
        self.live_note = label(sharing, "", "", 1)
        self.live_clock = label(sharing, "", "sub")
        button(sharing, "查看二维码", self.phone, "flat")
        self.live_stop = button(sharing, "停止共享", self.stop_live, "bad")
        _, main = row(outer, gap=1)
        outer.setStretch(2, 1)
        self.sidebar = QWidget()
        self.sidebar.setObjectName("panel")
        self.sidebar.setFixedWidth(174)
        main.addWidget(self.sidebar)
        nav = layout(self.sidebar, margin=12, gap=3)
        self.nav = {}
        for key, text in PAGES.items():
            if key in ("all", "top"):
                nav.addSpacing(4 if key == "all" else 10)
                label(nav, "素材库" if key == "all" else "本机智能", "section")
                nav.addSpacing(3)
            self.nav[key] = button(nav, text, lambda key=key: self.shelf(key), "nav", check=True)
        nav.addStretch()
        self.ai_status = label(nav, "尚未分析", "sub")
        self.ai_status.setWordWrap(True)
        self.progress = QProgressBar()
        self.progress.setTextVisible(False)
        nav.addWidget(self.progress)
        nav.addSpacing(5)
        self.analyze_button = button(nav, "分析照片", self.toggle_ai, "", "仅在本机识别人像、场景、相似照片并评估质量")
        self.manage = button(nav, "本机设置", self.settings, "flat")
        self.workspace = QStackedWidget()
        main.addWidget(self.workspace, 1)
        welcome = QWidget()
        self.workspace.addWidget(welcome)
        intro = layout(welcome, gap=12)
        intro.addStretch()
        mark = label(intro, "")
        if ICON.exists():
            mark.setPixmap(QIcon(str(ICON)).pixmap(92, 92))
        mark.setAlignment(CENTER)
        label(intro, "把拍摄文件夹拖到这里", "hero").setAlignment(CENTER)
        label(intro, "自动合并同名 RAW 与 JPG   ·   保留原目录   ·   本机分析", "sub").setAlignment(CENTER)
        _, welcome_buttons = row(intro, margin=12)
        welcome_buttons.addStretch()
        self.welcome_open = button(welcome_buttons, "选择文件夹", self.choose, "primary")
        self.recent = button(welcome_buttons, "最近使用", self.recent_menu)
        button(welcome_buttons, "手机选片", self.phone)
        self.recent.setEnabled(bool(self.db.read("recent", [])))
        welcome_buttons.addStretch()
        intro.addStretch()
        library = QWidget()
        self.workspace.addWidget(library)
        grid = layout(library, gap=0)
        _, filters = row(grid, "panel", 10, 7)
        self.search = QLineEdit()
        self.search.setPlaceholderText("文件名或相机")
        self.search.setClearButtonEnabled(True)
        filters.addWidget(self.search, 1)
        self.date_button = button(filters, "拍摄日期", self.dates, check=True)
        self.stars = combo(filters, ["全部星级"] + [f"★ {i} 以上" for i in range(1, 6)])
        self.order = combo(filters, ["文件名", "拍摄日期", "星级", "AI 评分", "文件大小"])
        self.reverse = button(filters, "↑", self.reverse_order, tip="切换升序与降序", check=True)
        self.raw_only = button(filters, "RAW", self.refresh, tip="只显示含 RAW 的照片", check=True)
        self.mode = combo(filters, ["双栏", "照片", "视频"])
        for item in (self.stars, self.order, self.mode):
            item.currentIndexChanged.connect(lambda _: self.refresh())
        button(filters, "重置", self.reset_filters, "flat")
        self.tools, self.context = row(grid, "panel", 9)
        self.page_label = label(self.context, "", "gold")
        self.limit = QSpinBox()
        self.limit.setRange(1, 99999)
        self.limit.setPrefix("前 ")
        self.limit.setSuffix(" 张")
        self.limit.setValue(self.db.read("limit", 30))
        self.limit.setKeyboardTracking(False)
        self.limit.valueChanged.connect(lambda _: self.refresh())
        self.context.addWidget(self.limit)
        self.diverse = QCheckBox("同场景只选一张")
        self.diverse.setChecked(self.db.read("diverse", True))
        self.diverse.toggled.connect(lambda _: self.refresh())
        self.context.addWidget(self.diverse)
        self.person_button = button(self.context, "选择人物", self.people_dialog)
        self.rename_button = button(self.context, "命名", self.rename_person)
        self.context_note = label(self.context, "", "sub", 1)
        self.batch_reject = button(self.context, "标记建议待删", self.mark_similar, "bad")
        self.batch_keep = button(self.context, "全部标为保留", self.keep_top, "good")
        self.copy_picks_button = button(self.context, "复制已保留…", self.copy_picks, "primary")
        self.clear_reject = button(self.context, "撤销这些标记", self.unreject)
        self.trash_button = button(self.context, "移到回收站…", self.trash_dialog, "danger")
        self.split = QSplitter(HORIZONTAL)
        self.split.setChildrenCollapsible(False)
        self.split.setHandleWidth(3)
        grid.addWidget(self.split, 1)
        self.grids, self.panes, self.headers = {}, {}, {}
        for kind in ("photo", "video"):
            pane = QWidget()
            self.panes[kind] = pane
            self.split.addWidget(pane)
            pane.setMinimumWidth(213)
            box = layout(pane, margin=6, gap=4)
            _, title = row(box, margin=4)
            self.headers[kind] = label(title, "", "section", 1)
            self.grids[kind] = Sheet(self, kind)
            box.addWidget(self.grids[kind], 1)
        self.split.setSizes([680, 410])
        detail = QWidget()
        self.workspace.addWidget(detail)
        body = layout(detail, gap=0)
        _, line = row(body, "panel", 8)
        button(line, "‹  网格", self.back, tip="Esc")
        self.frame_label = label(line, "", "", 1)
        self.score_label = label(line, "", "gold")
        self.raw_button = button(line, "查看 RAW", self.load_photo, check=True)
        self.compare_button = button(line, "并排对比", self.compare, tip="固定当前照片，对比相邻照片   C", check=True)
        self.slide_button = button(line, "幻灯播放", self.toggle_slides, tip="每 2.4 秒浏览下一张   Shift + S", check=True)
        self.zoom_button = button(line, "100%", self.zoom_toggle, tip="原始尺寸 / 适应窗口   Z")
        button(line, "全屏", self.toggle_fullscreen, tip="F11")
        self.photos = QWidget()
        side = layout(self.photos, True, gap=2)
        self.ref_photo = Photo(self, reference=True)
        self.ref_photo.hide()
        side.addWidget(self.ref_photo, 1)
        self.photo = Photo(self)
        side.addWidget(self.photo, 1)
        self.video = Video(self)
        self.stage = QStackedWidget()
        self.stage.addWidget(self.photos)
        self.stage.addWidget(self.video)
        body.addWidget(self.stage, 1)
        self.quality_note = label(body, "", "sub")
        self.quality_note.setMargin(7)
        self.quality_note.setMinimumWidth(1)
        self.quality_note.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
        self.strip = Sheet(self, "photo", strip=True)
        body.addWidget(self.strip)
        self.actions, actions = row(outer, "bar", 8, 7)
        self.position = label(actions, "", "sub")
        button(actions, "‹", lambda: self.step(-1), tip="上一张   ←")
        button(actions, "›", lambda: self.step(1), tip="下一张   →")
        self.open_asset = button(actions, "预览", self.space, tip="空格键")
        self.asset_label = label(actions, "", "", 1)
        self.color_button = button(actions, "调色  E", self.color_lab, tip="打开照片调色工作台，可多选照片")
        self.advance = QCheckBox("标记后前进")
        self.advance.setChecked(self.db.read("advance", True))
        self.advance.toggled.connect(lambda value: self.db.set("advance", value))
        actions.addWidget(self.advance)
        button(actions, "保留  A", lambda: self.mark(1), "good")
        button(actions, "待删  S", lambda: self.mark(-1), "bad")
        button(actions, "清除  D", lambda: self.mark(0))
        self.undo_button = button(actions, "撤销", self.undo_mark, tip="Ctrl + Z")
        _, status = row(outer, "panel", 6)
        self.status = label(status, "所有预览与分析均在本机完成", "sub", 1)
        self.count_label = label(status, "", "sub")
        label(status, "缩略图", "sub")
        self.tile_size_control = QSlider(HORIZONTAL)
        self.tile_size_control.setFocusPolicy(NO_FOCUS)
        self.tile_size_control.setRange(125, 330)
        self.tile_size_control.setValue(self.tile_size)
        self.tile_size_control.setFixedWidth(105)
        self.tile_size_control.valueChanged.connect(self.resize_tiles)
        status.addWidget(self.tile_size_control)

    def resize_tiles(self, size):
        self.tile_size = size
        for sheet in self.grids.values():
            sheet.reshape()
        self.ensure_current()

    def change_recursive(self, checked):
        self.db.set("recursive", checked)
        self.reload()

    def report(self, epoch, text):
        if epoch == self.epoch:
            self.status.setText(text)

    def notify(self, text):
        self.status.setText(str(text))
        self.status.setToolTip(str(text))

    def warn(self, text):
        self.notify(text)
        if _SMOKE:
            self.errors.append(str(text))
        else:
            QMessageBox.warning(self, NAME, str(text))

    def choose(self):
        if self.io or self.scanning:
            return
        selected = QFileDialog.getExistingDirectory(self, "选择素材文件夹", str(self.root or Path.home()))
        if selected:
            self.open(Path(selected))

    def recent_menu(self):
        menu = QMenu(self)
        for path in self.db.read("recent", []):
            menu.addAction(path, lambda _=False, p=path: self.open(Path(p)))
        menu.exec(self.recent.mapToGlobal(QPoint(0, self.recent.height())))

    def reload(self):
        if self.root and not self.io and not self.scanning:
            self.open(self.root)

    def dragEnterEvent(self, event):
        if not self.io and not self.scanning and event.mimeData().hasUrls():
            event.acceptProposedAction()

    def dropEvent(self, event):
        urls = event.mimeData().urls()
        if urls and urls[0].isLocalFile():
            entry = Path(urls[0].toLocalFile())
            if entry.is_file() and entry.suffix.lower() == ".json":
                try:
                    import presets
                    from preset_ui import import_file
                    added = import_file(self, presets.Library(), entry)
                    if added:
                        self.notify(f"已导入 {len(added)} 个预设  ·  点击「预设出片」使用")
                except Exception as exc:
                    self.warn(f"无法导入预设，{exc}")
            else:
                self.open(entry if entry.is_dir() else entry.parent)
            event.acceptProposedAction()

    def open(self, directory):
        if self.io or self.scanning:
            return
        if not directory.is_dir():
            self.warn("文件夹已移动或无法访问。")
            return
        self.stop_live()
        self.back()
        self.flush()
        self.stop.set()
        self.epoch += 1
        self.group_token += 1
        self.ai_token += 1
        self.stop = Event()
        self.ai_running = self.meta_running = self.grouping = False
        self.scanning = True
        self.notify("正在读取文件夹…")
        self.update_labels()
        recursive = self.subfolders.isChecked()
        epoch, stop = self.epoch, self.stop

        def scan():
            def progress(n):
                if stop.is_set():
                    raise InterruptedError()
                if n % 1024 == 0:
                    self.work.progress.emit(epoch, f"正在读取目录  ·  {n:,} 个文件")
            shots = engine.scan(directory, recursive, progress)
            return shots, self.db.load(shots, stop)

        def ready(result, error):
            if epoch != self.epoch:
                return
            self.scanning = False
            if error:
                self.update_labels()
                self.warn(f"读取目录失败\n{error}")
                return
            self.shots, (self.marks, self.info, self.analyses) = result
            self.items = {s.id: s for s in self.shots}
            self.root = directory
            self.folder.setText(directory.name or str(directory))
            self.folder.setToolTip(str(directory))
            history = [str(directory)] + [p for p in self.db.read("recent", []) if p != str(directory)]
            self.db.set("recent", history[:8])
            self.recent.setEnabled(True)
            self.images.reset()
            self.undo.clear()
            self.people, self.groups, self.group_for, self.person = [], [], {}, None
            self.current, self.selected, self.anchor = None, set(), None
            self.page = "all"
            self.reset_filters()
            self.workspace.setCurrentIndex(1)
            self.setFocus()
            pairs = sum(len(s.files) > 1 for s in self.shots)
            self.notify(f"{len(self.shots):,} 条素材   ·   {pairs:,} 对 RAW 已合并" if self.shots else "文件夹内没有受支持的照片或视频")
            self.start_batch(False)
            self.regroup()

        self.work.submit("io", scan, ready)


    def toggle_ai(self):
        if self.ai_running:
            self.ai_token += 1
            self.ai_running = False
            self.flush()
            self.regroup()
            self.notify("分析已暂停，进度保存在本机。")
            self.update_labels()
        else:
            self.start_batch(True)

    def start_batch(self, ai):
        """Submit at most two tasks, schedule the next only after processing a result."""
        if self.scanning or self.io:
            return
        table = "analysis_v1" if ai else "info"
        existing = self.analyses if ai else self.info
        missing = [s for s in self.shots if s.id not in existing and (not ai or s.kind == "photo")]
        if not missing:
            if ai:
                self.notify("当前目录的照片均已分析。")
            self.update_labels()
            return
        if ai:
            self.ai_running = True
            self.ai_token += 1
        else:
            self.meta_running = True
        self.update_labels()
        epoch, token = self.epoch, self.ai_token
        queue = iter(missing)
        done, failed = 0, 0
        reason = ""

        def next_one():
            shot = next(queue, None)
            if not shot:
                return

            def run():
                if ai:
                    return vision.analyze(engine.preview(shot, 1280))
                return engine.metadata(shot)

            def received(value, error):
                nonlocal done, failed, reason
                if epoch != self.epoch or (ai and token != self.ai_token):
                    return
                done += 1
                if error:
                    failed += 1
                    reason = str(error)
                elif shot.id in self.items:
                    existing[shot.id] = value
                    self.results[table].append((shot.id, value))
                if done < len(missing):
                    next_one()
                    return
                if ai:
                    self.ai_running = False
                else:
                    self.meta_running = False
                self.flush()
                if ai:
                    self.regroup()
                    self.notify(f"分析结束   ·   新增 {done-failed:,} 张" + (
                        f"   ·   {failed} 张失败，{reason}" if failed else ""))
                self.update_labels()

            self.work.submit("ai" if ai else "meta", run, received)

        next_one()
        next_one()

    def flush(self):
        changed = False
        for table, entries in self.results.items():
            if entries:
                changed = True
                try:
                    self.db.save_data(table, entries)
                except (sqlite3.Error, TypeError) as exc:
                    self.notify("无法保存分析缓存，" + str(exc))
                entries.clear()
        if not changed:
            return
        if self.page in SMART or self.start or self.end or self.search.text() or self.order.currentIndex() in (1, 3):
            self.refresh()
        else:
            self.paint_grids()
            self.update_labels()

    def regroup(self):
        self.group_token += 1
        token = self.group_token
        if not self.analyses:
            self.grouping = False
            self.set_groups([], [])
            return
        self.grouping = True
        self.update_labels()
        data = {s.id: self.analyses[s.id] for s in self.shots if s.id in self.analyses}

        def ready(value, error):
            if token != self.group_token:
                return
            self.grouping = False
            if error:
                self.notify("人物和相似照片分组失败，" + str(error))
                self.set_groups([], [])
            else:
                self.set_groups(*value)

        self.work.submit("group", lambda: (vision.groups(data), vision.people(data)), ready)

    def set_groups(self, groups, people):
        self.groups = groups
        self.group_for = {key: i for i, group in enumerate(groups) for key in group}
        self.people = people
        self.person_index = {p["id"]: i for i, p in enumerate(people)}
        if not any(person["id"] == self.person for person in people):
            self.person = people[0]["id"] if people else None
        self.refresh()

    def shelf(self, page):
        if self.io or self.scanning:
            self.update_labels()
            return
        self.back()
        self.page = page
        if page in SMART:
            self.mode.setCurrentIndex(0)
            if not self.ai_running and not self.analyses:
                self.start_batch(True)
        self.refresh()
        if page == "person" and self.people:
            self.people_dialog()

    def reset_filters(self):
        self.start = self.end = ""
        self.date_button.setText("拍摄日期")
        self.date_button.setChecked(False)
        for item in (self.stars, self.order, self.mode):
            item.blockSignals(True)
            item.setCurrentIndex(0)
            item.blockSignals(False)
        self.search.clear()
        self.reverse.setChecked(False)
        self.reverse.setText("↑")
        self.raw_only.setChecked(False)
        self.refresh()

    def dates(self):
        self.date_button.setChecked(bool(self.start or self.end))
        dialog = QDialog(self)
        dialog.setWindowTitle("按拍摄日期筛选")
        box = layout(dialog, margin=18)
        label(box, "按拍摄日期筛选", "title")
        label(box, "包含开始和结束两天，缺少拍摄时间时使用文件日期。", "sub")
        controls = []
        for title, value in (("从", self.start), ("至", self.end)):
            _, line = row(box)
            active = QCheckBox(title)
            active.setChecked(bool(value) or not (self.start or self.end))
            line.addWidget(active)
            edit = QDateEdit(QDate.fromString(value, "yyyy-MM-dd") if value else QDate.currentDate())
            edit.setCalendarPopup(True)
            edit.setDisplayFormat("yyyy-MM-dd")
            edit.setEnabled(active.isChecked())
            active.toggled.connect(edit.setEnabled)
            line.addWidget(edit, 1)
            controls.append((active, edit))

        def apply(clear=False):
            first, last = (e.date().toString("yyyy-MM-dd") if c.isChecked() and not clear else "" for c, e in controls)
            if first and last and last < first:
                QMessageBox.warning(dialog, NAME, "结束日期不能早于开始日期。")
                return
            self.start, self.end = first, last
            self.date_button.setChecked(bool(first or last))
            self.date_button.setText("日期已筛选" if first or last else "拍摄日期")
            self.date_button.setToolTip(f"{first or '不限'} 至 {last or '不限'}")
            dialog.accept()
            self.refresh()

        _, bottom = row(box)
        button(bottom, "清空", lambda: apply(True))
        bottom.addStretch()
        button(bottom, "取消", dialog.reject)
        button(bottom, "应用", apply, "primary")
        dialog.exec()

    def reverse_order(self):
        self.reverse.setText("↓" if self.reverse.isChecked() else "↑")
        self.refresh()

    def matches(self):
        page = self.page
        needle = self.search.text().strip().casefold()
        stars = self.stars.currentIndex()
        mode = 1 if page in SMART else self.mode.currentIndex()
        only_raw = self.raw_only.isChecked()
        person = next((set(p["members"]) for p in self.people if p["id"] == self.person), set())
        flag_filter = {"reject": -1, "pick": 1, "neutral": 0}.get(page)
        output = []
        for s in self.shots:
            if (mode == 1 and s.kind != "photo") or (mode == 2 and s.kind != "video") or (only_raw and not s.raw):
                continue
            flag, grade = self.marks.get(s.id, (0, 0))
            if grade < stars or (flag_filter is not None and flag_filter != flag):
                continue
            meta = self.info.get(s.id, {})
            day = meta.get("date") or s.date
            if self.start and day < self.start or self.end and day > self.end:
                continue
            if needle and needle not in (meta.get("camera") or "").casefold() and not any(needle in p.name.casefold() for p in s.files):
                continue
            data = self.analyses.get(s.id)
            if page == "top" and (not data or flag < 0):
                continue
            if page in ("portrait", "landscape") and not (data and data[page]):
                continue
            if page == "person" and s.id not in person:
                continue
            output.append(s)
        if page == "similar":
            allowed = {s.id for s in output}
            output = []
            for group in self.groups:
                subset = [self.items[key] for key in group if key in allowed]
                if len(subset) > 1:
                    output.extend(subset)
        elif page == "top":
            output.sort(key=lambda s: -self.analyses[s.id]["score"])
            if self.diverse.isChecked():
                unique = {}
                for shot in output:
                    unique.setdefault(self.group_for.get(shot.id, shot.id), shot)
                output = list(unique.values())
            output = output[:self.limit.value()]
        else:
            order = self.order.currentIndex()
            if order:
                keys = {1: lambda s: self.info.get(s.id, {}).get("date") or s.date,
                        2: lambda s: self.marks.get(s.id, (0, 0))[1],
                        3: lambda s: self.analyses.get(s.id, {}).get("score", -1),
                        4: lambda s: s.size}
                output.sort(key=keys[order], reverse=self.reverse.isChecked())
            elif self.reverse.isChecked():
                output.reverse()
        return output

    def refresh(self):
        previous = self.current
        old_item = self.items.get(previous)
        old_kind = old_item.kind if old_item else "photo"
        old_index = self.pos.get(previous, 0)
        self.visible = {"photo": [], "video": []}
        self.pos = {}
        for shot in self.matches():
            lane = self.visible[shot.kind]
            self.pos[shot.id] = len(lane)
            lane.append(shot)
        self.selected.intersection_update(self.pos)
        if previous not in self.pos:
            lane = self.visible[old_kind] or self.visible["photo"] or self.visible["video"]
            self.current = lane[min(old_index, len(lane) - 1)].id if lane else None
            self.selected = {self.current} if self.current else set()
            self.anchor = self.current
        mode = 1 if self.page in SMART else self.mode.currentIndex()
        for k, category in enumerate(("photo", "video")):
            self.panes[category].setVisible(mode in (0, k + 1))
            self.grids[category].set_items(self.visible[category])
            plural = "照片" if k == 0 else "视频"
            self.headers[category].setText(f"{plural}     {len(self.visible[category]):,}")
        if self.viewing:
            if not self.current:
                self.back()
            elif self.current != previous:
                self.load_current()
            else:
                self.strip.set_items(self.visible[self.items[self.current].kind])
        if self.current != previous:
            self.ensure_current()
        self.update_labels()

    def paint_grids(self):
        for sheet in [*self.grids.values(), self.strip]:
            if sheet.isVisible():
                sheet.viewport().update()

    def update_labels(self):
        busy = self.scanning or self.io
        loaded = self.root is not None
        ready = bool(self.current) and not busy
        self.actions.setVisible(loaded)
        self.actions.setEnabled(ready or (bool(self.undo) and not busy))
        self.workspace.setEnabled(not busy)
        self.open_button.setEnabled(not busy)
        self.rescan.setEnabled(loaded and not busy)
        self.subfolders.setEnabled(not busy)
        self.phone_button.setVisible(loaded)
        self.phone_button.setEnabled(not busy)
        self.preset_button.setEnabled(not busy)
        self.export_button.setEnabled(loaded and not busy and bool(self.shots))
        self.undo_button.setEnabled(bool(self.undo))
        self.manage.setEnabled(not busy)
        np = sum(s.kind == "photo" for s in self.shots)
        n = len(self.shots)
        keep = sum(flag == 1 for flag, _ in self.marks.values())
        reject = sum(flag == -1 for flag, _ in self.marks.values())
        counts = {"all": n, "pick": keep, "reject": reject, "neutral": n-keep-reject, "person": len(self.people)}
        for key, btn in self.nav.items():
            btn.setChecked(self.page == key)
            btn.setEnabled(loaded and not busy)
            btn.setText(PAGES[key] + (f"    {counts[key]:,}" if key in counts else ""))
        self.review_button.setText(f"复核待删   {reject:,}")
        self.review_button.setEnabled(bool(reject) and not busy)
        self.count_label.setText(f"显示 {len(self.pos):,} / {n:,}   ·   保留 {keep:,}   ·   待删 {reject:,}" if n else "")
        self.analyze_button.setEnabled(bool(np) and not busy)
        self.analyze_button.setText("暂停分析" if self.ai_running else "继续分析" if 0 < len(self.analyses) < np else
                                    "已分析全部照片" if np and len(self.analyses) == np else "分析照片")
        if np == len(self.analyses) and not self.ai_running:
            self.analyze_button.setEnabled(False)
        self.ai_status.setText("正在整理分组…" if self.grouping else
                               f"{'分析中' if self.ai_running else '已分析'}   {len(self.analyses):,} / {np:,}")
        self.progress.setRange(0, max(1, np))
        self.progress.setValue(len(self.analyses))
        self.tools.setVisible(self.page in SMART or self.page in ("pick", "reject"))
        self.copy_picks_button.setVisible(self.page == "pick")
        self.copy_picks_button.setEnabled(bool(keep) and not busy)
        self.page_label.setText(PAGES[self.page])
        self.mode.setEnabled(self.page not in SMART)
        self.order.setEnabled(self.page not in ("top", "similar"))
        self.reverse.setEnabled(self.order.isEnabled())
        for item in (self.limit, self.diverse, self.batch_keep):
            item.setVisible(self.page == "top")
        self.batch_keep.setEnabled(bool(self.pos))
        self.batch_reject.setVisible(self.page == "similar")
        self.batch_reject.setEnabled(bool(self.suggested()) and not self.grouping and not self.ai_running)
        self.trash_button.setVisible(self.page == "reject")
        self.clear_reject.setVisible(self.page == "reject")
        self.trash_button.setEnabled(bool(self.pos))
        self.clear_reject.setEnabled(bool(self.pos))
        self.person_button.setVisible(self.page == "person")
        self.person_button.setText(self.person_name(self.person) if self.person else "选择人物")
        self.person_button.setEnabled(bool(self.people))
        self.rename_button.setVisible(self.page == "person" and bool(self.person))
        descriptions = {"pick": f"当前显示 {len(self.pos):,} / {keep:,} 项    ·    复制原片并保留 RAW 配对",
                        "top": "按 AI 评分排序，已跳过待删照片", "similar": f"{len(self.groups)} 组   ·   优选和已保留项受保护",
                        "person": "本机聚类，可能有误认", "reject": "复核当前结果，按 D 可清除标记"}
        msg = descriptions.get(self.page, "按本机分析结果筛选")
        if self.page in SMART and self.ai_running:
            msg = "分析中，结果将持续更新"
        if self.meta_running and (self.start or self.end):
            msg = "正在读取拍摄时间，结果将持续更新"
        self.context_note.setText(msg)
        self.update_current()

    def update_current(self):
        item = self.items.get(self.current)
        self.color_button.setEnabled(item is not None and item.kind == "photo")
        if not item:
            self.position.clear()
            self.asset_label.clear()
            return
        n = self.pos.get(item.id, 0) + 1
        self.position.setText(f"{n:,} / {len(self.visible[item.kind]):,}")
        meta = self.info.get(item.id, {})
        info = self.analyses.get(item.id, {})
        flag, stars = self.marks.get(item.id, (0, 0))
        parts = [meta.get("date") or item.date, meta.get("camera"), meta.get("details"), file_size(item.size)]
        if meta.get("width") and meta.get("height"):
            parts.append(f"{meta['width']} × {meta['height']}")
        title = " + ".join(p.name for p in item.files)
        mark = {1: "保留", -1: "待删", 0: ""}[flag]
        desc = "   ·   ".join(t for t in [mark, f"★ {stars}" if stars else "", *parts] if t)
        self.asset_label.setText(f"已选 {len(self.selected)} 条" if len(self.selected) > 1 else
                                 desc if self.viewing else title + "   " + desc)
        self.asset_label.setToolTip("\n".join(str(p) for p in item.files) + "\n" + desc)
        self.frame_label.setText(title)
        self.frame_label.setToolTip(str(item.files[0]))
        self.score_label.setText(f"AI   {info['score']} 分" if info else "")
        notes = "   ·   ".join(info.get("reasons", []))
        self.quality_note.setVisible(bool(notes))
        self.quality_note.setText(notes)
        self.open_asset.setText("播放 / 暂停" if self.viewing and item.kind == "video" else "网格" if self.viewing else "预览")
        self.paint_grids()


    def ensure_current(self):
        if self.current in self.pos:
            i = self.pos[self.current]
            self.grids[self.items[self.current].kind].ensure(i)
            if self.viewing:
                self.strip.ensure(i)

    def select(self, shot, modifiers=Qt.KeyboardModifier.NoModifier):
        if self.io or self.scanning or shot.id not in self.pos:
            return
        changed = self.current != shot.id
        if (not self.viewing and modifiers & Qt.KeyboardModifier.ShiftModifier
                and self.anchor in self.pos and self.items[self.anchor].kind == shot.kind):
            lo, hi = sorted((self.pos[self.anchor], self.pos[shot.id]))
            self.selected = {s.id for s in self.visible[shot.kind][lo:hi + 1]}
        elif not self.viewing and modifiers & Qt.KeyboardModifier.ControlModifier:
            if shot.id in self.selected and len(self.selected) > 1:
                self.selected.remove(shot.id)
                shot = self.items[next(iter(self.selected))]
            else:
                self.selected.add(shot.id)
            self.anchor = shot.id
        else:
            self.selected = {shot.id}
            self.anchor = shot.id
        self.current = shot.id
        if self.viewing and changed:
            self.load_current()
        self.ensure_current()
        self.update_current()

    def step(self, distance):
        if self.current in self.pos:
            lane = self.visible[self.items[self.current].kind]
            idx = min(max(0, self.pos[self.current] + distance), len(lane) - 1)
            self.select(lane[idx])

    def space(self):
        if not self.viewing:
            self.show_viewer()
        elif self.items[self.current].kind == "video":
            self.video.toggle()
        else:
            self.back()

    def show_viewer(self):
        if self.current not in self.pos or self.io or self.scanning:
            return
        self.viewing = True
        self.selected = {self.current}
        self.workspace.setCurrentIndex(2)
        self.sidebar.hide()
        self.load_current()
        self.ensure_current()
        self.update_current()
        self.setFocus()

    def cancel_image(self):
        self.large_request = None
        if self.image_task:
            self.image_task.cancel()
            self.image_task = None
        for future in self.prefetch:
            future.cancel()
        self.prefetch.clear()

    def back(self):
        self.stop_slides()
        self.end_compare()
        self.cancel_image()
        self.video.stop()
        self.photo.change(None)
        self.viewing = False
        self.sidebar.show()
        self.workspace.setCurrentIndex(1 if self.root is not None else 0)
        self.ensure_current()
        self.update_current()
        # Closing a native video surface can otherwise send the next marking key to Search.
        self.setFocus()

    def load_current(self):
        self.cancel_image()
        self.video.stop()
        item = self.items[self.current]
        self.strip.set_items(self.visible[item.kind])
        self.raw_button.setVisible(bool(item.raw))
        self.raw_button.setChecked(False)
        self.zoom_button.setVisible(item.kind == "photo")
        self.slide_button.setVisible(item.kind == "photo")
        self.compare_button.setVisible(item.kind == "photo")
        self.compare_button.setEnabled(len(self.visible["photo"]) > 1 or self.reference is not None)
        if item.kind == "video":
            self.end_compare()
            self.stop_slides()
            self.stage.setCurrentWidget(self.video)
            self.video.play(item)
        else:
            self.stage.setCurrentWidget(self.photos)
            if not self.reference:
                self.photo.set_zoom(0)
            self.photo.change(self.images.get(item), "正在读取…")
            self.load_photo()

    def zoom_toggle(self):
        if self.viewing and self.items[self.current].kind == "photo":
            self.photo.set_zoom(0 if self.photo.zoom else 1)

    def end_compare(self):
        if self.reference_task:
            self.reference_task.cancel()
        self.reference_task = self.reference = None
        self.ref_photo.change(None)
        self.ref_photo.hide()
        self.compare_button.setChecked(False)

    def compare(self):
        if self.reference:
            self.end_compare()
            return
        if (not self.viewing or self.current not in self.pos or self.items[self.current].kind != "photo"
                or len(self.visible["photo"]) < 2):
            return
        self.stop_slides()
        self.reference = self.items[self.current]
        self.compare_button.setChecked(True)
        self.ref_photo.show()
        self.ref_photo.zoom = self.photo.zoom
        self.ref_photo.offset = self.photo.offset
        self.ref_photo.change(self.photo.image)
        self.load_reference()
        self.step(1 if self.pos[self.current] + 1 < len(self.visible["photo"]) else -1)

    def load_reference(self):
        if self.reference_task:
            self.reference_task.cancel()
        item = self.reference
        side = 0 if self.ref_photo.zoom else 2560
        key = item.id, False, side
        if key in self.images.full:
            self.ref_photo.change(self.images.full[key])
            return

        def ready(image, err):
            if self.reference == item and (not self.ref_photo.zoom) == bool(side):
                self.ref_photo.change(image, "无法读取参考照片" if err else "")

        self.reference_task = self.work.submit("image", lambda: decode(item, side), ready)

    def stop_slides(self):
        self.slides.stop()
        self.slide_button.setChecked(False)
        self.slide_button.setText("幻灯播放")

    def toggle_slides(self):
        if self.slides.isActive():
            self.stop_slides()
        elif self.current in self.pos and self.visible["photo"]:
            if self.items[self.current].kind != "photo":
                self.select(self.visible["photo"][0])
            if not self.viewing:
                self.show_viewer()
            self.end_compare()
            self.slide_button.setChecked(True)
            self.slide_button.setText("暂停播放")
            self.slides.start()

    def slide_next(self):
        if not self.viewing or self.pos.get(self.current, -1) + 1 >= len(self.visible["photo"]):
            self.stop_slides()
        elif not QApplication.activeModalWidget() and not QApplication.activePopupWidget():
            self.step(1)

    def load_photo(self):
        if not self.viewing or self.current not in self.pos or self.items[self.current].kind != "photo":
            return
        self.cancel_image()
        shot = self.items[self.current]
        raw = bool(shot.raw) and self.raw_button.isChecked()
        size = 0 if self.photo.zoom else 2560
        key = shot.id, raw, size
        self.large_request = key
        generation = self.images.generation

        def ready(image, error):
            if generation != self.images.generation:
                return
            if image is not None:
                self.images.store(key, image, True)
            if self.large_request != key:
                return
            if error:
                self.photo.change(self.photo.image, "无法读取此格式，请在默认程序中打开。")
                self.notify(str(error))
                return
            self.photo.change(image)
            if not raw and size:
                self.prefetch_nearby(shot.id)

        if key in self.images.full:
            self.images.full.move_to_end(key)
            self.photo.change(self.images.full[key])
            if not raw and size:
                self.prefetch_nearby(shot.id)
        else:
            self.photo.change(self.photo.image, "读取 RAW 预览…" if raw else "正在读取…")
            self.image_task = self.work.submit("image", lambda: decode(shot, size, raw), ready)

    def prefetch_nearby(self, key):
        if key not in self.pos:
            return
        idx, lane = self.pos[key], self.visible["photo"]
        for i in (idx + 1, idx - 1):
            if i < 0 or i >= len(lane):
                continue
            shot = lane[i]
            cache_key = shot.id, False, 2560
            if cache_key not in self.images.full:
                def ready(image, error, k=cache_key, g=self.images.generation):
                    if not error and g == self.images.generation:
                        self.images.store(k, image, True)
                self.prefetch.append(self.work.submit("image", lambda s=shot: decode(s, 2560), ready))

    def mark(self, flag=None, stars=None, keys=None):
        if self.io or self.scanning:
            return
        targets = self.selected if keys is None else keys
        past, changes = {}, {}
        for key in targets:
            if key not in self.items:
                continue
            old = self.marks.get(key, (0, 0))
            pair = (old[0] if flag is None else flag, old[1] if stars is None else stars)
            if pair != old:
                past[key], changes[key] = old, pair
        current = self.current
        if changes:
            if not self.apply_marks(changes):
                return
            self.undo = (self.undo + [past])[-80:]
            self.undo_button.setEnabled(True)
        if (keys is None and flag in (-1, 1) and self.advance.isChecked()
                and len(targets) == 1 and self.current == current):
            self.step(1)

    def apply_marks(self, changes):
        try:
            self.db.save_marks([(key, mark, stars) for key, (mark, stars) in changes.items()])
        except sqlite3.Error as error:
            self.warn(f"保存标记失败，未应用修改。\n{error}")
            return False
        self.marks.update(changes)
        if self.live is not None:
            self.live.catalog.sync(changes)
        if self.page in ("neutral", "reject", "pick", "top") or self.stars.currentIndex() or self.order.currentIndex() == 2:
            self.refresh()
        else:
            self.update_labels()
        self.picks_changed.emit()
        return True

    def undo_mark(self):
        if not self.undo or self.scanning or self.io:
            return
        changes = self.undo[-1]
        if self.apply_marks(changes):
            self.undo.pop()
            self.undo_button.setEnabled(bool(self.undo))
            first = next((key for key in changes if key in self.pos), None)
            if first:
                self.select(self.items[first])

    def suggested(self):
        if self.page != "similar":
            return []
        keys = []
        for group in self.groups:
            # If a filter hides the keeper, or it's already rejected, protect the entire group.
            if group[0] not in self.pos or self.marks.get(group[0], (0, 0))[0] == -1:
                continue
            keys.extend(key for key in group[1:] if key in self.pos and self.marks.get(key, (0, 0)) == (0, 0))
        return keys

    def mark_similar(self):
        candidates = self.suggested()
        if candidates and QMessageBox.question(
                self, NAME, f"把 {len(candidates)} 张相似照片标为待删？\n每组优选、已保留、有星级和筛选之外的照片均不更改。此操作不会移动文件。",
                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.Cancel,
                QMessageBox.StandardButton.Cancel) == QMessageBox.StandardButton.Yes:
            self.mark(-1, keys=candidates)

    def keep_top(self):
        self.mark(1, keys=list(self.pos))

    def unreject(self):
        if self.page == "reject":
            self.mark(0, keys=list(self.pos))

    def review(self):
        if self.io or self.scanning:
            return
        self.back()
        self.page = "reject"
        self.reset_filters()

    def trash_dialog(self):
        if self.page != "reject" or self.io or self.scanning:
            return
        rows = [self.items[k] for k in self.pos if self.marks.get(k, (0, 0))[0] == -1]
        if not rows:
            return
        dialog = QDialog(self)
        dialog.setWindowTitle("最后确认")
        dialog.resize(640, 485)
        box = layout(dialog, margin=20, gap=12)
        files = [file for s in rows for file in s.files]
        count = sum(len(s.files) == 2 for s in rows)
        label(box, f"将 {len(rows):,} 条素材移到系统回收站？", "title")
        label(box, f"{len(files):,} 个文件   ·   {count} 对 RAW + 照片   ·   {file_size(sum(s.size for s in rows))}", "gold")
        note = label(box, "只处理下列已标记的原文件。配对文件会一起放进同一文件夹，恢复时请从回收站还原该文件夹。仅支持本机固定磁盘，无法安全回收的项目将跳过。", "sub")
        note.setWordWrap(True)
        names = QPlainTextEdit()
        names.setReadOnly(True)
        names.setPlainText("\n".join(str(path) for path in files))
        box.addWidget(names, 1)
        _, actions = row(box)
        actions.addStretch()
        cancel = button(actions, "返回复核", dialog.reject)
        cancel.setDefault(True)
        remove = button(actions, "确认移到回收站", dialog.accept, "danger")
        remove.setAutoDefault(False)
        self.confirming_delete = True
        if self.live:
            self.live.read_only.set()
        try:
            confirmed = dialog.exec() == QDialog.DialogCode.Accepted
        finally:
            self.confirming_delete = False
            if self.live:
                self.live.read_only.clear()
            dialog.deleteLater()
        if confirmed:
            # The list is frozen while the confirmation is open. Never substitute a new query.
            if all(s.id in self.items and self.marks.get(s.id, (0, 0))[0] == -1 for s in rows):
                self.process(rows)

    def copy_picks(self):
        if self.io or self.scanning or not self.root:
            return
        self.stop_slides()
        dialog = PickCopyDialog(self)
        self.picks_changed.connect(dialog.sync)
        try:
            dialog.exec()
        finally:
            self.picks_changed.disconnect(dialog.sync)
            dialog.deleteLater()

    def export_menu(self):
        menu = QMenu(self)
        choices = [("当前选择", [self.items[k] for k in self.selected if k in self.items]),
                   ("全部已保留", [s for s in self.shots if self.marks.get(s.id, (0, 0))[0] == 1]),
                   ("当前筛选结果（不含待删）", [self.items[k] for k in self.pos if self.marks.get(k, (0, 0))[0] != -1])]
        for name, rows in choices:
            option = menu.addAction(f"{name}    {len(rows):,}")
            option.setEnabled(bool(rows))
            if name == "全部已保留":
                option.triggered.connect(self.copy_picks)
            else:
                option.triggered.connect(lambda _=False, shots=rows: self.export(shots))
        menu.addSeparator()
        menu.addAction("导出联系表…    Ctrl+Shift+P", self.contact_sheet)
        menu.addAction("导入手机选片清单…", self.import_phone_list)
        lightroom = menu.addAction("复制 Lightroom 文件名列表    Ctrl+Shift+C")
        lightroom.setEnabled(bool(self.selected))
        lightroom.triggered.connect(self.copy_stems)
        xmp = menu.addAction("导出时附带 RAW 星级 XMP")
        xmp.setCheckable(True)
        xmp.setChecked(self.db.read("xmp", False))
        xmp.setToolTip("只在有星级的 RAW 副本旁新建 .xmp，遇到同名文件自动跳过")
        menu.setToolTipsVisible(True)
        xmp.toggled.connect(lambda checked: self.db.set("xmp", checked))
        menu.exec(self.export_button.mapToGlobal(QPoint(0, self.export_button.height())))

    def contact_sheet(self):
        if self.io or self.scanning or not self.shots:
            return
        try:
            import contactsheet
            from contact_ui import ContactDialog
            scopes = contactsheet.scopes(self.shots, self.visible["photo"], self.selected, self.marks)
            ratings = {k: stars for k, (_, stars) in self.marks.items()}
            dialog = ContactDialog(self, scopes, ratings)
            dialog.exec()
            dialog.deleteLater()
        except Exception as error:
            self.warn(f"无法打开联系表，{error}")

    def copy_stems(self):
        names = list(dict.fromkeys(s.name for s in self.shots if s.id in self.selected))
        if names:
            QApplication.clipboard().setText(", ".join(names))
            self.notify(f"已复制 {len(names):,} 个文件名（不含扩展名），可粘贴到 Lightroom 的文件名筛选。")

    def export(self, rows):
        directory = QFileDialog.getExistingDirectory(self, f"复制 {len(rows)} 条素材，保留配对和目录结构")
        if directory:
            self.process(rows, Path(directory))

    def process(self, rows, destination=None, *, include_xmp=None, new_folder=None):
        if self.io or self.scanning or not rows:
            return
        if not destination and (self.page != "reject" or any(self.marks.get(s.id, (0, 0))[0] != -1 for s in rows)):
            self.warn("请先标记并复核待删素材。")
            return
        sharing = self.stop_live() if not destination else None
        self.back()
        if self.ai_running and not destination:
            self.toggle_ai()
        self.io = True
        self.update_labels()
        task = "导出" if destination else "移到回收站"
        self.notify(f"正在{task}…")
        epoch, root = self.epoch, self.root
        ratings = {}
        if destination and (self.db.read("xmp", False) if include_xmp is None else include_xmp):
            ratings = {s.id: self.marks.get(s.id, (0, 0))[1] for s in rows if s.raw}

        def progress(n):
            if n % 10 == 0:
                self.work.progress.emit(epoch, f"正在{task}   {n:,} / {len(rows):,}")

        def run():
            if destination:
                target = destination
                if new_folder is not None:
                    target = engine._root(destination) / new_folder
                    target.mkdir(exist_ok=False)
                if include_xmp:
                    rated = {key for key, stars in ratings.items() if stars}
                    done, failures = engine.export(rows, root, target, progress, reserve_xmp=rated)
                else:
                    done, failures = engine.export(rows, root, target, progress)
                sidecars, warnings = write_ratings(rows, root, target, done, ratings)
                return done, failures, sidecars, warnings
            if sharing:
                sharing.wait_for_readers()
            done, failures = engine.trash(rows, root, progress)
            return done, failures, 0, []

        def ready(result, error):
            self.io = False
            if error:
                self.update_labels()
                self.warn(f"{task}失败\n{error}")
                return
            done, failures, sidecars, warnings = result
            if not destination and done:
                removed = set(done)
                self.shots = [s for s in self.shots if s.id not in removed]
                self.undo.clear()
                for key in removed:
                    for data in (self.items, self.marks, self.analyses, self.info):
                        data.pop(key, None)
                self.groups.clear()
                self.group_for.clear()
                self.people.clear()
                self.regroup()
                self.refresh()
            self.update_labels()
            summary = f"{task}完成   ·   成功 {len(done):,} 条   ·   跳过 {len(failures):,} 条"
            if ratings:
                summary += f"   ·   新建 {sidecars} 个 XMP"
            self.notify(summary)
            failures = failures + warnings
            if failures:
                self.warn(summary + "\n" + "\n".join(str(x) for x in failures[:8]))

        self.work.submit("io", run, ready)


    def person_name(self, key):
        index = self.person_index.get(key)
        if index is None:
            return "选择人物"
        return self.names.get(key) or f"人物 {index + 1}"

    def people_dialog(self):
        if not self.people:
            return
        dialog = QDialog(self)
        dialog.setWindowTitle("按人物选片")
        box = layout(dialog, margin=16)
        label(box, "按人物选片", "title")
        label(box, "以下人物由本机模型聚类，请核对相似面孔。名称只保存在这台电脑。", "sub")
        search = QLineEdit()
        search.setPlaceholderText("搜索已命名的人物")
        box.addWidget(search)
        people = list(self.people)
        rows = []
        names = {person["id"]: self.person_name(person["id"]) for person in people}
        for _ in range(min(4, math.ceil(len(people) / 4))):
            _, line = row(box)
            for _ in range(4):
                b = button(line, "", lambda: None)
                b.setFixedSize(160, 76)
                b.setIconSize(QSize(54, 54))
                b.clicked.connect(lambda _=False, btn=b: choose(btn.property("person")))
                rows.append(b)
        _, pager = row(box)
        previous = button(pager, "上一页", lambda: present(page[0] - 1))
        counter = label(pager, "", "sub", 1)
        counter.setAlignment(CENTER)
        following = button(pager, "下一页", lambda: present(page[0] + 1))
        page = [0]
        pending = {}
        timer = QTimer(dialog)

        def choose(key):
            self.person = key
            self.page = "person"
            dialog.accept()
            self.refresh()

        def thumbs():
            for btn, person in list(pending.items()):
                shot = self.items.get(person["cover"])
                if shot is None:
                    del pending[btn]
                    continue
                img = self.images.get(shot)
                if not img:
                    continue
                x, y, w, h = person["box"]
                side = max(1, int(max(w * img.width(), h * img.height()) * 1.45))
                rect = QRect(0, 0, side, side)
                rect.moveCenter(QPoint(int((x + w / 2) * img.width()), int((y + h / 2) * img.height())))
                btn.setIcon(QIcon(QPixmap.fromImage(img.copy(rect.intersected(img.rect())))))
                del pending[btn]
            if not pending:
                timer.stop()

        def present(n):
            page[0] = n
            pending.clear()
            text = search.text().strip().casefold()
            matches = [p for p in people if not text or text in names[p["id"]].casefold()]
            for index, btn in enumerate(rows):
                i = n * len(rows) + index
                btn.setIcon(QIcon())
                btn.setEnabled(i < len(matches))
                btn.setStyleSheet("" if i < len(matches) else "background:transparent; border-color:transparent;")
                if i >= len(matches):
                    btn.setText("")
                    continue
                p = matches[i]
                btn.setProperty("person", p["id"])
                btn.setToolTip(names[p["id"]])
                btn.setText(f"  {names[p['id']][:6]}\n{len(p['members'])} 张")
                pending[btn] = p
            previous.setEnabled(n > 0)
            following.setEnabled((n+1) * len(rows) < len(matches))
            counter.setText(f"{n+1} / {max(1, math.ceil(len(matches) / len(rows)))}")
            timer.start(120)
            thumbs()

        search.textChanged.connect(lambda _: present(0))
        timer.timeout.connect(thumbs)
        present(0)
        dialog.exec()
        timer.stop()
        dialog.deleteLater()

    def rename_person(self):
        if self.person:
            name, accepted = QInputDialog.getText(self, "命名人物", "人物名称（留空恢复默认）", text=self.names.get(self.person, ""))
            if accepted:
                self.names[self.person] = name.strip()[:18]
                self.db.set("names", self.names)
                self.update_labels()

    def context_menu(self, item, point):
        menu = QMenu(self)
        menu.addAction("预览", self.show_viewer)
        if item.kind == "photo":
            menu.addAction("调色   E", self.color_lab)
        menu.addAction("保留   A", lambda: self.mark(1))
        menu.addAction("标记待删   S", lambda: self.mark(-1))
        menu.addAction("清除标记   D", lambda: self.mark(0))
        ratings = menu.addMenu("设置星级")
        for score in range(6):
            ratings.addAction("★" * score or "清除星级", lambda _=False, s=score: self.mark(stars=s))
        menu.addSeparator()
        menu.addAction("打开所在文件夹", lambda: QDesktopServices.openUrl(QUrl.fromLocalFile(str(item.files[0].parent))))
        menu.addAction("复制 Lightroom 文件名列表", self.copy_stems)
        menu.addAction("复制所选文件名", lambda: QApplication.clipboard().setText(
            "\n".join(file.name for s in self.shots if s.id in self.selected for file in s.files)))
        menu.exec(point)

    def start_live(self, host, prefix, *, port=49383, lifetime=1800):
        from live_session import LiveSession
        if self.live or self.io or self.scanning or self.confirming_delete or not self.root or not self.shots:
            raise ValueError("请先打开一个有素材的文件夹，等待扫描完成后再共享")
        session = LiveSession(host, prefix, self.root, self.shots, self.marks, self.live_command.emit,
                              port=port, lifetime=lifetime)
        self.live = session
        self.live_note.setText(f"{len(self.shots):,} 项素材    ·    双向同步标记和星级，删除仍需在电脑确认")
        self.live_bar.show()
        self.live_timer.start()
        self._live_tick()
        return session

    def _live_tick(self):
        if self.live is None:
            return
        if not self.live.active:
            self.stop_live()
            self.notify("手机共享已结束，原二维码已失效。")
            return
        remaining = math.ceil(self.live.remaining)
        self.live_clock.setText(f"剩余 {remaining//60:02d}:{remaining%60:02d}")

    def stop_live(self):
        session, self.live = self.live, None
        if session is not None:
            self.live_timer.stop()
            session.close()
            self.live_bar.hide()
            self.notify("已停止共享，原二维码已失效。")
        return session

    def _live_edit(self, request):
        # All comparisons, persistence, undo and UI invalidation happen on this one Qt thread.
        if (self.live is not request.session or self.scanning or self.io
                or self.confirming_delete or not request.pending):
            request.finish()
            return
        shot = self.live.catalog.shots[request.index]
        if self.items.get(shot.id) != shot:
            request.finish(missing=True)
            return
        try:
            self.live.verify(shot)
        except (OSError, ValueError):
            request.finish(missing=True)
            return
        current = self.marks.get(shot.id, (0, 0))
        actual = current[request.field]
        if actual == request.value:
            request.finish(current)
        elif actual != request.expected:
            request.finish(stale=True)
        elif request.pending:
            if request.field == 0:
                self.mark(flag=request.value, keys=[shot.id])
            else:
                self.mark(stars=request.value, keys=[shot.id])
            updated = self.marks.get(shot.id, (0, 0))
            if updated[request.field] == request.value:
                flag = {-1: "待删除", 0: "未标记", 1: "保留"}[updated[0]]
                self.notify(f"手机选片  ·  {shot.files[0].name}    {flag}    ★ {updated[1]}")
            request.finish(updated if updated[request.field] == request.value else None)

    def phone(self, parent=None):
        from phone_ui import PhoneDialog
        dialog = PhoneDialog(parent or self, can_import=bool(self.shots), desktop=self)
        try:
            result = dialog.exec()
        finally:
            dialog.detach()
            dialog.deleteLater()
        if self.live and parent is not None:
            parent.accept()
        if result == PhoneDialog.IMPORT:
            if parent is not None:
                parent.accept()
            self.import_phone_list()

    def import_phone_list(self):
        if self.io or self.scanning or not self.shots:
            return
        path, _ = QFileDialog.getOpenFileName(self, "导入手机选片清单", "", "拾光选片清单 (*.txt *.tsv)")
        if not path:
            return
        import phone_import
        self.stop_slides()
        self.io = True
        self.update_labels()
        self.notify("正在核对清单中的文件名和字节数…")
        shots, marks = tuple(self.shots), self.marks.copy()

        def ready(report, error):
            self.io = False
            self.update_labels()
            if error:
                self.warn(f"无法导入手机选片清单\n{error}")
            elif self.confirm_phone_list(report):
                self.commit_phone_list(report)
            else:
                self.notify("未更改本机标记")

        self.work.submit("io", lambda: phone_import.prepare(path, shots, marks), ready)

    def confirm_phone_list(self, report):
        dialog = QDialog(self)
        dialog.setWindowTitle("导入手机选片清单")
        dialog.resize(540, 432)
        box = layout(dialog, margin=18, gap=10)
        label(box, f"将更新 {len(report.changes):,} 项素材", "title")
        label(box, f"新增保留 {report.picked:,} 项    ·    提高星级 {report.raised:,} 项", "gold")
        label(box, f"共 {report.rows:,} 行    ·    无匹配 {report.missing:,}    ·    重名冲突 {report.ambiguous:,}"
              f"    ·    忽略 {report.ignored:,}", "sub")
        label(box, f"已跳过本机待删 {report.protected:,} 项，另有 {report.unchanged:,} 项无需修改。", "sub")
        note = label(box, "仅匹配文件名和字节数一致的素材。配对合并为一项，忽略手机待复核标记。"
                          "不会降低星级或更改原片，可按 Ctrl+Z 整批撤销。", "sub")
        note.setWordWrap(True)
        preview = QPlainTextEdit()
        preview.setReadOnly(True)
        lines = []
        for key, (flag, stars) in report.changes.items():
            if len(lines) == 200:
                lines.append(f"另有 {len(report.changes)-200:,} 项…")
                break
            item = self.items[key]
            name = " + ".join(p.name for p in item.files)
            lines.append(f"{'保留' if flag else '未标记'}    ★ {stars}     {name}")
        preview.setPlainText("\n".join(lines) or "没有需要更改的标记")
        box.addWidget(preview, 1)
        _, actions = row(box)
        actions.addStretch()
        button(actions, "取消", dialog.reject).setDefault(True)
        apply = button(actions, f"应用 {len(report.changes):,} 项", dialog.accept, "primary")
        apply.setAutoDefault(False)
        apply.setEnabled(bool(report.changes))
        confirmed = dialog.exec() == QDialog.DialogCode.Accepted
        dialog.deleteLater()
        return confirmed

    def commit_phone_list(self, report):
        if not report.changes or self.io or self.scanning:
            return
        if any(key not in self.items or self.marks.get(key, (0, 0)) != old for key, old in report.before.items()):
            self.warn("本机标记已变化，请重新导入清单。")
            return
        if self.apply_marks(report.changes):
            self.undo = (self.undo + [report.before])[-80:]
            self.undo_button.setEnabled(True)
            self.setFocus()
            self.notify(f"已导入 {len(report.changes):,} 项手机标记    ·    Ctrl+Z 整批撤销")

    def settings(self):
        dialog = QDialog(self)
        dialog.setWindowTitle("本机设置")
        box = layout(dialog, margin=20)
        label(box, "本机数据", "title")
        label(box, "标记、星级、人脸特征和缓存只保存在本机。", "sub")
        path = label(box, str(HOME), "sub")
        path.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)

        def clear_thumbs():
            self.images.reset()
            engine.clear_cache()
            self.paint_grids()
            self.notify("已清理本机缩略图。")
            dialog.accept()

        def clear_ai():
            if QMessageBox.question(dialog, NAME, "清除所有目录的 AI 分析、面部特征和人物命名？\n原片、保留标记和星级不受影响。",
                                    QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.Cancel,
                                    QMessageBox.StandardButton.Cancel) != QMessageBox.StandardButton.Yes:
                return
            self.group_token += 1
            self.ai_token += 1
            self.ai_running = self.grouping = False
            self.results["analysis_v1"].clear()
            self.analyses.clear()
            self.names.clear()
            with self.db.db:
                self.db.db.execute("DELETE FROM analysis_v1")
            self.db.set("names", {})
            self.set_groups([], [])
            dialog.accept()
            self.shelf("all")
            self.notify("本机 AI 记录已清除。")

        def clear_history():
            self.db.set("recent", [])
            self.recent.setEnabled(False)
            dialog.accept()
            self.notify("最近打开记录已清空。")

        button(box, "手机选片  ·  局域网扫码入口", lambda: self.phone(dialog))
        button(box, "清理缩略图缓存", clear_thumbs)
        button(box, "清空最近打开记录", clear_history)
        button(box, "清除全部 AI 记录", clear_ai, "bad")
        button(box, "完成", dialog.accept)
        dialog.exec()

    def preset_scopes(self):
        selected = [s for s in self.shots if s.kind == "photo" and s.id in self.selected
                    and self.marks.get(s.id, (0, 0))[0] != -1]
        picks = [s for s in self.shots if s.kind == "photo" and self.marks.get(s.id, (0, 0))[0] == 1]
        return [("当前选择", selected), ("全部已保留", picks)]

    def preset_export(self):
        if self.io or self.scanning:
            return
        try:
            import presets
            from preset_ui import PresetDialog
            dialog = PresetDialog(self, presets.Library(), scopes=self.preset_scopes(), preferences=self.db)
            dialog.exec()
            dialog.deleteLater()
        except Exception as exc:
            self.warn(f"无法打开预设库，{exc}")

    def color_lab(self):
        shot = self.items.get(self.current)
        if not shot or shot.kind != "photo" or self.io or self.scanning:
            return
        selected = [s for s in self.visible["photo"] if s.id in self.selected] or [shot]
        try:
            import colorlab
            dialog = colorlab.ColorLab(self, shot, selected, self.analyses.get(shot.id))
            dialog.exec()
            dialog.deleteLater()
        except Exception as error:
            self.warn(f"无法打开调色面板，{error}")

    def help(self):
        dialog = QDialog(self)
        dialog.setWindowTitle("快捷键")
        box = layout(dialog, margin=20, gap=9)
        label(box, "快速选片", "title")
        keys = [("Ctrl + O / F5", "打开文件夹 / 重新扫描"),
                ("←   →", "在当前栏切换照片或视频"), ("Tab", "切换照片和视频栏"),
                ("空格 / Enter", "网格与预览切换，视频空格播放或暂停"),
                ("双击 / 滚轮", "原始尺寸 / 缩放，按住左键拖动"),
                ("A / S / D", "保留 / 标记待删 / 清除标记"),
                ("1 – 5 / 0", "星级 / 清除星级"), ("Ctrl + Z", "撤销标记或星级"), ("E", "打开照片调色面板"),
                ("Shift / Ctrl + 单击", "连续选择 / 逐个选择"), ("Ctrl + A", "选择当前筛选结果"),
                ("Ctrl + Shift + C", "复制 Lightroom 文件名列表"),
                ("Ctrl + Shift + E", "预设出片 · 在调色窗口按 Ctrl + S 保存预设"),
                ("Ctrl + Shift + P", "导出 A4 照片联系表"),
                ("C / Z", "并排对比 / 原始尺寸"), ("Shift + S / M", "幻灯播放 / 视频静音"),
                ("F 或 F11 / Esc", "切换全屏 / 返回网格")]
        for key, description in keys:
            _, line = row(box)
            label(line, key, "gold").setFixedWidth(152)
            label(line, description)
        label(box, "只有进入「待删除」并再次确认，原文件才会移到系统回收站。", "sub")
        button(box, "知道了", dialog.accept, "primary")
        dialog.exec()

    def toggle_fullscreen(self):
        if self.isFullScreen():
            self.showNormal()
        else:
            self.showFullScreen()

    def eventFilter(self, target, event):
        if (event.type() != QEvent.Type.KeyPress or QApplication.activeModalWidget() is not None
                or QApplication.activePopupWidget() is not None or self.scanning or self.io):
            return False
        focus = QApplication.focusWidget()
        key, modifiers = event.key(), event.modifiers()
        if isinstance(focus, (QLineEdit, QAbstractSpinBox, QPlainTextEdit)):
            if key in (Qt.Key.Key_Escape, Qt.Key.Key_Return, Qt.Key.Key_Enter):
                self.setFocus()
                return True
            return False
        if modifiers & Qt.KeyboardModifier.ControlModifier:
            if key == Qt.Key.Key_O:
                self.choose()
            elif key == Qt.Key.Key_Z:
                self.undo_mark()
            elif key == Qt.Key.Key_C and modifiers & Qt.KeyboardModifier.ShiftModifier:
                self.copy_stems()
            elif key == Qt.Key.Key_E and modifiers & Qt.KeyboardModifier.ShiftModifier:
                self.preset_export()
            elif key == Qt.Key.Key_P and modifiers & Qt.KeyboardModifier.ShiftModifier:
                self.contact_sheet()
            elif key == Qt.Key.Key_A and not self.viewing:
                self.selected = set(self.pos)
                self.update_current()
            else:
                return False
            return True
        if modifiers & (Qt.KeyboardModifier.AltModifier | Qt.KeyboardModifier.MetaModifier):
            return False
        if key == Qt.Key.Key_F1:
            self.help()
        elif key == Qt.Key.Key_F5:
            self.reload()
        elif key in (Qt.Key.Key_F11, Qt.Key.Key_F):
            self.toggle_fullscreen()
        elif key == Qt.Key.Key_Escape:
            if self.viewing:
                self.back()
            elif self.isFullScreen():
                self.showNormal()
            elif self.current:
                self.select(self.items[self.current])
        elif not self.current:
            return False
        elif key == Qt.Key.Key_C and not event.isAutoRepeat():
            self.compare()
        elif key == Qt.Key.Key_Z and not event.isAutoRepeat():
            self.zoom_toggle()
        elif key in FLAG_KEYS:
            if event.isAutoRepeat():
                return True
            if key == Qt.Key.Key_S and modifiers & Qt.KeyboardModifier.ShiftModifier:
                self.toggle_slides()
            else:
                self.mark(FLAG_KEYS[key])
        elif key == Qt.Key.Key_M and not event.isAutoRepeat():
            self.video.mute.click()
        elif key == Qt.Key.Key_E and not event.isAutoRepeat():
            self.color_lab()
        elif key in (Qt.Key.Key_Right, Qt.Key.Key_Left):
            self.step(1 if key == Qt.Key.Key_Right else -1)
        elif key in (Qt.Key.Key_Down, Qt.Key.Key_Up):
            cols = self.grids[self.items[self.current].kind].columns
            self.step(cols if key == Qt.Key.Key_Down else -cols)
        elif key == Qt.Key.Key_Tab:
            other = self.visible["video" if self.items[self.current].kind == "photo" else "photo"]
            if other:
                self.select(other[0])
        elif key == Qt.Key.Key_Space and not event.isAutoRepeat():
            self.space()
        elif key in (Qt.Key.Key_Return, Qt.Key.Key_Enter):
            self.back() if self.viewing else self.show_viewer()
        elif Qt.Key.Key_0 <= key <= Qt.Key.Key_5:
            self.mark(stars=key - Qt.Key.Key_0)
        else:
            return False
        return True

    def closeEvent(self, event):
        if self.io:
            self.notify("请等待文件操作完成后再关闭。")
            event.ignore()
            return
        self.stop_live()
        QApplication.instance().removeEventFilter(self)
        self.stop.set()
        self.tick.stop()
        self.search_timer.stop()
        self.video.stop()
        self.stop_slides()
        self.end_compare()
        self.cancel_image()
        self.viewing = False
        self.flush()
        self.work.close()
        for key, value in (("limit", self.limit.value()), ("tile", self.tile_size), ("diverse", self.diverse.isChecked())):
            self.db.set(key, value)
        self.db.db.close()
        event.accept()


def smoke(app, window):
    """Exercise the real packaged UI, decoder, model files and persistence in a disposable profile."""
    import cv2
    import numpy as np
    from PIL import Image

    base = HOME.parent
    folder = base / "相机原片"
    folder.mkdir()
    dst = base / "导出"
    dst.mkdir()
    pixels = np.random.default_rng(7).integers(0, 255, (240, 360, 3), dtype=np.uint8)
    for n in (10, 2):
        exif = Image.Exif()
        exif[36867] = "2025:05:01 12:30:00"
        Image.fromarray(pixels).save(folder / f"DSC_{n}.JPG", exif=exif)
    (folder / "DSC_2.NEF").write_bytes(b"synthetic pairing test; preview must read the JPEG")
    movie = cv2.VideoWriter(str(folder / "clip.avi"), cv2.VideoWriter_fourcc(*"MJPG"), 12, (360, 240))
    if not movie.isOpened():
        raise RuntimeError("OpenCV test video writer unavailable")
    for _ in range(12):
        movie.write(pixels)
    movie.release()

    def check(condition, text):
        if not condition:
            raise RuntimeError(text)

    def wait(condition, task):
        limit = time.monotonic() + 95
        while not condition():
            app.processEvents()
            time.sleep(.01)
            if window.errors or time.monotonic() > limit:
                raise RuntimeError(f"{task}: {window.errors!r} {window.status.text()}")
        app.processEvents()

    window.show()
    window.open(folder)
    wait(lambda: not window.scanning and not window.meta_running, "scan")
    photos, videos = window.visible["photo"], window.visible["video"]
    check([s.name for s in photos] == ["DSC_2", "DSC_10"] and len(videos) == 1, "natural sort and two panes")
    pair = photos[0]
    check(len(pair.files) == 2 and pair.raw is not None, "RAW + JPEG")
    wait(lambda: all(s.id in window.images.thumbs for s in photos+videos), "visible previews")
    window.show_viewer()
    wait(lambda: window.photo.image is not None and not window.photo.message, "large preview")
    window.compare()
    wait(lambda: window.ref_photo.image is not None, "reference frame")
    check(window.current == photos[1].id and window.reference.id == pair.id, "compare")
    window.end_compare()
    window.step(-1)
    window.step(1)
    check(window.current == photos[1].id, "next")
    window.step(-1)
    window.mark(-1)
    window.review()
    check(not window.preset_scopes()[0][1], "rejects excluded from preset batch")
    check(list(window.pos) == [pair.id] and all(p.exists() for p in pair.files), "review must not change files")
    window.undo_mark()
    check(not window.pos, "undo")
    window.shelf("all")
    window.mark(stars=4)
    window.start_batch(True)
    wait(lambda: not window.ai_running and not window.grouping, "local inference")
    check(len(window.analyses) == 2, f"inference failed: {window.status.text()}")
    import colorlab
    presets = colorlab.looks()
    guide = colorlab.guide(Image.fromarray(pixels), window.analyses[pair.id], presets)
    check(len(guide.ids) == 3 and len(guide.histogram) == 64, "color guidance")
    import frames
    framed = frames.render(Image.fromarray(pixels), "signature", pair, window.info[pair.id],
                           fields={"caption": "拾光", "location": "上海", "author": "Test"})
    check(framed.height > 240 and framed.width == 360, "frame compositor")
    check(colorlab.render(Image.fromarray(pixels), guide.suggestion).size == (360, 240), "color preview")
    import presets as preset_io
    from preset_ui import PresetDialog
    library = preset_io.Library()
    check(library.path.parent == HOME and not library.items(), "isolated preset library")
    options = {**dict.fromkeys(preset_io.FLAGS, True), "location": "上海", "author": "Test", "caption": "拾光"}
    named = preset_io.create("电影", presets[1]["params"], .77, "signature", options, 1080, 88)
    saved, = library.add([named])
    share = base / "preset.json"
    preset_io.write(share, [saved])
    copy, = library.add(preset_io.read(share))
    check(copy["id"] != saved["id"] and copy["name"] == "电影 (2)" and not copy["fields"]["author"]
          and saved["fields"]["author"] == "Test", "private preset transfer")
    dialog = PresetDialog(window, library, current=saved, scopes=window.preset_scopes(), preferences=window.db)
    check(dialog.chosen() == saved, "preset picker")
    jobs = base / "成片"
    jobs.mkdir()
    dialog.start_export(photos, jobs)
    wait(lambda: dialog.worker is None, "preset export")
    check(len(list(jobs.glob("*.jpg"))) == 2 and all(file.exists() for file in pair.files), "preset JPEG batch")
    dialog.close()
    dialog.deleteLater()
    import contactsheet
    from contact_ui import ContactDialog
    scopes = contactsheet.scopes(window.shots, photos, {s.id for s in photos + videos}, window.marks)
    proof = ContactDialog(window, scopes, {pair.id: 4})
    check(proof.shots == photos and proof.pages == 1, "photo-only contact sheet scope")
    wait(lambda: not proof.sample.pixmap().isNull(), "sheet preview")
    proof.start(jobs)
    wait(lambda: not proof.running, "sheet export")
    check(not proof.errors, f"contact sheet: {proof.errors}")
    with Image.open(jobs / "LumaCull-Contact-001.jpg") as jpeg:
        check(jpeg.size == contactsheet.A4 and jpeg.info.get("dpi") == (300, 300), "A4 print size")
    proof.close()
    proof.deleteLater()
    # Exercise the packaged QR encoder and web bundle without opening any LAN address.
    from http.client import HTTPConnection
    import phone_session
    local = phone_session.Session("127.0.0.1", 8, port=0)
    client = HTTPConnection(local.host, local.port, timeout=4)
    try:
        with phone_session.qr_code(local.url) as code:
            check(code.width == code.height and code.width >= 200, "offline phone QR")
        client.request("GET", local.prefix)
        page = client.getresponse()
        check(page.status == 200 and b"app.js" in page.read(), "bundled phone web app")
    finally:
        client.close()
        local.close()
    check(local.closed.is_set(), "phone entry closed")
    live = window.start_live("127.0.0.1", 8, port=0)
    pair_id = window.shots.index(pair)
    movie_id = window.shots.index(videos[0])

    def shared_request(method, route, headers=None):
        http = HTTPConnection(live.host, live.port, timeout=10)
        try:
            http.request(method, live.prefix + route, headers=headers or {})
            response = http.getresponse()
            return response.status, response.read()
        finally:
            http.close()

    def check_shared_library():
        check(b"live.js" in shared_request("GET", "")[1], "packaged shared library resources")
        inventory = json.loads(shared_request("GET", "catalog")[1])
        check(inventory["items"][pair_id]["paired"], "shared catalog")
        check(shared_request("GET", f"thumb/{pair_id}")[1].startswith(b"\xff\xd8"), "shared JPEG")
        status, chunk = shared_request("GET", f"video/{movie_id}", {"Range": "bytes=0-1"})
        check(status == 206 and len(chunk) == 2, "shared media range")
        status, result = shared_request("POST", f"mark/{pair_id}/flag/none/pick",
                                        {"X-LumaCull": "1", "Origin": f"http://{live.authority}"})
        check(status == 200 and json.loads(result)["stars"] == 4, "shared edit")

    try:
        with ThreadPoolExecutor(1) as network:
            probe = network.submit(check_shared_library)
            wait(probe.done, "live share")
            probe.result()
        check(window.marks[pair.id] == (1, 4), "remote mark applied")
        window.undo_mark()
        check(window.marks[pair.id] == (0, 4), "remote mark undo")
    finally:
        window.stop_live()
    check(not live.active and not window.live, "live share closed")
    import phone_import
    manifest = base / "LumaCull-list.txt"
    lines = [phone_import.HEADER]
    for source in pair.files:
        lines.append(f"DCIM/{source.name}\t保留\t5\t照片\t{source.stat().st_size}")
    other = photos[1].files[0]
    lines.append(f"{other.name}\t未标记\t3\t照片\t{other.stat().st_size}")
    manifest.write_text("\n".join(lines), encoding="utf-8-sig")
    plan = phone_import.prepare(manifest, window.shots, window.marks)
    check(len(plan.changes) == 2 and plan.picked == 1 and plan.raised == 2, "manifest pairing")
    window.commit_phone_list(plan)
    check(window.marks[pair.id] == (1, 5) and window.marks[photos[1].id] == (0, 3), "phone marks")
    window.undo_mark()
    check(window.marks[pair.id] == (0, 4) and window.marks[photos[1].id] == (0, 0), "undo phone batch")
    window.shelf("top")
    window.limit.setValue(1)
    check(len(window.pos) == 1, "top N")
    window.shelf("similar")
    check(len(window.groups) == 1, "duplicate grouping")
    check(pair.id not in window.suggested(), "star protection")
    window.db.set("xmp", True)
    window.process([pair], dst)
    wait(lambda: not window.io, "export")
    check(all((dst / f.name).exists() for f in pair.files), "paired export")
    sidecar = dst / "DSC_2.xmp"
    check('xmp:Rating="4"' in sidecar.read_text(encoding="utf-8"), "XMP rating")
    check(not (folder / sidecar.name).exists(), "no original sidecars")
    count, issues = write_ratings([pair], folder, dst, [pair.id], {pair.id: 1})
    check(count == 0 and bool(issues) and 'xmp:Rating="4"' in sidecar.read_text(encoding="utf-8"), "XMP collision")
    window.open(folder)
    wait(lambda: not window.scanning and not window.grouping, "reopen")
    check(window.marks.get(pair.id) == (0, 4) and len(window.analyses) == 2, "persistent ratings and AI")
    if os.name == "nt" and os.getenv("LUMACULL_TEST_RECYCLE") == "1":
        # Exercise the frozen COM dependencies and worker on the disposable pair only.
        check(folder.parent == Path(_test_root.name), "isolated smoke profile")
        window.mark(-1, keys=[pair.id])
        window.review()
        check(list(window.pos) == [pair.id], "exact trash review")
        window.process([pair])
        wait(lambda: not window.io and not window.grouping, "Windows recycle")
        check(pair.id not in window.items and not any(p.exists() for p in pair.files), "paired recycle")
        check((folder / "DSC_10.JPG").exists() and sidecar.exists(), "exclude unrelated files")
    check(not window.errors, str(window.errors))
    return 0


def main():
    app = QApplication([sys.argv[0]])
    app.setApplicationName(NAME)
    app.setStyle("Fusion")
    font = QFont("Microsoft YaHei UI" if sys.platform == "win32" else "PingFang SC")
    font.setPixelSize(13)
    app.setFont(font)
    palette = app.palette()
    for key, color in {"Window": "#191a1d", "WindowText": "#e5e5e7", "Text": "#e5e5e7",
                       "Base": "#191a1d", "AlternateBase": "#24252a", "Button": "#34353a",
                       "ButtonText": "#e5e5e7", "Highlight": "#77562d", "HighlightedText": "#ffe4bd",
                       "PlaceholderText": "#90949c"}.items():
        palette.setColor(getattr(QPalette.ColorRole, key), QColor(color))
    app.setPalette(palette)
    app.setStyleSheet(STYLE)
    if ICON.exists():
        app.setWindowIcon(QIcon(str(ICON)))
    try:
        window = Window()
        app.aboutToQuit.connect(window.stop_live)
    except Exception as exc:
        if _SMOKE:
            raise
        QMessageBox.critical(None, NAME, f"无法初始化本机资料库。\n{exc}")
        return 1
    if _SMOKE:
        try:
            sys.excepthook = lambda *error: window.errors.append("".join(traceback.format_exception(*error)))
            return smoke(app, window)
        except Exception:
            if sys.stderr is not None:
                traceback.print_exc()
            if os.getenv("LUMACULL_SMOKE_LOG"):
                Path(os.environ["LUMACULL_SMOKE_LOG"]).write_text(traceback.format_exc(), encoding="utf-8")
            return 1
        finally:
            window.close()
            for pool in window.work.pools.values():
                pool.shutdown(wait=True, cancel_futures=True)
            engine.clear_cache()
            _test_root.cleanup()
    window.show()
    if len(sys.argv) > 1 and Path(sys.argv[1]).is_dir():
        window.open(Path(sys.argv[1]))
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())

