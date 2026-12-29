"""Downloads, uploads, resuming, the queue and limits."""

import hashlib
import os
import struct
import time
import unittest

import client
from harness import ALL_PRIVILEGES, DaemonTestCase, wait_until

PARTIAL = ".WiredTransfer"
SIZES = (0, 1, 8191, 8192, 8193, 100000)
MEGABYTE = 1024 * 1024
# Bytes per second. Together with SLOW_SIZE this keeps a transfer running as long as a test needs it.
SLOW = 20000
SLOW_SIZE = 5 * MEGABYTE


class TransferTest(DaemonTestCase):
    def assert_same(self, expected, actual):
        """Compares checksums, because a difference of megabytes is no use as a message."""
        self.assertEqual((len(expected), hashlib.sha256(expected).hexdigest()),
                         (len(actual), hashlib.sha256(actual).hexdigest()))

    def assert_file(self, server, expected, *components):
        with open(server.file(*components), "rb") as file:
            self.assert_same(expected, file.read())

    def start_slow(self, config=None, **options):
        """A server on which the transfers of the account `slow` do not end during the test."""
        files = {"files/slow%d.bin" % number: bytes(SLOW_SIZE) for number in range(4)}
        return self.start_server(config, files=files, slow=dict(ALL_PRIVILEGES, download_speed=SLOW, upload_speed=SLOW),
                                 **options)

    # Downloads

    def test_download(self):
        contents = {size: os.urandom(size) for size in SIZES + (3 * MEGABYTE + 17,)}
        server = self.start_server(files={"files/%d" % size: data for size, data in contents.items()})
        guest = self.login(server)
        for size, data in contents.items():
            with self.subTest(size):
                received = guest.download("/%d" % size)
                self.assert_same(data, received)
                self.assertEqual(client.file_checksum(received), guest.stat("/%d" % size)["checksum"])
        self.assert_alive(server)

    def test_resume_download(self):
        data = os.urandom(2 * MEGABYTE)
        server = self.start_server(files={"files/data": data})
        guest = self.login(server)
        with guest.start_download("/data") as transfer:
            received = transfer.read_some(300001)
        self.assertEqual(300001, len(received))
        received += guest.download("/data", len(received))
        self.assert_same(data, received)
        self.assertEqual(data[-1:], guest.download("/data", len(data) - 1))
        self.assertEqual(b"", guest.download("/data", len(data)))

    def test_download_missing_file(self):
        self.assert_error(520, self.login(self.start_server()), "GET", "/missing", 0)

    def test_download_folder(self):
        server = self.start_server()
        guest = self.login(server)
        messages = guest.exchange("GET", "/folder", 0)
        if messages[0].code == 400:
            with client.TransferConnection(server.port + 1, messages[0].fields[2]) as transfer:
                self.assertEqual(b"", transfer.read_all())
        self.assert_alive(server)

    # Uploads

    def test_upload(self):
        server = self.start_server()
        guest = self.login(server)
        for size in SIZES + (3 * MEGABYTE + 17,):
            with self.subTest(size):
                data = os.urandom(size)
                name = "%d.tar.gz" % size
                self.assertEqual(0, guest.upload("/Uploads/" + name, data))
                self.assert_file(server, data, "Uploads", name)
                self.assertFalse(os.path.exists(server.file("Uploads", name + PARTIAL)))
                self.assert_same(data, guest.download("/Uploads/" + name))
        self.assert_alive(server)

    def interrupt_upload(self, server, connection, path, data, length):
        transfer, _ = connection.start_upload(path, data)
        partial = server.file(path.lstrip("/") + PARTIAL)
        with transfer:
            transfer.write(data[:length])
            wait_until(lambda: os.path.exists(partial) and os.path.getsize(partial) == length)
        server.wait_log("Received ")

    def test_resume_upload(self):
        for length in (50000, MEGABYTE + 5000):     # below and above the part that the checksum covers
            with self.subTest(length):
                data = os.urandom(2 * MEGABYTE)
                server = self.start_server()
                guest = self.login(server)
                self.interrupt_upload(server, guest, "/Uploads/data", data, length)
                self.assertFalse(os.path.exists(server.file("Uploads", "data")))
                self.assert_file(server, data[:length], "Uploads", "data" + PARTIAL)
                guest.sync()
                self.assertEqual(length, guest.upload("/Uploads/data", data))
                self.assert_file(server, data, "Uploads", "data")
                self.assertFalse(os.path.exists(server.file("Uploads", "data" + PARTIAL)))

    def test_resume_with_other_file_is_refused(self):
        data = os.urandom(MEGABYTE + 5000)
        server = self.start_server(files={"files/Uploads/data" + PARTIAL: data})
        guest = self.login(server)
        self.assert_error(522, guest, "PUT", "/Uploads/data", 2 * MEGABYTE, client.file_checksum(b"other"))
        self.assert_file(server, data, "Uploads", "data" + PARTIAL)

    def test_upload_existing_file(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        self.assert_error(521, admin, "PUT", "/readme.txt", 5, client.file_checksum(b"12345"))
        self.assertEqual("Hello, Wired\n", server.read("files/readme.txt"))

    def test_upload_to_missing_folder(self):
        server = self.start_server()
        self.assert_error(500, self.login(server, "admin"), "PUT", "/missing/data", 5, "")
        self.assert_alive(server)

    def test_same_upload_twice(self):
        server = self.start_server()
        first, second = self.login(server), self.login(server)
        data = os.urandom(100000)
        transfer, _ = first.start_upload("/Uploads/data", data)
        self.assert_error(500, second, "PUT", "/Uploads/data", len(data), "")
        transfer.write(data)
        transfer.wait_finished()
        self.assert_file(server, data, "Uploads", "data")

    def test_more_data_than_announced(self):
        server = self.start_server()
        guest = self.login(server)
        guest.send("PUT", "/Uploads/data", 10000, "")
        _, key = guest.wait_transfer("/Uploads/data")
        with client.TransferConnection(server.port + 1, key) as transfer:
            transfer.write(b"x" * 16384)
            transfer.wait_finished()
        self.assert_file(server, b"x" * 10000, "Uploads", "data")

    def test_upload_in_large_tls_records(self):
        """wd_transfer_upload (transfers.c) waits for the socket although OpenSSL still holds data.

        The buffer has 8 KB, a TLS record up to 16 KB, so the end of the file is stuck until the timeout of 30 s.
        """
        data = os.urandom(5 * 16384)
        server = self.start_server()
        transfer, _ = self.login(server).start_upload("/Uploads/data", data)
        with transfer:
            transfer.write(data, chunk=16384)
            transfer.wait_finished(timeout=3)
        self.assert_file(server, data, "Uploads", "data")

    # Claiming a transfer

    def test_invalid_hashes(self):
        server = self.start_server()
        for key in ("", "0" * 40, "x" * 5000):
            with self.subTest(key[:5]):
                with client.TransferConnection(server.port + 1, key) as transfer:
                    self.assertEqual(b"", transfer.read_all())
        self.assert_alive(server)

    def test_hash_works_only_once(self):
        server = self.start_slow()
        slow = self.login(server, "slow")
        slow.send("GET", "/slow0.bin", 0)
        _, key = slow.wait_transfer("/slow0.bin")
        with client.TransferConnection(server.port + 1, key) as first:
            self.assertTrue(first.read_some(1))
            with client.TransferConnection(server.port + 1, key) as second:
                self.assertEqual(b"", second.read_all())
        self.assert_alive(server)

    def test_unclaimed_transfer_expires(self):
        """The hash of a transfer is valid for 10 s."""
        server = self.start_server()
        guest = self.login(server)
        guest.send("GET", "/readme.txt", 0)
        _, key = guest.wait_transfer("/readme.txt")
        time.sleep(10.5)
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"", transfer.read_all())
        self.assertEqual(b"Hello, Wired\n", guest.download("/readme.txt"))
        self.assert_alive(server)

    # Queue and limits

    def test_queue_per_client(self):
        server = self.start_slow({"client downloads": 1, "client uploads": 1})
        slow, other = self.login(server, "slow"), self.login(server)
        running = slow.start_download("/slow0.bin")
        self.assertTrue(running.read_some(1))
        slow.send("GET", "/slow1.bin", 0)
        self.assertEqual(["/slow1.bin", "1"], slow.wait_for(401).fields)
        slow.send("GET", "/slow2.bin", 0)
        self.assertEqual(["/slow2.bin", "2"], slow.wait_for(401).fields)
        # Neither uploads nor other users are affected.
        self.assertEqual(0, slow.upload("/upload.bin", b"data"))
        self.assertEqual(b"Hello, Wired\n", other.download("/readme.txt"))
        running.close()
        slow.wait_transfer("/slow1.bin")
        self.assert_alive(server)

    def test_unclaimed_transfers_count(self):
        """wd_transfers_update_queue (transfers.c) counts only running transfers. Whoever requests several before
        claiming the first one gets around every limit."""
        server = self.start_slow({"client downloads": 1})
        slow = self.login(server, "slow")
        slow.request("GET", "/slow0.bin", 0, reply=400)
        self.assertEqual(401, slow.request("GET", "/slow1.bin", 0, reply=(400, 401)).code)
        self.assertEqual(["/slow2.bin", "2"], slow.request("GET", "/slow2.bin", 0, reply=401).fields)
        # The unclaimed transfer expires after 10 s and the others move up.
        slow.wait_transfer("/slow1.bin", timeout=15)
        self.assertEqual(["/slow2.bin", "1"], slow.wait_for(401).fields)

    def test_default_limits(self):
        """One transfer for each client and ten in all, as wired.conf documents; 0 stands for no limit."""
        names = ("total downloads", "total uploads", "client downloads", "client uploads")
        server = self.start_slow(dict.fromkeys(names))
        slow = self.login(server, "slow")
        slow.request("GET", "/slow0.bin", 0, reply=400)
        slow.request("GET", "/slow1.bin", 0, reply=401)
        for _ in range(9):
            self.login(server).request("GET", "/readme.txt", 0, reply=400)
        self.login(server).request("GET", "/readme.txt", 0, reply=401)

        server = self.start_slow(dict.fromkeys(names, 0))
        slow = self.login(server, "slow")
        for _ in range(12):
            slow.request("GET", "/readme.txt", 0, reply=400)

    def test_queue_for_all_clients(self):
        server = self.start_slow({"total downloads": 1, "total uploads": 1})
        slow, waiting, leaving = self.login(server, "slow"), self.login(server), self.login(server)
        running = slow.start_download("/slow0.bin")
        self.assertTrue(running.read_some(1))
        leaving.send("GET", "/readme.txt", 0)
        self.assertEqual(["/readme.txt", "1"], leaving.wait_for(401).fields)
        waiting.send("GET", "/readme.txt", 0)
        self.assertEqual(["/readme.txt", "2"], waiting.wait_for(401).fields)
        leaving.close()
        self.assertEqual(["/readme.txt", "1"], waiting.wait_for(401).fields)
        slow.close()        # ends its transfer
        _, key = waiting.wait_transfer("/readme.txt")
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"Hello, Wired\n", transfer.read_all())
        self.assert_alive(server)

    def test_upload_queue(self):
        server = self.start_slow({"client uploads": 1})
        slow = self.login(server, "slow")
        first, _ = slow.start_upload("/first", b"x" * 1000)
        wait_until(lambda: server.status()["uploads"] == 1)
        slow.send("PUT", "/second", 6, client.file_checksum(b"second"))
        self.assertEqual(["/second", "1"], slow.wait_for(401).fields)
        first.write(b"x" * 1000)
        first.wait_finished()
        _, key = slow.wait_transfer("/second")
        with client.TransferConnection(server.port + 1, key) as transfer:
            transfer.write(b"second")
            transfer.wait_finished()
        self.assertEqual("second", server.read("files/second"))

    def measure(self, function):
        started = time.monotonic()
        function()
        return time.monotonic() - started

    def test_speed_limits(self):
        """150 KB at 100 KB/s take 1.5 s; the last block may be sent without waiting."""
        data = os.urandom(150000)
        rights = dict(ALL_PRIVILEGES)
        for name, config, account in (
                ("account", {}, dict(rights, download_speed=100000, upload_speed=100000)),
                ("server", {"total download speed": 100000, "total upload speed": 100000}, rights),
                ("lower of both", {"total download speed": 100000, "total upload speed": 100000},
                 dict(rights, download_speed=10000000, upload_speed=10000000))):
            with self.subTest(name):
                server = self.start_server(config, files={"files/data": data}, limited=account)
                limited = self.login(server, "limited")
                for operation in (lambda: self.assert_same(data, limited.download("/data")),
                                  lambda: limited.upload("/upload", data)):
                    self.assertTrue(1.2 < self.measure(operation) < 4)

    @unittest.skipUnless("CLOCK_LIBRARY" in os.environ, "needs CLOCK_LIBRARY, the library testclock of a build on macOS")
    def test_set_clock(self):
        """Neither the time to start a transfer nor its speed depends on the clock that somebody sets."""
        data = os.urandom(300000)
        server = self.start_server(start=False, files={"files/data": data, "clock": bytes(8)},
                                   limited=dict(ALL_PRIVILEGES, download_speed=100000))
        environment = {**server.environment(), "DYLD_INSERT_LIBRARIES": os.environ["CLOCK_LIBRARY"],
                       "WIRED_TEST_CLOCK": server.path("clock")}
        server.environment = lambda: environment
        server.start()
        limited = self.login(server, "limited")
        with open(server.path("clock"), "r+b", buffering=0) as clock:
            for hours in ((1, 0), (-1, 0), (0, -2), (0, 1)):
                with self.subTest(hours):
                    limited.send("GET", "/data", 0)
                    _, key = limited.wait_transfer("/data")
                    os.pwrite(clock.fileno(), struct.pack("q", hours[0] * 3600), 0)
                    time.sleep(1.2)  # expired transfers are looked for each second
                    started = time.monotonic()
                    with client.TransferConnection(server.port + 1, key) as transfer:
                        received = transfer.read_some(50000)
                        os.pwrite(clock.fileno(), struct.pack("q", hours[1] * 3600), 0)
                        received += transfer.read_all()
                    self.assert_same(data, received)
                    self.assertTrue(2 < time.monotonic() - started < 6)

    def test_running_transfers_in_user_info(self):
        server = self.start_slow()
        slow, admin = self.login(server, "slow"), self.login(server, "admin")
        download = slow.start_download("/slow0.bin", 1000)
        self.assertTrue(download.read_some(1))
        upload, _ = slow.start_upload("/up.bin", bytes(SLOW_SIZE))
        upload.write(bytes(8192))
        info = wait_until(lambda: (lambda info: info["uploads"] and info["downloads"] and info)(admin.info(slow.uid)))
        path, transferred, size, speed = info["downloads"].split("\x1e")
        self.assertEqual(("/slow0.bin", str(SLOW_SIZE)), (path, size))
        self.assertGreater(int(transferred), 1000)
        self.assertGreater(int(speed), 0)
        self.assertEqual(("/up.bin", str(SLOW_SIZE)), tuple(info["uploads"].split("\x1e")[index] for index in (0, 2)))
        wait_until(lambda: (server.status()["downloads"], server.status()["uploads"]) == (1, 1))
        slow.close()
        wait_until(lambda: (server.status()["downloads"], server.status()["uploads"]) == (0, 0))
        self.assertEqual((1, 1), (server.status()["total_downloads"], server.status()["total_uploads"]))

    def test_silent_upload_ends_with_its_user(self):
        """The server must not wait for data of a user who has left."""
        server = self.start_slow()
        slow = self.login(server, "slow")
        upload, _ = slow.start_upload("/up.bin", bytes(SLOW_SIZE))
        upload.write(bytes(100))
        wait_until(lambda: server.status()["uploads"] == 1)
        time.sleep(0.5)     # the server waits for more now
        slow.close()
        wait_until(lambda: server.status()["uploads"] == 0, 3)

    def test_traffic_in_status_file(self):
        server = self.start_server(files={"files/data": bytes(100000)})
        guest = self.login(server)
        guest.download("/data")
        guest.upload("/Uploads/data", bytes(50000))
        wait_until(lambda: (server.status()["downloaded"], server.status()["uploaded"]) == (100000, 50000))

    def test_transfer_limit_of_account(self):
        """wd_transfers_update_queue (transfers.c) ignores the "download limit" of the account."""
        server = self.start_server({"client downloads": 5}, files={"files/data": bytes(SLOW_SIZE)},
                                   limited={"download": 1, "download_limit": 1, "download_speed": SLOW})
        limited = self.login(server, "limited")
        self.assertTrue(limited.start_download("/data").read_some(1))
        self.assertEqual(401, limited.request("GET", "/data", 0, reply=(400, 401)).code)
