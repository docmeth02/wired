"""Limits of the tracker, and forged or repeated datagrams."""

import os
import socket
import stat
import time

import client
import test_tracker
from harness import DaemonTestCase, wait_until
from test_tracker import rsa_encrypt


class TrackerHardeningTest(DaemonTestCase):
    # Deriving from TrackerTest would run its tests again.
    hello = test_tracker.TrackerTest.hello
    servers = test_tracker.TrackerTest.servers
    register = test_tracker.TrackerTest.register
    send_datagram = test_tracker.TrackerTest.send_datagram
    update = test_tracker.TrackerTest.update
    assert_tracker_alive = test_tracker.TrackerTest.assert_tracker_alive

    def datagram(self, key, *values):
        return rsa_encrypt(b"UPDATE " + client.FS.join(map(client.encode, (key,) + values)) + client.EOT)

    def test_repeated_datagram_is_ignored(self):
        """Someone who recorded an update must not get the server deleted."""
        tracker = self.start_tracker()
        key = self.register(tracker)
        data = self.datagram(key, 12, 1, 1, 0, 0)
        for _ in range(5):
            self.send_datagram(tracker, data)
        wait_until(lambda: self.servers(tracker)[0]["users"] == "12")
        time.sleep(0.2)
        self.assertEqual(1, len(self.servers(tracker)))

    def test_datagrams_get_no_answer(self):
        tracker = self.start_tracker()
        key = self.register(tracker)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender:
            sender.settimeout(0.5)
            for data in (b"x", self.datagram("0" * 40, 1, 1, 1, 1, 1), self.datagram(key, 1, 1, 1, 1, 1),
                         rsa_encrypt(b"HELLO\x04"), rsa_encrypt(b"SERVERS\x04")):
                sender.sendto(data, ("127.0.0.1", tracker.port))
            with self.assertRaises(socket.timeout):
                sender.recv(100)
        self.assert_tracker_alive(tracker)

    def test_nul_bytes(self):
        tracker = self.start_tracker()
        key = self.register(tracker, name=b"A\x00 Server", description=b"with\x00NUL")
        entry, = self.servers(tracker)
        self.assertEqual(("A Server", "withNUL"), (entry["name"], entry["description"]))
        self.update(tracker, key, b"1\x002", 1, 1, 0, 0)
        self.update(tracker, key, 34, 1, 1, 0, 0)
        wait_until(lambda: self.servers(tracker)[0]["users"] == "34")

    def test_servers_of_an_address_are_limited(self):
        tracker = self.start_tracker({"allow multiple": "yes", "client servers": 3})
        for port in (2100, 2200, 2300):
            self.register(tracker, url="wired://127.0.0.1:%d/" % port)
        self.register(tracker, url="wired://127.0.0.1:2400/", reply=516)
        self.register(tracker, url="wired://127.0.0.1:2300/", name="Again")
        self.assertEqual(3, len(self.servers(tracker)))

    def test_all_servers_are_limited(self):
        tracker = self.start_tracker({"allow multiple": "yes", "total servers": 2})
        for port in (2100, 2200):
            self.register(tracker, url="wired://127.0.0.1:%d/" % port)
        self.register(tracker, url="wired://127.0.0.1:2300/", reply=516)

    def test_fields_are_limited(self):
        tracker = self.start_tracker()
        self.register(tracker, name="ü" * 5000, description="line\nbreak\x07")
        entry, = self.servers(tracker)
        self.assertEqual(("ü" * 127, "line break "), (entry["name"], entry["description"]))
        for url in ("http://127.0.0.1/", "file://127.0.0.1/etc", "wired://127.0.0.1/" + "x" * 5000):
            with self.subTest(url[:20]):
                self.register(tracker, url=url)
                self.assertEqual("wired://127.0.0.1/", self.servers(tracker)[0]["url"])

    def test_category_is_limited(self):
        """Without a list of categories the tracker accepts any."""
        tracker = self.start_tracker({"categories": "missing"})
        self.register(tracker, category="line\nbreak\x07" + "x" * 5000)
        category = self.servers(tracker)[0]["category"]
        self.assertTrue(category.startswith("line break xxx"), category[:20])
        self.assertLess(len(category), 256)

    def test_updates_survive_a_restart(self):
        """The time of the last update decides whether a server is still listed."""
        tracker = self.start_tracker()
        key = self.register(tracker)
        self.update(tracker, key, 12, 1, 1, 0, 0)
        wait_until(lambda: self.servers(tracker)[0]["users"] == "12")
        tracker.restart()
        self.assertEqual("12", self.servers(tracker)[0]["users"])

    def test_datagrams_of_an_address_are_limited(self):
        """Each one costs a decryption in the only thread that receives them."""
        tracker = self.start_tracker()
        key = self.register(tracker)
        forged, genuine = rsa_encrypt(b"x"), self.datagram(key, 12, 1, 1, 0, 0)
        for _ in range(200):
            self.send_datagram(tracker, forged)
        self.send_datagram(tracker, genuine)
        time.sleep(1.1)
        self.assertNotEqual("12", self.servers(tracker)[0]["users"])

        def updated():
            # on a busy machine, the tracker may still be reading the others
            self.send_datagram(tracker, genuine)
            return self.servers(tracker)[0]["users"] == "12"
        wait_until(updated)

    def test_connections_are_limited(self):
        tracker = self.start_tracker({"client connections": 2})
        for _ in range(2):
            self.hello(tracker)
        with self.assertRaises(OSError):
            tracker.connect()

    def test_mode_of_servers_file(self):
        tracker = self.start_tracker(files={"servers": ""})
        os.chmod(tracker.path("servers"), 0o644)
        self.register(tracker)
        self.assertEqual(0o600, stat.S_IMODE(os.stat(tracker.path("servers")).st_mode))
