"""The tracker on its own, and wired registering with it."""

import base64
import hashlib
import os
import re
import signal
import socket
import struct
import time

import client
from harness import CERTIFICATE, DaemonTestCase, wait_until

SERVER = ("Chat", "wired://127.0.0.1/", "A Server", 64000, "Its description")


def certificate_key():
    """Modulus and public exponent of the key in the test certificate (PKCS#1, DER)."""
    with open(CERTIFICATE) as file:
        pem = re.search("BEGIN RSA PRIVATE KEY-----(.*?)-----END", file.read(), re.DOTALL).group(1)
    data = base64.b64decode(pem)

    def element(position):
        """Return the start and the end of the content of the DER element at `position`."""
        length = data[position + 1]
        position += 2
        if length & 0x80:
            size = length & 0x7f
            length = int.from_bytes(data[position:position + size], "big")
            position += size
        return position, position + length

    position = element(0)[0]
    numbers = []
    for _ in range(3):      # version, modulus, public exponent
        start, position = element(position)
        numbers.append(int.from_bytes(data[start:position], "big"))
    return numbers[1], numbers[2]


def rsa_encrypt(message):
    """RSA with OAEP padding and SHA-1, as wi_rsa_encrypt does it."""
    modulus, exponent = certificate_key()
    size = (modulus.bit_length() + 7) // 8

    def mask(seed, length):
        blocks = b"".join(hashlib.sha1(seed + counter.to_bytes(4, "big")).digest()
                          for counter in range(length // 20 + 1))
        return blocks[:length]

    def xor(first, second):
        return bytes(a ^ b for a, b in zip(first, second))

    block = hashlib.sha1(b"").digest() + bytes(size - len(message) - 42) + b"\x01" + message
    seed = os.urandom(20)
    block = xor(block, mask(seed, len(block)))
    seed = xor(seed, mask(block, 20))
    number = pow(int.from_bytes(b"\x00" + seed + block, "big"), exponent, modulus)
    return number.to_bytes(size, "big")


class TrackerTest(DaemonTestCase):
    def hello(self, tracker):
        connection = self.connect(tracker)
        connection.request("HELLO", reply=200)
        connection.send("CLIENT", "Test/1.0")
        return connection

    def servers(self, tracker):
        with tracker.connect() as connection:
            connection.request("HELLO", reply=200)
            items, _ = connection.request_list("SERVERS", item=720, end=721)
            return [item.named(client.TRACKER_FIELDS) for item in items]

    def register(self, tracker, category=SERVER[0], url=SERVER[1], name=SERVER[2], bandwidth=SERVER[3],
                 description=SERVER[4], reply=700):
        return self.hello(tracker).request("REGISTER", category, url, name, bandwidth, description,
                                           reply=reply).fields[0]

    def send_datagram(self, tracker, data):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender:
            sender.sendto(data, ("127.0.0.1", tracker.port))

    def update(self, tracker, key, *values):
        self.send_datagram(tracker, rsa_encrypt(b"UPDATE " + client.FS.join(map(client.encode, (key,) + values))
                                                + client.EOT))

    def assert_tracker_alive(self, tracker):
        self.servers(tracker)
        tracker.check()

    # The tracker

    def test_hello(self):
        connection = self.connect(self.start_tracker())
        self.assertEqual([], connection.pending)
        connection.send("SERVERS")      # ignored before HELLO
        fields = connection.request("HELLO", reply=200).fields
        self.assertRegex(fields[0], r"^Wired Tracker/")
        self.assertEqual(["1.0", "Test Tracker", "Integration test tracker"], fields[1:4])
        self.assertEqual(5, len(fields))

    def test_categories(self):
        connection = self.hello(self.start_tracker())
        items, _ = connection.request_list("CATEGORIES", item=710, end=711)
        self.assertEqual(["Chat", "Files"], [item.fields[0] for item in items])

    def test_errors(self):
        tracker = self.start_tracker()
        connection = self.hello(tracker)
        connection.request("NOSUCHCOMMAND", reply=501)
        connection.request("REGISTER", "Chat", "wired://127.0.0.1/", reply=503)
        self.assert_tracker_alive(tracker)

    def test_register(self):
        tracker = self.start_tracker()
        self.assertEqual([], self.servers(tracker))
        self.assertRegex(self.register(tracker), "^[0-9a-f]{40}$")
        entry, = self.servers(tracker)
        self.assertEqual(SERVER, (entry["category"], entry["url"], entry["name"], int(entry["bandwidth"]),
                                  entry["description"]))
        self.assertEqual(["0"] * 5, [entry[name] for name in ("users", "guest", "download", "files", "size")])
        # Registering again replaces the entry.
        self.register(tracker, name="Renamed")
        self.assertEqual(["Renamed"], [entry["name"] for entry in self.servers(tracker)])

    def test_unknown_category(self):
        tracker = self.start_tracker()
        self.register(tracker, category="Nonsense")
        self.assertEqual("", self.servers(tracker)[0]["category"])

    def test_wrong_url_is_rewritten(self):
        tracker = self.start_tracker()
        for url in ("wired://192.0.2.1/", "", "nonsense"):
            with self.subTest(url):
                self.register(tracker, url=url)
                self.assertEqual(["wired://127.0.0.1/"], [entry["url"] for entry in self.servers(tracker)])

    def test_strict_lookup(self):
        tracker = self.start_tracker({"strict lookup": "yes"})
        self.register(tracker, url="wired://192.0.2.1/", reply=531)
        self.register(tracker, url="nonsense", reply=503)
        self.assertEqual([], self.servers(tracker))
        self.register(tracker)

    def test_bandwidth_limits(self):
        tracker = self.start_tracker({"min bandwidth": 1000, "max bandwidth": 2000})
        self.register(tracker, bandwidth=999, reply=516)
        self.register(tracker, bandwidth=2001, reply=516)
        self.register(tracker, bandwidth=1500)

    def test_second_server_from_same_address(self):
        tracker = self.start_tracker()
        self.register(tracker, url="wired://127.0.0.1:2100/")
        self.register(tracker, url="wired://127.0.0.1:2200/", reply=530)
        tracker = self.start_tracker({"allow multiple": "yes"})
        self.register(tracker, url="wired://127.0.0.1:2100/")
        self.register(tracker, url="wired://127.0.0.1:2200/")
        self.assertEqual(2, len(self.servers(tracker)))

    def test_multiple_servers_can_register_again(self):
        """wt_cmd_register (commands.c) looks only at one server of an address, in random order, and adds the
        others again."""
        tracker = self.start_tracker({"allow multiple": "yes"})
        for _ in range(10):
            for port in (2100, 2200):
                self.register(tracker, url="wired://127.0.0.1:%d/" % port)
        self.assertEqual(2, len(self.servers(tracker)))

    def test_banlist(self):
        tracker = self.start_tracker(files={"banlist": "127.0.0.0/8\n"})
        connection = self.connect(tracker)
        connection.request("HELLO", reply=511)
        connection.wait_closed()

    def test_default_banlist(self):
        tracker = self.start_tracker({"banlist": None}, files={"banlist": "127.0.0.1\n"})
        self.connect(tracker).request("HELLO", reply=511)

    def test_missing_banlist(self):
        tracker = self.start_tracker({"banlist": None})
        os.remove(tracker.path("banlist"))
        for _ in range(3):
            self.assert_tracker_alive(tracker)
        self.assertNotIn("Error: ", tracker.log())
        tracker.write("banlist", "127.0.0.1\n")
        self.connect(tracker).request("HELLO", reply=511)

    def test_unreadable_banlist(self):
        tracker = self.start_tracker({"banlist": "folder"})
        os.mkdir(tracker.path("folder"))
        for _ in range(3):
            self.assert_tracker_alive(tracker)
        self.assertEqual(1, tracker.log().count("Could not read folder: Is a directory"), tracker.log_tail())

    def test_default_lookup(self):
        """Without the setting, a server must not be able to register under the name of another one."""
        tracker = self.start_tracker({"lookup": None, "strict lookup": "yes"})
        connection = self.hello(tracker)
        connection.request("REGISTER", "Chat", "wired://no-such-host.invalid/", "Name", 64000, "", reply=531)

    def test_default_name(self):
        connection = self.connect(self.start_tracker({"name": None, "description": None}))
        self.assertEqual(["Wired Tracker"] * 2, connection.request("HELLO", reply=200).fields[2:4])

    def test_servers_survive_restart(self):
        tracker = self.start_tracker()
        self.register(tracker, description="ü" * 100)
        before = self.servers(tracker)
        tracker.restart()
        self.assertEqual(before, self.servers(tracker))

    def test_long_values_survive_restart(self):
        tracker = self.start_tracker()
        self.register(tracker, name="n" * 5000, description="d" * 5000)
        tracker.restart()
        entry, = self.servers(tracker)
        self.assertEqual(("n" * 255, "d" * 255), (entry["name"], entry["description"]))

    def test_dates_in_the_servers_file(self):
        """Other versions read them as well. 0 stands for never."""
        tracker = self.start_tracker()

        def dates():
            with open(tracker.path("servers"), "rb") as file:
                return struct.unpack_from("dd", file.read(), 8 + 48)

        def is_now(date):
            return abs(date - time.time()) < 20

        key = self.register(tracker)
        updated, registered = dates()
        self.assertEqual((0.0, True), (updated, is_now(registered)))
        self.update(tracker, key, 12, 1, 1, 0, 0)
        wait_until(lambda: self.servers(tracker)[0]["users"] == "12")
        tracker.restart()
        self.assertEqual((True, True), tuple(map(is_now, dates())))
        # The update before the restart still counts.
        self.update(tracker, key, 13, 1, 1, 0, 0)
        wait_until(lambda: self.servers(tracker) == [])

    def test_set_clock(self):
        """The servers that are listed do not depend on it."""
        trackers = [self.start_tracker({"min update time": limit}, start=False) for limit in (300, 1)]
        for tracker, hours in zip(trackers, (2, -2)):
            set_clock = self.start_with_clock(tracker)
            self.register(tracker)
            set_clock(hours)
        started = time.monotonic()
        wait_until(lambda: self.servers(trackers[1]) == [], timeout=75)     # the tracker looks once a minute
        time.sleep(max(0, started + 65 - time.monotonic()))
        self.assertEqual(1, len(self.servers(trackers[0])))

    def test_damaged_servers_file(self):
        for content in (b"", b"WTSV", b"nonsense", b"WTSV\x01\x00\x00\x00" + b"\xff" * 5000):
            with self.subTest(content[:8]):
                self.assert_tracker_alive(self.start_tracker(files={"servers": content}))

    # Updates by UDP

    def test_update(self):
        tracker = self.start_tracker()
        key = self.register(tracker)
        self.update(tracker, key, 12, 1, 1, 345, 5 * 1024 ** 4)
        entry = wait_until(lambda: [entry for entry in self.servers(tracker) if entry["users"] == "12"])[0]
        self.assertEqual(("1", "1", "345", str(5 * 1024 ** 4)),
                         (entry["guest"], entry["download"], entry["files"], entry["size"]))

    def test_too_frequent_update_removes_the_server(self):
        for config in ({}, {"max update time": None}):
            with self.subTest(config):
                tracker = self.start_tracker(config)
                key = self.register(tracker)
                self.update(tracker, key, 12, 1, 1, 0, 0)
                wait_until(lambda: self.servers(tracker)[0]["users"] == "12")
                self.update(tracker, key, 13, 1, 1, 0, 0)
                wait_until(lambda: self.servers(tracker) == [])
                self.assert_tracker_alive(tracker)

    def test_hostile_datagrams(self):
        tracker = self.start_tracker()
        key = self.register(tracker)
        for data in (b"", b"x", b"UPDATE " + key.encode(), os.urandom(256), os.urandom(9000), bytes(256),
                     b"\xff" * 256):
            self.send_datagram(tracker, data)
        for text in (b"", b"\x04", b"UPDATE", b"UPDATE \x04", b"UPDATE x\x1c1\x1c1\x1c1\x1c1\x1c1\x04", b"\x00" * 50,
                     b"\xff\xfe" * 50, b"UPDATE " + b"\x1c" * 100):
            self.send_datagram(tracker, rsa_encrypt(text))
        self.assert_tracker_alive(tracker)
        self.assertEqual("0", self.servers(tracker)[0]["users"])
        self.update(tracker, key, 1, "-1", "x", "99999999999999999999", "")
        wait_until(lambda: self.servers(tracker)[0]["users"] == "1")
        self.assert_tracker_alive(tracker)

    # Hostile clients

    def test_hostile_messages(self):
        tracker = self.start_tracker()
        for data in (b"\x04", b" \x04", b"HELLO\x04" * 50, b"\x1c\x1d\x1e\x04", b"\xff\xfe\x00\x04", b"SERVERS \x04",
                     b"CLIENT\x04", b"HELLO\x04CLIENT\x04", b"HELLO\x04REGISTER " + b"\x1c" * 4 + b"\x04",
                     b"HELLO\x04REGISTER \xff\x1c\xff://\xff\x1c\xff\x1c-1\x1c\xff\x04",
                     b"HELLO\x04REGISTER a\x1cwired://127.0.0.1:99999999/\x1cn\x1c99999999999\x1cd\x04"):
            with self.subTest(data[:30]):
                with tracker.connect() as connection:
                    connection.send_raw(data)
                self.assert_tracker_alive(tracker)

    def test_half_open_connections(self):
        tracker = self.start_tracker()
        for _ in range(10):
            raw = socket.create_connection(("127.0.0.1", tracker.port), 5)
            self.addCleanup(raw.close)
        raw.sendall(b"GET / HTTP/1.0\r\n\r\n")
        self.assert_tracker_alive(tracker)

    def test_stop(self):
        tracker = self.start_tracker()
        self.hello(tracker)
        self.assertEqual(0, tracker.stop(signal.SIGTERM))
        for name in ("trackerd.pid", "trackerd.status"):
            self.assertFalse(os.path.exists(tracker.path(name)), name)

    def test_reload(self):
        tracker = self.start_tracker()
        tracker.settings["name"] = "Renamed"
        tracker.write_config()
        tracker.send_signal(signal.SIGHUP)

        def renamed():
            with tracker.connect() as connection:
                return connection.request("HELLO", reply=200).fields[2] == "Renamed"
        wait_until(renamed)

    def test_reload_with_broken_config(self):
        tracker = self.start_tracker()
        config = tracker.read(tracker.config_path).replace("name = ", "name = New ", 1)
        tracker.write(tracker.config_path, config + "user = no-such-user\n")
        tracker.send_signal(signal.SIGHUP)
        tracker.wait_log("Keeping the previous settings")
        with tracker.connect() as connection:
            self.assertFalse(connection.request("HELLO", reply=200).fields[2].startswith("New "))
        tracker.check()

    # wired and trackerd together

    def start_both(self):
        tracker = self.start_tracker()
        server = self.start_server({
            "register": "yes", "tracker": "wiredtracker://127.0.0.1:%d/Chat" % tracker.port,
            "url": "wired://127.0.0.1/", "bandwidth": 123456, "index": "files.index"})
        server.wait_log("Registered with the tracker")
        return tracker, server

    def test_wired_registers(self):
        """The server registers when it starts and sends its totals by UDP."""
        tracker, _ = self.start_both()
        entry = wait_until(lambda: [entry for entry in self.servers(tracker) if entry["guest"] == "1"])[0]
        self.assertEqual(("Chat", "wired://127.0.0.1/", "Test Server", "123456", "Integration test", "1"),
                         tuple(entry[name] for name in ("category", "url", "name", "bandwidth", "description",
                                                        "download")))

    def test_wired_registers_again_on_usr1(self):
        tracker, server = self.start_both()
        guest = self.login(server)
        guest.sync()
        server.wait_log("Indexed ")
        server.send_signal(signal.SIGUSR1)
        server.wait_log("Registered with the tracker", count=2)
        entry = wait_until(lambda: [entry for entry in self.servers(tracker) if entry["users"] == "1"])[0]
        self.assertEqual(("3", "26"), (entry["files"], entry["size"]))
        self.assert_alive(server)
        self.assert_tracker_alive(tracker)

    def test_wired_resolves_trackers_in_the_background(self):
        """A name server that doesn't answer must not hold up signals, and the name is tried again later."""
        name = "x" * 64 + ".invalid"        # too long, so that nobody has to be asked
        server = self.start_server({"register": "yes", "tracker": "wiredtracker://%s/" % name})
        for count in (1, 2):
            server.wait_log('Could not resolve "%s"' % name, count)
            self.assertEqual(["Registering with trackers", "Could not resolve"] * count,
                             re.findall("Registering with trackers|Could not resolve", server.log()))
            server.send_signal(signal.SIGUSR1)
        self.assert_alive(server)

    def test_wired_without_tracker(self):
        """A tracker that is down, refuses or talks nonsense does not disturb the server."""
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)
        banned = self.start_tracker(files={"banlist": "127.0.0.1\n"})
        ports = [1, listener.getsockname()[1], banned.port]
        for port in ports:
            with self.subTest(port):
                server = self.start_server({"register": "yes", "tracker": "wiredtracker://127.0.0.1:%d/" % port})
                server.wait_log("Trying 127.0.0.1")
                self.assert_alive(server)
