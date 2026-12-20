"""Offscreen Qt peer for live_e2e.py. Only accepts the test profile it creates."""
import os
import sys
import time
from pathlib import Path
from unittest.mock import patch

root = Path(os.environ["LUMACULL_LIVE_QA"])
assert Path(os.environ["LUMACULL_TEST_HOME"]) == root / "profile"
assert os.environ["QT_QPA_PLATFORM"] == "offscreen"
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows"))

import app
import phone_ui
from PySide6.QtCore import QTimer
from PySide6.QtWidgets import QApplication, QDialog, QPlainTextEdit


def main():
    qt = QApplication([])
    qt.setStyleSheet(app.STYLE)
    window = app.Window()
    window.show()
    window.open(root / "media")
    command = root / "command.txt"
    deadline = time.monotonic() + 300
    started = False

    def step():
        nonlocal started
        if time.monotonic() > deadline:
            raise TimeoutError("Test peer timed out")
        if window.scanning:
            return
        if not started:
            # The dialog still creates and owns its real QR widget. Restrict
            # the network choice to a loopback test adapter and ephemeral port.
            factory = window.start_live

            def local(host, prefix):
                assert host == "127.0.0.1" and prefix == 8
                return factory(host, prefix, port=0)

            with patch.object(phone_ui, "interfaces", return_value=[("Test", "127.0.0.1", 8)]), \
                 patch.object(window, "start_live", side_effect=local):
                dialog = phone_ui.PhoneDialog(window, can_import=True, desktop=window)
                dialog.show()
                assert window.live is None and dialog.share_button.isVisible()
                dialog.share_button.click()
                session = window.live
                assert dialog.is_live and dialog.link.text() == session.url
                assert dialog.active.isVisible() and dialog.timer.isActive()
                assert dialog.code.grab().save(str(root / "qr.png"))
                link = dialog.link.text()
                dialog.dismiss.click()
                assert session.active and window.live_bar.isVisible() and window.live_stop.isEnabled()
                assert window.live_timer.isActive() and window.live_clock.text()
                (root / "url.txt").write_text(link, encoding="utf-8")
            started = True
        if not command.exists():
            return
        op, *args = command.read_text(encoding="utf-8").split()
        if op == "stop":
            current = window.live
            window.live_stop.click()
            assert current.closed.is_set() and window.live is None
            assert not window.live_bar.isVisible() and not window.live_timer.isActive()
            command.unlink()
            qt.quit()
            return
        if op == "review":
            # Keep processing commands in the nested native confirmation loop.
            window.review()

            def check_review():
                dialog = qt.activeModalWidget()
                assert isinstance(dialog, QDialog)
                assert window.confirming_delete and window.live.read_only.is_set()
                files = dialog.findChild(QPlainTextEdit).toPlainText()
                assert "DSC_2.JPG" in files and "DSC_2.NEF" in files
                command.unlink()
                QTimer.singleShot(10, poll)

            QTimer.singleShot(10, check_review)
            window.trash_dialog()
            return False
        if op == "cancel":
            qt.activeModalWidget().reject()
        elif op == "undo":
            window.undo_mark()
        elif op in ("flag", "stars"):
            index, value = args
            new = int(value) if op == "stars" else {"reject": -1, "none": 0, "pick": 1}[value]
            window.mark(keys=[window.shots[int(index)].id], **{op: new})
        else:
            raise ValueError(op)
        command.unlink()

    def poll():
        if step() is not False and not qt.closingDown():
            QTimer.singleShot(25, poll)

    def error(*exc):
        sys.__excepthook__(*exc)
        qt.exit(1)

    sys.excepthook = error
    try:
        QTimer.singleShot(0, poll)
        return qt.exec()
    finally:
        window.close()
        for pool in window.work.pools.values():
            pool.shutdown(wait=True, cancel_futures=True)


if __name__ == "__main__":
    raise SystemExit(main())
