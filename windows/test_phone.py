"""Only connect to ephemeral 127.0.0.1 listeners. No photos, LAN service or clipboard edits."""
import os
import re
import shutil
import socket
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import Mock, patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

import cv2
import numpy as np
from PySide6.QtWidgets import QApplication

import phone_session as web
import phone_ui


def get(session, route, method="GET", **kwargs):
    connection = HTTPConnection(session.host, session.port, timeout=4)
    try:
        connection.request(method, route, **kwargs)
        response = connection.getresponse()
        return response.status, response.headers, response.read()
    finally:
        connection.close()


class PhoneTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt = QApplication.instance() or QApplication([])

    def local(self, **kwargs):
        session = web.Session("127.0.0.1", 8, port=0, **kwargs)
        self.addCleanup(session.close)
        return session

    def test_private_address_filter_and_offline_qr(self):
        for ip in ("192.168.1.2", "172.16.1.2", "172.31.255.10", "10.1.2.3"):
            self.assertTrue(web.private_ipv4(ip))
        for host in ("0.0.0.0", "127.0.0.1", "172.32.0.1", "::1", "169.254.0.1", "192.0.2.10", "example.test"):
            self.assertFalse(web.private_ipv4(host))
            with self.assertRaises(ValueError):
                web.Session(host, 24)
        self.assertEqual(web.PORT, 49382)
        self.assertEqual(web.LIFETIME, 1800)
        url = "http://192.168.100.151:49382/0123456789abcdeffedcba9876543210/"
        with web.qr_code(url) as qr:
            self.assertEqual(cv2.QRCodeDetector().detectAndDecode(np.asarray(qr))[0], url)

    def test_local_entry_and_all_dependencies_in_parallel(self):
        local = self.local()
        self.assertRegex(local.prefix, r"^/[0-9a-f]{32}/$")
        status, headers, index = get(local, local.prefix)
        self.assertEqual((status, index), (200, (web.WEB / "index.html").read_bytes()))
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(headers["Referrer-Policy"], "no-referrer")
        self.assertIn("default-src 'none'", headers["Content-Security-Policy"])
        for asset in re.findall(r'(?:src|href)="([^"]+)"', index.decode()):
            self.assertIn(asset, web.ASSETS)

        def load(asset):
            code, fields, body = get(local, local.prefix + asset)
            self.assertEqual((code, fields["Content-Type"]), (200, web.ASSETS[asset]))
            self.assertEqual(body, (web.WEB / asset).read_bytes())

        with ThreadPoolExecutor(max_workers=6) as pool:
            list(pool.map(load, web.ASSETS))
        self.assertIn("vendor/exifr.LICENSE.txt", web.ASSETS)
        self.assertIn("vendor/fflate.LICENSE.txt", web.ASSETS)

    def test_only_explicit_assets_only_get_and_no_filesystem_after_start(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp).resolve() / "web"
            shutil.copytree(web.WEB, bundle)
            (bundle / "private.jpg").write_bytes(b"not part of the bundle")
            with patch.object(web, "WEB", bundle):
                local = self.local()
            shutil.rmtree(bundle)
            self.assertEqual(get(local, local.prefix)[0], 200)
            for suffix in ("private.jpg", "../README.txt", "app.js?x", "%69ndex.html", "vendor/", "APP.JS"):
                self.assertEqual(get(local, local.prefix + suffix)[0], 404)
            self.assertEqual(get(local, "/")[0], 404)
            for method in ("POST", "PUT", "DELETE", "OPTIONS", "HEAD"):
                self.assertEqual(get(local, local.prefix, method)[0], 405)
            self.assertEqual(get(local, local.prefix, headers={"Host": "example.test"})[0], 400)
            self.assertEqual(get(local, local.prefix, headers={"Content-Length": "1"})[0], 400)

    def test_bounded_requests_timeout_and_stopping(self):
        local = self.local()
        with socket.create_connection((local.host, local.port), timeout=2) as client:
            client.sendall(b"GET / HTTP/1.1\r\nx: " + b"x" * (web.HEADER_LIMIT - 18))
            self.assertIn(b"431", client.recv(512))
        with patch.object(web, "CLIENT_SECONDS", .12):
            with socket.create_connection((local.host, local.port), timeout=2) as idle:
                self.assertEqual(get(local, local.prefix)[0], 200)
                self.assertEqual(idle.recv(1), b"")
        local.close()
        self.assertTrue(local.closed.is_set())
        again = self.local(lifetime=.25)
        self.assertNotEqual(local.prefix, again.prefix)
        self.assertEqual(get(again, local.prefix)[0], 404)
        self.assertTrue(again.closed.wait(3))

    def test_qt_requires_start_and_stops_on_exit(self):
        with patch.object(phone_ui, "interfaces", return_value=[]):
            unavailable = phone_ui.PhoneDialog()
            self.assertFalse(unavailable.start_button.isEnabled())
            self.assertIsNone(unavailable.session)
            unavailable.reject()
        factory = web.Session
        clipboard = Mock()
        with patch.object(phone_ui, "interfaces", return_value=[("test adapter", "127.0.0.1", 8)]), \
             patch.object(web, "Session", side_effect=lambda host, bits: factory(host, bits, port=0)), \
             patch.object(QApplication, "clipboard", return_value=clipboard):
            dialog = phone_ui.PhoneDialog()
            dialog.show()
            try:
                self.assertIsNone(dialog.session)
                dialog.start_button.click()
                self.qt.processEvents()
                session = dialog.session
                self.assertTrue(dialog.active.isVisible())
                self.assertFalse(dialog.network.isEnabled())
                self.assertEqual(dialog.link.text(), session.url)
                self.assertLess(dialog.code.geometry().bottom(), dialog.link.geometry().top())
                dialog.copy.click()
                clipboard.setText.assert_called_once_with(session.url)
                dialog.stop_button.click()
                self.assertTrue(session.closed.is_set())
                self.assertFalse(dialog.link.text())
                dialog.start_button.click()
                again = dialog.session
                self.assertTrue(again)
            finally:
                dialog.reject()
            self.assertTrue(again.closed.is_set())


if __name__ == "__main__":
    unittest.main()
