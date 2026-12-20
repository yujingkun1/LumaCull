"""Explicit, temporary local Wi-Fi access to the self-contained phone web app."""
from __future__ import annotations

import math

from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QImage, QPixmap
from PySide6.QtNetwork import QAbstractSocket, QNetworkInterface
from PySide6.QtWidgets import (
    QApplication, QComboBox, QDialog, QHBoxLayout, QLabel, QLineEdit, QPushButton, QVBoxLayout, QWidget,
)

import phone_session


def interfaces():
    """Inspect local adapters only. Never route a probe or resolve a name on the network."""
    flags, kind = QNetworkInterface.InterfaceFlag, QNetworkInterface.InterfaceType
    choices = []
    for adapter in QNetworkInterface.allInterfaces():
        state = adapter.flags()
        if not (state & flags.IsUp and state & flags.IsRunning) or state & (flags.IsLoopBack | flags.IsPointToPoint):
            continue
        name = adapter.humanReadableName() or adapter.name()
        wireless = adapter.type() == kind.Wifi or any(k in name.casefold() for k in ("wi-fi", "wlan", "无线"))
        rank = 0 if wireless else 1 if adapter.type() == kind.Ethernet else 2
        for entry in adapter.addressEntries():
            if entry.ip().protocol() != QAbstractSocket.NetworkLayerProtocol.IPv4Protocol:
                continue
            host = entry.ip().toString()
            if phone_session.private_ipv4(host) and 1 <= entry.prefixLength() <= 32:
                choices.append((rank, f"{host}    ·    {name}", host, entry.prefixLength()))
    return [(label, addr, bits) for _, label, addr, bits in sorted(choices)]


def _label(box, text, style="sub"):
    label = QLabel(text)
    label.setTextFormat(Qt.TextFormat.PlainText)
    label.setObjectName(style)
    label.setWordWrap(True)
    box.addWidget(label)
    return label


def _button(box, text, callback, style=""):
    btn = QPushButton(text)
    btn.setObjectName(style)
    btn.setAutoDefault(False)
    btn.setCursor(Qt.CursorShape.PointingHandCursor)
    btn.clicked.connect(lambda: callback())
    box.addWidget(btn)
    return btn


class PhoneDialog(QDialog):
    IMPORT = 2

    def __init__(self, parent=None, can_import=False, desktop=None):
        super().__init__(parent)
        self.session = None
        self.desktop = desktop
        self.is_live = False
        self.can_share = desktop is not None and bool(desktop.shots)
        self.setWindowTitle("拾光  ·  手机选片")
        self.setFixedWidth(544)
        root = QVBoxLayout(self)
        root.setContentsMargins(22, 19, 22, 19)
        root.setSpacing(11)
        self.heading = _label(root, "手机选片", "title")
        self.intro = _label(root, "")
        self.network_block = QWidget()
        root.addWidget(self.network_block)
        picker = QVBoxLayout(self.network_block)
        picker.setContentsMargins(0, 0, 0, 0)
        _label(picker, "电脑的局域网地址", "gold")
        network = QHBoxLayout()
        picker.addLayout(network)
        self.network = QComboBox()
        self.network.setAccessibleName("电脑的局域网地址")
        self.network.setMinimumWidth(1)
        self.network.setSizeAdjustPolicy(QComboBox.SizeAdjustPolicy.AdjustToMinimumContentsLengthWithIcon)
        network.addWidget(self.network, 1)
        self.refresh = _button(network, "刷新", self._refresh)
        self.active = QWidget()
        root.addWidget(self.active)
        scan = QVBoxLayout(self.active)
        scan.setContentsMargins(0, 4, 0, 0)
        scan.setSpacing(9)
        self.code = QLabel()
        self.code.setAccessibleName("手机选片二维码")
        self.code.setFixedSize(258, 258)
        self.code.setStyleSheet("background:#fff; border-radius:8px;")
        self.code.setAlignment(Qt.AlignmentFlag.AlignCenter)
        scan.addWidget(self.code, alignment=Qt.AlignmentFlag.AlignHCenter)
        url = QHBoxLayout()
        scan.addLayout(url)
        self.link = QLineEdit()
        self.link.setReadOnly(True)
        self.link.setAccessibleName("手机选片网址")
        self.link.setStyleSheet("font-size:12px;")
        url.addWidget(self.link, 1)
        self.copy = _button(url, "复制网址", self._copy)
        self.status = _label(root, "", "gold")
        self.privacy = _label(root, "")
        footer = QHBoxLayout()
        root.addLayout(footer)
        self.dismiss = _button(footer, "关闭", self.reject, "flat")
        self.import_button = None
        if can_import:
            self.import_button = _button(footer, "导入手机选片清单…", lambda: self.done(self.IMPORT))
            self.import_button.setToolTip("关闭手机本地入口并选择已传到电脑上的 LumaCull-list.txt")
        footer.addStretch()
        self.start_button = _button(footer, "仅用手机选片" if self.can_share else "开启扫码入口",
                                    self.start, "" if self.can_share else "primary")
        self.share_button = _button(footer, "共享当前图库", lambda: self.start(True), "primary")
        self.stop_button = _button(footer, "停止入口", self.stop, "bad")
        self.timer = QTimer(self)
        self.timer.setInterval(1000)
        self.timer.timeout.connect(self._tick)
        self._set_active(False)
        self._refresh()
        if desktop and desktop.live and desktop.live.active:
            self._attach(desktop.live, True)

    def _set_active(self, active):
        self.active.setVisible(active)
        self.network_block.setVisible(not active)
        self.network.setEnabled(not active)
        self.refresh.setEnabled(not active)
        self.start_button.setVisible(not active)
        self.share_button.setVisible(self.can_share and not active)
        if self.import_button is not None:
            self.import_button.setVisible(not self.is_live)
        self.stop_button.setVisible(active)
        self.dismiss.setText("收起二维码" if self.is_live else "关闭")
        self.stop_button.setText("停止共享" if self.is_live else "停止入口")
        self.heading.setText("正在共享当前图库" if self.is_live else "手机选片")
        if self.can_share and (not active or self.is_live):
            count = len(self.desktop.shots)
            self.intro.setText(f"共享「{self.desktop.root.name}」中的全部 {count:,} 项素材。"
                               "持有链接的同网段设备可以看照片预览、播放视频、同步标记和星级。删除仍需在电脑复核。")
            if active:
                self.privacy.setText("请用手机相机扫码。收起二维码后仍可选片，30 分钟后或在电脑停止共享时失效。"
                                     "HTTP 连接未加密，请勿转发网址。")
            else:
                self.privacy.setText("仅在同一可信 Wi-Fi 开启，HTTP 连接未加密。防火墙若有提示，仅允许专用网络。"
                                     "选择「仅用手机选片」时，照片由手机处理，电脑图库不会共享。")
        else:
            self.intro.setText("让手机和电脑连接同一可信 Wi-Fi，用手机相机扫码打开选片网页。"
                               "照片由手机处理，两端的素材和标记不会同步。")
            self.privacy.setText("仅在可信的私人网络开启，HTTP 连接未加密。关闭窗口或 30 分钟后入口失效。"
                                 + ("" if active else "如需在手机浏览电脑图库，请先在电脑打开素材文件夹。"))
        self._fit()

    def _fit(self):
        # A generic adjustSize() caps the window at 2/3 of the display, which can clip the QR quiet zone.
        frame = self.frameGeometry()
        screen = self.screen().availableGeometry()
        self.layout().activate()
        required = self.layout().totalHeightForWidth(self.width())
        self.setFixedHeight(max(self.layout().minimumSize().height(), required))
        if self.isVisible():
            height = self.frameGeometry().height()
            y = min(screen.bottom() - height, frame.center().y() - height // 2)
            self.move(frame.x(), max(screen.top(), y))

    def _refresh(self):
        self.network.clear()
        for label, address, prefix in interfaces():
            self.network.addItem(label, (address, prefix))
        self.start_button.setEnabled(bool(self.network.count()))
        self.share_button.setEnabled(bool(self.network.count()))
        self.status.setText("尚未开启" if self.network.count() else "未找到可用的局域网 IPv4 地址，连接 Wi-Fi 后请刷新。")
        self._fit()

    def _attach(self, session, live):
        self.session, self.is_live = session, live
        with phone_session.qr_code(session.url) as qr:
            image = QImage(qr.tobytes(), qr.width, qr.height, qr.width, QImage.Format.Format_Grayscale8).copy()
        self.code.setPixmap(QPixmap.fromImage(image))
        self.link.setText(session.url)
        self.link.setCursorPosition(0)
        self.copy.setText("复制网址")
        self._set_active(True)
        self.timer.start()
        self._tick()

    def start(self, live=False):
        if self.session or self.network.currentIndex() < 0:
            return
        try:
            start = self.desktop.start_live if live else phone_session.Session
            self._attach(start(*self.network.currentData()), live)
        except Exception as exc:
            self.stop()
            if isinstance(exc, OSError) and not isinstance(exc, FileNotFoundError):
                port = 49383 if live else phone_session.PORT
                self.status.setText(f"地址不可用或端口 {port} 已占用，请刷新或更换网卡。")
            else:
                self.status.setText(f"无法开启手机选片  ·  {exc}")
            self._fit()

    def _tick(self):
        if self.session is None:
            return
        seconds = math.ceil(self.session.remaining)
        if self.session.closed.is_set() or not seconds:
            self.stop()
            self.status.setText("扫码入口已失效，可重新开启。")
            return
        mode = "实时同步中" if self.is_live else "入口已开启"
        self.status.setText(f"{mode}     ·     剩余 {seconds//60:02d}:{seconds%60:02d}")

    def _copy(self):
        if self.session:
            QApplication.clipboard().setText(self.session.url)
            self.copy.setText("已复制")

    def detach(self):
        # The desktop owns a live session. Hiding its QR must not interrupt photo selection.
        self.timer.stop()
        if self.session and not self.is_live:
            self.session.close()
        self.session = None
        self.is_live = False
        self.link.clear()
        self.code.clear()

    def stop(self):
        if self.is_live and self.desktop.live is self.session:
            self.desktop.stop_live()
        self.detach()
        self.status.setText("已停止，原二维码已失效。")
        self._set_active(False)

    def done(self, result):
        self.detach()
        super().done(result)
