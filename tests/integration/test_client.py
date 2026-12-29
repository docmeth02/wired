"""Tests of the test client against a fake server; they need no daemon."""

import os
import socket
import ssl
import time
import unittest

import client
import system
from fakeserver import FakeServer
from harness import ERROR_REPORT


class ClientTest(unittest.TestCase):
    def serve(self, **options):
        server = FakeServer(**options)
        self.addCleanup(server.close)
        return server

    def connect(self, server, **options):
        connection = client.ControlConnection(server.port, **options)
        self.addCleanup(connection.close)
        return connection

    def test_login(self):
        connection = self.connect(self.serve()).login()
        self.assertEqual(7, connection.uid)

    def test_unexpected_error_is_raised(self):
        with self.assertRaises(client.CommandFailed) as caught:
            self.connect(self.serve()).login(password="wrong")
        self.assertEqual(510, caught.exception.code)

    def test_fragmented_messages(self):
        connection = self.connect(self.serve(fragment=1)).login()
        self.assertEqual([], connection.exchange("IGNORED"))

    def test_exchange_returns_messages_before_the_pong(self):
        connection = self.connect(self.serve()).login()
        self.assertEqual([client.Message(520, ["File or Directory Not Found"])],
                         connection.exchange("GET", "/missing", 0))

    def test_wait_for_times_out(self):
        connection = self.connect(self.serve())
        with self.assertRaises(client.ReplyTimeout):
            connection.wait_for(300, timeout=0.1)

    def test_malformed_message_is_rejected(self):
        with self.assertRaises(client.ProtocolError):
            client.Message.parse(b"no code")

    def test_download_with_offset(self):
        data = os.urandom(100000)
        connection = self.connect(self.serve(files={"/f": data})).login()
        self.assertEqual(data, connection.download("/f"))
        self.assertEqual(data[70000:], connection.download("/f", 70000))

    def test_upload_and_resume(self):
        data = os.urandom(100000)
        server = self.serve()
        connection = self.connect(server).login()
        transfer, offset = connection.start_upload("/f", data)
        self.assertEqual(0, offset)
        with transfer:
            transfer.write(data[:30000])
            if system.WINDOWS:      # which forgets what was not read yet when a connection is closed at once
                transfer.socket.shutdown(socket.SHUT_WR)
                transfer.read_all()
        deadline = time.monotonic() + 5
        while "/f" not in server.partial and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(30000, connection.upload("/f", data))
        self.assertEqual(data, server.files["/f"])

    def test_client_can_offer_weak_tls(self):
        """The contexts that test_compat expects the daemons to refuse work with a server that allows them."""
        import test_compat
        server = self.serve(legacy=True)
        for name, context in test_compat.weak_contexts().items():
            with self.subTest(name):
                with client.ControlConnection(server.port, context=context) as connection:
                    connection.hello()

    def test_client_refuses_old_tls_itself(self):
        self.assertEqual(ssl.TLSVersion.TLSv1_2, client.tls_context().minimum_version)

    def test_error_reports_are_recognised(self):
        for line in ("==1==ERROR: AddressSanitizer: heap-use-after-free on address 0x1",
                     "/src/wi-string.c:12:3: runtime error: signed integer overflow",
                     "wired[1]: Error: Assertion failed at wi-array.c:601: index 1 out of range"):
            self.assertEqual(line, ERROR_REPORT.search("Info: start\n%s\nInfo: end" % line).group())
        self.assertIsNone(ERROR_REPORT.search("Info: Connect from 127.0.0.1"))
