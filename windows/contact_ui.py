"""Preview and export proof sheets without blocking the main culling window."""
from __future__ import annotations

import math
from pathlib import Path
from threading import Event

from PySide6.QtCore import Qt, QTimer, QUrl, Slot
from PySide6.QtGui import QDesktopServices, QPixmap
from PySide6.QtWidgets import (
    QComboBox, QDialog, QFileDialog, QLabel, QPlainTextEdit, QProgressBar, QRadioButton, QWidget,
)

import contactsheet
from colorlab import _STYLE, _Worker, _box, _button, _image, _label, _row


class ContactDialog(QDialog):
    def __init__(self, parent, scopes, ratings):
        super().__init__(parent)
        self.setWindowTitle("拾光  ·  导出联系表")
        self.setStyleSheet(_STYLE)
        self.scopes = scopes
        self.ratings = ratings
        self.page = 1
        self.version = 0
        self.running = False
        self.errors = []
        self.preview_stop = Event()
        self.worker = _Worker()
        self.worker.ready.connect(self._receive, Qt.ConnectionType.QueuedConnection)
        self.worker.progress.connect(self._progress, Qt.ConnectionType.QueuedConnection)
        self.timer = QTimer(self)
        self.timer.setSingleShot(True)
        self.timer.timeout.connect(self._preview)

        root = _box(self, margin=18, gap=12)
        self.panel = QWidget()
        root.addWidget(self.panel)
        content = _box(self.panel, horizontal=True, gap=22)
        left = _box(gap=8)
        content.addLayout(left)
        self.sample = QLabel()
        self.sample.setFixedSize(304, 430)
        self.sample.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.sample.setStyleSheet("background:#121316; color:#9b9da5;")
        left.addWidget(self.sample)
        pager = _row(left)
        self.previous = _button(pager, "上一页", lambda: self._turn(-1), "small")
        self.number = _label(pager, "", "muted", fill=True)
        self.number.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.next = _button(pager, "下一页", lambda: self._turn(1), "small")

        config = QWidget()
        config.setFixedWidth(244)
        content.addWidget(config)
        right = _box(config, gap=12)
        _label(right, "导出联系表", "title")
        _label(right, "A4  竖版    ·    JPEG    ·    300 dpi", "muted")
        _label(right, "", "rule").setFixedHeight(1)
        _label(right, "照片范围", "gold")
        self.radios = []
        for name, shots in scopes:
            button = QRadioButton(f"{name}     {len(shots):,} 张")
            button.setEnabled(bool(shots))
            right.addWidget(button)
            self.radios.append(button)
        selected = next((b for b in self.radios if b.isEnabled()), None)
        if selected:
            selected.setChecked(True)
        for radio in self.radios:
            radio.clicked.connect(self._reset)
        _label(right, "跳过视频和待删照片，RAW + JPEG 配对只算一张。", "muted", wrap=True)
        _label(right, "", "rule").setFixedHeight(1)
        _label(right, "页面布局", "gold")
        self.layout_menu = QComboBox()
        self.layout_menu.setAccessibleName("联系表页面布局")
        for count, (cols, rows) in contactsheet.LAYOUTS.items():
            self.layout_menu.addItem(f"{cols} × {rows}      每页 {count} 张", count)
        self.layout_menu.currentIndexChanged.connect(self._reset)
        right.addWidget(self.layout_menu)
        self.total = _label(right, "", "lesson")
        right.addStretch()
        _label(right, "照片保留原始比例，附文件名和星级。每页另存为一张 JPEG，重名自动编号。", "muted", wrap=True)

        self.progress = QProgressBar()
        self.progress.hide()
        root.addWidget(self.progress)
        footer = _row(root)
        self.exit = _button(footer, "关闭", self.reject, "flat")
        self.status = _label(footer, "", "muted", fill=True)
        self.details = _button(footer, "查看问题", self._details, "bad")
        self.details.hide()
        self.reveal = _button(footer, "打开目录", lambda: QDesktopServices.openUrl(
            QUrl.fromLocalFile(str(self.folder))), "flat")
        self.reveal.hide()
        self.stop = _button(footer, "停止导出", self._stop, "bad")
        self.stop.hide()
        self.go = _button(footer, "导出联系表…", self._choose, "primary")
        self._reset()

    def _reset(self):
        self.page = 1
        self.shots = next((shots for btn, (_, shots) in zip(self.radios, self.scopes) if btn.isChecked()), [])
        self.capacity = self.layout_menu.currentData()
        self.pages = math.ceil(len(self.shots) / self.capacity)
        self.total.setText(f"{len(self.shots):,} 张照片    ·    共 {self.pages:,} 页")
        self.go.setEnabled(bool(self.shots))
        self.status.clear()
        self.reveal.hide()
        self.details.hide()
        self._turn(0)

    def _turn(self, delta):
        self.preview_stop.set()
        self.timer.stop()
        self.version += 1
        self.page = max(1, min(self.pages, self.page + delta))
        self.number.setText(f"{self.page if self.pages else 0} / {self.pages}")
        self.previous.setEnabled(self.page > 1)
        self.next.setEnabled(self.page < self.pages)
        self.sample.setText("正在排版…" if self.pages else "没有可导出的照片")
        if self.pages:
            self.timer.start(75)

    def _preview(self):
        self.preview_stop = cancel = Event()
        shots, ratings, page, capacity = self.shots, self.ratings, self.page, self.capacity

        def compose():
            if cancel.is_set():
                return None
            image, issues = contactsheet.render(shots, ratings, page, capacity, preview=True, stop=cancel)
            if image is not None:
                with image:
                    return _image(image), len(issues)

        self.worker.submit("preview", compose, self.version)

    def _choose(self):
        path = QFileDialog.getExistingDirectory(self, f"选择联系表目录 · {self.pages} 页")
        if path:
            self.start(Path(path))

    def start(self, folder):
        if self.running or not self.shots:
            return
        self.running = True
        self.folder = folder
        self.panel.setEnabled(False)
        self.progress.show()
        self.exit.hide()
        self.go.hide()
        self.details.hide()
        self.reveal.hide()
        self.stop.show()
        self.stop.setEnabled(True)
        self.worker.stop.clear()
        self._progress(0, len(self.shots))
        shots, ratings, capacity, worker = self.shots, self.ratings, self.capacity, self.worker
        self.worker.submit("export", lambda: contactsheet.export(shots, ratings, folder, capacity,
                                                                  stop=worker.stop, progress=worker.progress.emit))

    def _stop(self):
        self.worker.stop.set()
        self.stop.setEnabled(False)
        self.status.setText("正在停止，保留已保存的页面…")

    @Slot(int, int)
    def _progress(self, done, total):
        if not self.worker.stop.is_set():
            self.progress.setRange(0, total)
            self.progress.setValue(done)
            self.status.setText(f"排版中    {done:,} / {total:,} 张")

    @Slot(str, int, object, object)
    def _receive(self, key, version, result, error):
        if self.worker.closed.is_set():
            return
        if key == "preview":
            if version != self.version:
                return
            if result:
                thumb, issues = result
                self.sample.setPixmap(QPixmap.fromImage(thumb).scaled(
                    self.sample.size(), Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation))
                if issues:
                    self.number.setText(f"{self.page} / {self.pages}   ·   {issues} 张无法读取")
            elif error:
                self.sample.setText("此页无法预览")
                self.sample.setToolTip(error)
            return
        self.running = False
        self.panel.setEnabled(True)
        self.progress.hide()
        self.exit.show()
        self.go.show()
        self.stop.hide()
        self.errors = [error] if error else result.errors
        summary = "导出失败"
        if result:
            self.reveal.setVisible(bool(result.pages))
            summary = ("已停止  ·  " if result.stopped else "") + f"已保存 {len(result.pages)} 页，{result.printed} 张"
        if self.errors:
            summary += f"  ·  {len(self.errors)} 个问题"
        self.status.setText(summary)
        self.status.setToolTip(summary + "\n" + str(self.folder))
        self.details.setVisible(bool(self.errors))

    def _details(self):
        dlg = QDialog(self)
        dlg.setWindowTitle("导出联系表  ·  问题详情")
        dlg.resize(530, 360)
        box = _box(dlg, margin=16)
        _label(box, "无法读取的照片保留空位，全页均不可读时跳过该页。", "muted", wrap=True)
        text = QPlainTextEdit()
        text.setReadOnly(True)
        text.setPlainText("\n".join(self.errors))
        box.addWidget(text, 1)
        _button(box, "关闭", dlg.accept)
        dlg.exec()
        dlg.deleteLater()

    def done(self, result):
        if self.running:
            self._stop()
            return
        self.preview_stop.set()
        self.timer.stop()
        self.worker.close()
        super().done(result)
