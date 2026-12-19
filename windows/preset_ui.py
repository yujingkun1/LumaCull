"""Shared preset picker for the editor and the Windows batch export window."""
from __future__ import annotations

from pathlib import Path

from PySide6.QtCore import Qt, QUrl, Slot
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (
    QCheckBox, QDialog, QFileDialog, QInputDialog, QLineEdit, QListWidget,
    QMessageBox, QProgressBar, QRadioButton, QWidget,
)

import frames
import presets
from colorlab import _STYLE, _Worker, _box, _button, _label, _row


def _confirm(parent, title, message):
    return QMessageBox.question(parent, title, message,
                                QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.Cancel,
                                QMessageBox.StandardButton.Cancel) == QMessageBox.StandardButton.Yes


def import_file(parent, library, path):
    items = presets.read(path)
    if _confirm(parent, "导入预设", f"将 {len(items)} 个预设加入「我的预设」？\n同名预设会自动编号，原有设置不变。"):
        return library.add(items)
    return []


class PresetDialog(QDialog):
    def __init__(self, parent, library, current=None, scopes=None, preferences=None):
        super().__init__(parent)
        self.setWindowTitle("拾光  ·  " + ("预设出片" if scopes else "我的预设"))
        self.setStyleSheet(_STYLE + """
            QListWidget { background:#141519; border:1px solid #37383e; border-radius:7px; outline:0; }
            QListWidget::item { min-height:30px; padding:0 7px; }
            QListWidget::item:selected { color:#ffc77e; background:#403326; }
        """)
        self.library = library
        self.scopes = scopes
        self.preferences = preferences
        self.destination = preferences.read("preset_destination", "") if preferences else ""
        self.worker = None
        self.resize(520, 560 if scopes else 500)
        root = _box(self, margin=16, gap=10)
        self.panel = QWidget()
        root.addWidget(self.panel, 1)
        box = _box(self.panel, gap=9)
        heading = _row(box)
        self.count = _label(heading, "我的预设", "styleName")
        heading.addStretch()
        self.search = QLineEdit()
        self.search.setPlaceholderText("按名称搜索")
        self.search.setClearButtonEnabled(True)
        heading.addWidget(self.search)
        self.listing = QListWidget()
        self.listing.setAccessibleName("预设列表，收藏优先")
        self.listing.setMinimumHeight(95)
        self.listing.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        box.addWidget(self.listing, 1)
        self.summary = _label(box, "", "lesson", wrap=True)
        actions = _row(box)
        self.favorite = _button(actions, "☆ 收藏", self._favorite, "small")
        self.rename = _button(actions, "重命名", self._rename, "small")
        self.copy = _button(actions, "创建副本", self._copy, "small")
        actions.addStretch()
        self.remove = _button(actions, "删除", self._remove, "bad")
        share = _row(box)
        _button(share, "导入 JSON", self._import, "small")
        self.share = _button(share, "导出选中", lambda: self._share(False), "small")
        self.share_all = _button(share, "导出全部", lambda: self._share(True), "small")
        share.addStretch()
        self.hide_text = QCheckBox("分享时隐藏文字")
        self.hide_text.setChecked(True)
        self.hide_text.setToolTip("仅分享预设时移除地点、署名和题注，预设名称始终保留。")
        share.addWidget(self.hide_text)
        self.notice = _label(box, "", "muted")
        self.notice.hide()
        if scopes:
            _label(box, "", "rule").setFixedHeight(1)
            choices = _row(box)
            _label(choices, "导出照片", "gold")
            choices.addStretch()
            self.sources = []
            for label, shots in scopes:
                radio = QRadioButton(f"{label}  {len(shots):,} 张")
                radio.setEnabled(bool(shots))
                self.sources.append(radio)
                choices.addWidget(radio)
            self.sources[0 if scopes[0][1] else 1].setChecked(True)
            if self.preferences:
                line = _row(box)
                self.path_label = _label(line, "", "muted", fill=True)
                _button(line, "固定目录…", self._choose, "small")
                self.clear_path = _button(line, "取消固定", lambda: self._pin(""), "small")
                self._show_path()
            _label(box, "跳过视频和待删照片，RAW + JPEG 算一张。逐张读取拍摄参数，重名自动编号。", "muted", wrap=True)
        self.progress = QProgressBar()
        self.progress.hide()
        root.addWidget(self.progress)
        footer = _row(root)
        self.exit = _button(footer, "关闭", self.reject, "flat")
        self.status = _label(footer, "", "muted", fill=True)
        self.reveal = _button(footer, "打开文件夹", lambda: QDesktopServices.openUrl(
            QUrl.fromLocalFile(str(self.folder))), "flat")
        self.reveal.hide()
        self.stop = _button(footer, "停止导出", self._stop, "bad")
        self.stop.hide()
        self.go = _button(footer, "导出 JPEG…" if scopes else "应用预设",
                          self._export if scopes else self.accept, "primary")
        self.listing.currentRowChanged.connect(self._show)
        self.listing.itemDoubleClicked.connect(lambda _: self.go.click())
        self.search.textChanged.connect(self._filter)
        self._reload(current)

    def _reload(self, focus=None, notice=""):
        self.items = self.library.items()
        self.search.blockSignals(True)
        self.search.clear()
        self.search.blockSignals(False)
        self._filter("", focus)
        self.notice.setVisible(bool(notice))
        self.notice.setText(notice)

    def _filter(self, query, focus=None):
        self.filtered = [p for p in self.items if query.casefold() in p["name"].casefold()]
        self.count.setText(f"我的预设    {len(self.filtered)}")
        self.listing.blockSignals(True)
        self.listing.clear()
        selected = 0
        for i, item in enumerate(self.filtered):
            self.listing.addItem(("★   " if item["favorite"] else "      ") + item["name"])
            if focus and item["id"] == focus["id"]:
                selected = i
        self.listing.setCurrentRow(selected)
        self.listing.blockSignals(False)
        self._show()

    def chosen(self):
        n = self.listing.currentRow()
        return self.filtered[n] if 0 <= n < len(self.filtered) else None

    def _show(self):
        item = self.chosen()
        self.summary.setToolTip("")
        for action in (self.favorite, self.rename, self.copy, self.remove, self.share):
            action.setEnabled(bool(item))
        self.share_all.setEnabled(bool(self.items))
        self.go.setEnabled(bool(item) and (not self.scopes or any(group for _, group in self.scopes)))
        if not item:
            self.summary.setText("没有符合条件的预设。" if self.items else
                                 "先选一张照片，按 E 调色并保存预设，或在这里导入 JSON 文件。")
            return
        self.favorite.setText("★ 已收藏" if item["favorite"] else "☆ 收藏")
        details = [frames.DESIGNS[item["frame"]], f'强度 {item["strength"]:.0%}',
                   presets.EDGES[item["longEdge"]], f'品质 {item["quality"]}']
        if item["frame"] != "none":
            notes = " · ".join(item["fields"][k] for k in presets.TEXTS if item["fields"][k])
            if notes:
                details.append("含文字")
                self.summary.setToolTip(notes)
        self.summary.setText("   ·   ".join(details))

    def _action(self, operation, note):
        try:
            self._reload(operation(), note)
        except Exception as exc:
            QMessageBox.warning(self, "无法更改预设", str(exc))

    def _favorite(self):
        p = self.chosen()
        self._action(lambda: self.library.update(p, favorite=not p["favorite"]), "")

    def _rename(self):
        p = self.chosen()
        name, ok = QInputDialog.getText(self, "重命名", "预设名称（最多 48 个字符）", text=p["name"])
        if ok:
            self._action(lambda: self.library.update(p, name=name), "已重命名")

    def _copy(self):
        self._action(lambda: self.library.add([self.chosen()])[0], "已创建副本")

    def _remove(self):
        p = self.chosen()
        if _confirm(self, "删除预设", "从本机预设库移除选中的预设？照片和已导出的文件不受影响。"):
            self._action(lambda: self.library.remove(p), "已删除预设")

    def _import(self):
        path, _ = QFileDialog.getOpenFileName(self, "导入预设", "", "LumaCull 预设 (*.json)")
        if not path:
            return
        try:
            added = import_file(self, self.library, path)
            if added:
                self._reload(added[0], f"已导入 {len(added)} 个预设")
        except Exception as exc:
            QMessageBox.warning(self, "无法导入预设", str(exc))

    def _share(self, all_items):
        items = self.items if all_items else [self.chosen()]
        hide = self.hide_text.isChecked()
        if not hide and any(p["fields"][k] for p in items for k in presets.TEXTS):
            if not _confirm(self, "确认分享文字", "文件将包含已填写的地点、署名和题注。继续导出？"):
                return
        path, _ = QFileDialog.getSaveFileName(self, "分享预设 · 请使用新文件名", "LumaCull.json",
                                               "LumaCull 预设 (*.json)",
                                               options=QFileDialog.Option.DontConfirmOverwrite)
        if path:
            try:
                presets.write(path if path.lower().endswith(".json") else path + ".json", items, hide)
                self.notice.setText(f"已导出 {len(items)} 个预设" + (" · 已隐藏文字" if hide else ""))
                self.notice.show()
            except FileExistsError:
                QMessageBox.warning(self, "同名文件已存在", "为保护已有文件，请重新选择文件名。")
            except Exception as exc:
                QMessageBox.warning(self, "无法导出预设", str(exc))

    def _choose(self):
        path = QFileDialog.getExistingDirectory(self, "固定 JPEG 输出目录", self.destination)
        if path:
            self._pin(path)

    def _pin(self, path):
        self.preferences.set("preset_destination", path)
        self.destination = path
        self._show_path()

    def _show_path(self):
        self.clear_path.setVisible(bool(self.destination))
        self.path_label.setText(self.path_label.fontMetrics().elidedText(
            self.destination, Qt.TextElideMode.ElideMiddle, 280) if self.destination else "每次询问保存位置")
        self.path_label.setToolTip(self.destination)

    def _export(self):
        shots = next((group for radio, (_, group) in zip(self.sources, self.scopes) if radio.isChecked()), [])
        if self.worker or not shots:
            return
        path = self.destination or QFileDialog.getExistingDirectory(
            self, f"导出 {len(shots)} 张照片", str(shots[0].files[0].parent))
        if path:
            if not Path(path).is_dir():
                QMessageBox.warning(self, "无法打开目录", "请重新选择可用的输出目录。")
                return
            self.start_export(shots, Path(path))

    def start_export(self, shots, folder):
        p = self.chosen()
        self.folder = folder
        self.worker = _Worker()
        self.worker.progress.connect(self._progress, Qt.ConnectionType.QueuedConnection)
        self.worker.ready.connect(self._finished, Qt.ConnectionType.QueuedConnection)
        self.panel.setEnabled(False)
        self.exit.hide()
        self.go.hide()
        self.reveal.hide()
        self.stop.setEnabled(True)
        self.stop.show()
        self.progress.show()
        self._progress(0, len(shots))
        self.worker.export(shots, p["grade"], p["strength"], p["name"], folder, p["frame"], p["fields"],
                           p["longEdge"], p["quality"])

    def _stop(self):
        self.worker.stop.set()
        self.stop.setEnabled(False)
        self.status.setText("完成当前照片后停止…")

    @Slot(int, int)
    def _progress(self, done, total):
        self.progress.setRange(0, total)
        self.progress.setValue(done)
        if self.worker and not self.worker.stop.is_set():
            self.status.setText(f"正在导出   {done} / {total}")

    @Slot(str, int, object, object)
    def _finished(self, key, version, result, error):
        self.worker.close()
        self.worker = None
        self.exit.show()
        self.go.show()
        self.panel.setEnabled(True)
        self.stop.hide()
        self.progress.hide()
        saved, failed, skipped = result if result else ([], [error], 0)
        self.reveal.setVisible(bool(saved))
        parts = [f"已导出 {len(saved)} 张"]
        if skipped:
            parts.append(f"跳过 {skipped} 张")
        if failed:
            parts.append(f"失败 {len(failed)} 张")
            QMessageBox.warning(self, "部分照片未能导出", "\n".join(failed[:8]))
        self.status.setText(" · ".join(parts))
        self.status.setToolTip(str(self.folder))

    def done(self, result):
        if self.worker is not None:
            self._stop()
            return
        super().done(result)
