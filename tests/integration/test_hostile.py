"""Hostile and broken clients. The server must survive all of them."""

import os
import socket
import time
import unittest

import client
from client import EOT, FS
from harness import ALL_PRIVILEGES, DaemonTestCase, wait_until

# All commands with a valid set of arguments.
COMMANDS = {
    "BAN": (0, "x"), "BANNER": (), "BROADCAST": ("x",), "CLEARNEWS": (), "CLIENT": ("x",),
    "COMMENT": ("/readme.txt", "x"), "CREATEGROUP": ("g",), "CREATEUSER": ("u", "", ""), "DECLINE": (1,),
    "DELETE": ("/missing",), "DELETEGROUP": ("g",), "DELETEUSER": ("u",), "EDITGROUP": ("g",), "EDITUSER": ("u",),
    "FOLDER": ("/new",), "GET": ("/readme.txt", 0), "GROUPS": (), "HELLO": (), "ICON": (1, "x"), "INFO": (1,),
    "INVITE": (1, 1), "JOIN": (1,), "KICK": (0, "x"), "LEAVE": (1,), "LIST": ("/",), "LISTRECURSIVE": ("/",),
    "ME": (1, "x"), "MOVE": ("/missing", "/x"), "MSG": (1, "x"), "NEWS": (), "NICK": ("x",), "PASS": ("",),
    "PING": (), "POST": ("x",), "PRIVCHAT": (), "PRIVILEGES": (), "PUT": ("/new", 0, ""), "READGROUP": ("g",),
    "READUSER": ("u",), "SAY": (1, "x"), "SEARCH": ("x",), "STAT": ("/readme.txt",), "STATUS": ("x",),
    "TOPIC": (1, "x"), "TYPE": ("/folder", 1), "USER": ("x",), "USERS": (), "WHO": (1,),
}
# These crash the server with too few arguments and have tests of their own.
CRASH_WITHOUT_ARGUMENT = {("CLIENT", 0), ("SAY", 1), ("ME", 1), ("TOPIC", 1)}

NUMBERS = ("", "-1", "0", "0x10", "1e9", "99999999999999999999", "18446744073709551615", "4294967296", "2147483647",
           "-9223372036854775808", " 1", "1 ", "abc")


class HostileTest(DaemonTestCase):
    def assert_survives(self, server, data, login=None):
        """Send raw data on a new connection; the server may answer or hang up, but not die."""
        with server.connect() as connection:
            if login:
                connection.login(*login)
            try:
                connection.send_raw(data)
                connection.sync(timeout=0.5)
            except (client.ProtocolError, OSError):
                pass
        self.assert_alive(server)

    def assert_survives_all(self, server, messages):
        """Like assert_survives, for messages without an answer: all connections share one timeout."""
        connections = []
        for login in (False, True):
            for data in messages:
                connection = self.connect(server)
                if login:
                    connection.login()
                connection.send_raw(data)
                connections.append(connection)
        deadline = time.monotonic() + 1
        for connection in connections:
            try:
                connection.sync(timeout=max(0.01, deadline - time.monotonic()))
            except (client.ProtocolError, OSError):
                pass
        self.assert_alive(server)

    # Messages

    def test_malformed_messages(self):
        server = self.start_server()
        for data in (EOT, b" " + EOT, FS + EOT, b"\x1c\x1d\x1e" * 10 + EOT, EOT * 100, b"\n" + EOT, b"HELLO \x1c\x1c" + EOT,
                     b"\x00" + EOT, b"\x00\x00\x00\x00", b"\xff" * 100 + EOT, os.urandom(5000), b"%s%n%@%d" + EOT,
                     b"HELLO", b"SAY 1", b"GET / HTTP/1.1\r\nHost: x\r\n\r\n", b"%x" % 0 * 1000 + EOT):
            for login in (None, ("guest",)):
                with self.subTest(data[:20], login=login):
                    self.assert_survives(server, data, login)

    def test_oversized_messages(self):
        """Up to 256 KB of a message are kept; then the server hangs up."""
        server = self.start_server()
        for data in (b"x" * 300000, b"SAY 1" + FS + b"x" * 2000000 + EOT, b"NICK " + FS * 250000 + EOT,
                     (b"SAY 1" + FS + b"x" * 100 + EOT) * 3000):
            for login in (None, ("guest",)):
                with self.subTest(data[:6], login=login):
                    self.assert_survives(server, data, login)

    def test_oversized_message_closes_connection(self):
        server = self.start_server()
        guest = self.login(server)
        try:
            guest.send_raw(b"x" * 300000)
        except OSError:
            pass
        guest.wait_closed()
        self.assert_alive(server)

    def test_fragmented_and_joined_commands(self):
        guest = self.login(self.start_server())
        for byte in b"SAY 1\x1cslow" + EOT:
            guest.send_raw(bytes([byte]))
        self.assertEqual("slow", guest.wait_for(300).fields[2])
        guest.send_raw(b"".join(b"SAY 1\x1c%d" % number + EOT for number in range(300)))
        self.assertEqual([str(number) for number in range(300)],
                         [guest.wait_for(300).fields[2] for _ in range(300)])

    def test_missing_arguments(self):
        """Every command with 0 to all arguments, and with empty ones."""
        server = self.start_server(tester=ALL_PRIVILEGES)
        for command, arguments in COMMANDS.items():
            for count in range(len(arguments) + 1):
                if (command, count) in CRASH_WITHOUT_ARGUMENT:
                    continue
                for values in {arguments[:count], ("",) * count}:
                    with self.subTest(command, arguments=values):
                        for login in (None, ("tester",)):
                            with server.connect() as connection:
                                if login:
                                    connection.login(*login)
                                else:
                                    connection.hello()
                                if command != "DELETE" or values != ("",):      # see test_delete_root
                                    connection.exchange(command, *values)
                                server.check()
        self.assert_alive(server)

    def check_missing_argument(self, command, *arguments, login=True):
        server = self.start_server(tester=ALL_PRIVILEGES)
        connection = self.connect(server)
        connection.login("tester") if login else connection.hello()
        try:
            codes = connection.codes(command, *arguments)
        except client.ProtocolError:
            codes = None
        self.assert_alive(server)
        self.assertEqual([503], codes)

    @unittest.expectedFailure
    def test_client_without_version(self):
        """The entry for CLIENT in wd_commands[] (commands.c) allows 0 arguments: crash, even without a login."""
        self.check_missing_argument("CLIENT", login=False)

    @unittest.expectedFailure
    def test_say_without_text(self):
        """The entry for SAY in wd_commands[] (commands.c) allows 1 argument, wd_cmd_say reads 2: crash."""
        self.check_missing_argument("SAY", 1)

    @unittest.expectedFailure
    def test_me_without_text(self):
        """The entry for ME in wd_commands[] (commands.c) allows 1 argument, wd_cmd_me reads 2: crash."""
        self.check_missing_argument("ME", 1)

    @unittest.expectedFailure
    def test_topic_without_text(self):
        """The entry for TOPIC in wd_commands[] (commands.c) allows 1 argument, wd_cmd_topic reads 2: crash."""
        self.check_missing_argument("TOPIC", 1)

    def test_too_many_arguments(self):
        server = self.start_server(tester=ALL_PRIVILEGES)
        tester = self.login(server, "tester")
        for command, arguments in COMMANDS.items():
            with self.subTest(command):
                tester.exchange(command, *arguments, *["x"] * 100)
                server.check()
        self.assert_alive(server)

    # Text

    def check_text(self, value):
        """Use a value in every field that takes text."""
        server = self.start_server(tester=ALL_PRIVILEGES)
        tester = self.login(server, "tester")
        for command, arguments in (
                ("NICK", ()), ("STATUS", ()), ("ICON", (5,)), ("SAY", (1,)), ("ME", (1,)), ("MSG", (tester.uid,)),
                ("BROADCAST", ()), ("TOPIC", (1,)), ("POST", ()), ("COMMENT", ("/readme.txt",)), ("READUSER", ()),
                ("CREATEUSER", ()), ("DELETEUSER", ()), ("LIST", ()), ("STAT", ()), ("GET", ()), ("PUT", ()),
                ("KICK", (4711,)), (value, ())):
            with self.subTest(command):
                tester.exchange(command, *arguments, value, *{"GET": (0,), "PUT": (0, value)}.get(command, ()))
                self.assert_alive(server)
        with self.subTest("FOLDER"):
            tester.exchange("FOLDER", b"/" + value)
            tester.list("/", recursive=True)
        with self.subTest("NEWS"):
            tester.request_list("NEWS", item=320, end=321)
            tester.stat("/readme.txt")
        with self.subTest("USER"):
            with server.connect() as connection:
                connection.hello()
                connection.send("CLIENT", value)
                connection.send("USER", value)
                self.assert_error(510, connection, "PASS", value)
        self.assert_alive(server)

    def test_invalid_utf8(self):
        self.check_text(b"\xff\xfe\xc3\x28 \xed\xa0\x80")

    def test_nul_bytes(self):
        """The server does not find the end of a message behind a NUL, so each one needs its own connection."""
        self.assert_survives_all(self.start_server(), [
            client.encode(command) + data + EOT
            for command in ("NICK ", "SAY 1\x1c", "POST ", "LIST /", "LIST /..", "GET /readme.txt\x1c0", "SEARCH ",
                            "USER ", "PASS ", "")
            for data in (b"\x00", b"a\x00b", b"\x00" * 5000)])

    def test_separators_and_control_characters(self):
        self.check_text(b"a\x1db\x1ec\r\n\x07\x1b[31m:|")

    def test_format_characters(self):
        self.check_text(b"%s%n%@%d%m%1000000d")

    def test_long_text(self):
        self.check_text(b"x" * 20000)

    @unittest.expectedFailure
    def test_search_with_invalid_utf8(self):
        """wd_files_name_matches_query (files.c) does not check the result of CFStringCreateWithCString: crash."""
        server = self.start_server()
        self.assert_survives(server, b"SEARCH \xff\xfe" + EOT, ("guest",))

    # Numbers

    def test_numbers(self):
        server = self.start_server(tester=ALL_PRIVILEGES)
        tester = self.login(server, "tester")
        self.login(server)
        for command, before, after in (
                ("INFO", (), ()), ("WHO", (), ()), ("SAY", (), ("x",)), ("JOIN", (), ()), ("LEAVE", (), ()),
                ("INVITE", (1,), ()), ("DECLINE", (), ()), ("ICON", (), ()), ("TYPE", ("/folder",), ()),
                ("MSG", (), ("x",)), ("LIST", (), ())):
            for number in NUMBERS:
                with self.subTest(command, number=number):
                    tester.exchange(command, *before, number, *after)
                    server.check()
        self.assert_alive(server)

    @unittest.expectedFailure
    def test_smallest_integer_as_id(self):
        """wi_hash_int (wi-base.c) negates -2147483648, to which the id 2147483648 is converted."""
        server = self.start_server()
        self.require_sanitizer(server)
        self.assert_error(512, self.login(server), "INFO", 2147483648)
        self.assert_alive(server)

    def test_download_offsets(self):
        server = self.start_server({"client downloads": 0})
        guest = self.login(server)
        for number in NUMBERS + ("14", "9223372036854775807"):
            with self.subTest(number):
                received = guest.download("/readme.txt", number)
                self.assertTrue(b"Hello, Wired\n".endswith(received), received)
        self.assert_alive(server)

    def test_upload_sizes(self):
        server = self.start_server({"client uploads": 0})
        guest = self.login(server)
        for index, number in enumerate(NUMBERS):
            with self.subTest(number):
                path = "/Uploads/%d" % index
                guest.send("PUT", path, number, "")
                _, key = guest.wait_transfer(path)
                with client.TransferConnection(server.port + 1, key) as transfer:
                    try:
                        transfer.write(b"x" * 100)
                    except OSError:
                        pass        # the server expected less
                server.check()
        self.assert_alive(server)

    # Paths

    def test_path_traversal(self):
        server = self.start_server(tester=ALL_PRIVILEGES, files={"secret.txt": "secret", "outside/file": "outside"})
        tester = self.login(server, "tester")
        for path in ("..", "../", "/..", "/../secret.txt", "../secret.txt", "/folder/../../secret.txt",
                     "/folder/..", "/./../secret.txt", "//..//secret.txt", "/../outside/file", "/../files/readme.txt",
                     "/folder/../..", "./../secret.txt", server.path("..", "secret.txt")):
            for command in (("LIST", path), ("LISTRECURSIVE", path), ("STAT", path), ("GET", path, 0),
                            ("PUT", path, 1, ""), ("PUT", path + "/new", 1, ""), ("FOLDER", path + "/new"),
                            ("FOLDER", path), ("DELETE", path), ("COMMENT", path, "x"), ("TYPE", path, 2),
                            ("MOVE", path, "/stolen"), ("MOVE", "/readme.txt", path),
                            ("MOVE", "/readme.txt", path + "/new")):
                with self.subTest(command):
                    self.assert_error(520, tester, *command)
        self.assertEqual("secret", server.read("secret.txt"))
        self.assertEqual("outside", server.read("outside/file"))
        self.assertEqual("Hello, Wired\n", server.read("files/readme.txt"))
        self.assertEqual({"files", "outside"}, {name for name in os.listdir(server.root)
                                                if os.path.isdir(server.path(name))})
        self.assert_alive(server)

    def test_path_traversal_with_nul_bytes(self):
        """The server does not answer these; all connections wait at the same time."""
        server = self.start_server(tester=ALL_PRIVILEGES, files={"secret.txt": "secret"})
        connections = []
        for path in ("..\x00/secret.txt", "/..\x00", "/../secret.txt\x00"):
            for command in (("LIST", path), ("STAT", path), ("GET", path, 0), ("PUT", path, 1, ""), ("FOLDER", path),
                            ("DELETE", path), ("COMMENT", path, "x"), ("MOVE", path, "/stolen"),
                            ("MOVE", "/readme.txt", path)):
                connection = self.login(server, "tester")
                connection.send(*command)
                connections.append((command, connection))
        time.sleep(1)
        for command, connection in connections:
            with self.subTest(command):
                try:
                    connection.sync(timeout=0.01)
                except client.ReplyTimeout:
                    pass
                self.assertEqual([], [message for message in connection.pending
                                      if message.code not in (302, 303) and not 500 <= message.code < 600])
        self.assertEqual("secret", server.read("secret.txt"))
        self.assertEqual("Hello, Wired\n", server.read("files/readme.txt"))
        self.assertFalse(os.path.exists(server.path("files/stolen")))
        self.assert_alive(server)

    def test_absolute_paths_stay_inside(self):
        """Paths are always relative to the files folder, whatever they look like."""
        server = self.start_server(tester=ALL_PRIVILEGES, files={"secret.txt": "secret"})
        tester = self.login(server, "tester")
        for path in (server.path("secret.txt"), "/etc/passwd", "~/", "secret.txt", "/%2e%2e/secret.txt",
                     "/...", "\\..\\secret.txt"):
            with self.subTest(path):
                self.assert_error(520, tester, "STAT", path)

    @unittest.expectedFailure
    def test_path_with_user_name(self):
        """wi_mutable_string_expand_tilde_in_path (wi-string.c) changes an immutable string for "~name": crash."""
        server = self.start_server()
        connection = self.login(server)
        try:
            connection.exchange("STAT", "~root/")
        except (client.ProtocolError, OSError):
            pass
        self.assert_alive(server)

    @unittest.expectedFailure
    def test_string_that_fills_its_buffer(self):
        """_wi_string_grow (wi-string.c) allocates 2^n - 1 bytes without counting the final NUL: a string of exactly
        that length writes behind its buffer. No login is needed."""
        server = self.start_server()
        self.require_sanitizer(server)
        with server.connect() as connection:
            connection.send_raw(b"x" * 2047)
            time.sleep(0.5)
        self.assert_alive(server)

    @unittest.expectedFailure
    def test_deep_path(self):
        """The same error of _wi_string_grow: a path is joined character by character and meets every length."""
        server = self.start_server()
        self.require_sanitizer(server)
        connection = self.login(server)
        try:
            connection.exchange("LIST", "/x" * 2000)
        except (client.ProtocolError, OSError):
            pass
        self.assert_alive(server)

    def test_long_paths(self):
        server = self.start_server(tester=ALL_PRIVILEGES)
        tester = self.login(server, "tester")
        for path in ("/" + "x" * 300, "/" * 5000, "/folder" + "/" * 2000 + "inner.txt"):
            for command in (("LIST", path), ("STAT", path), ("GET", path, 0), ("PUT", path, 0, ""), ("FOLDER", path),
                            ("MOVE", "/readme.txt", path), ("COMMENT", path, "x"), ("TYPE", path, 2)):
                with self.subTest(command[0], path=path[:10]):
                    tester.exchange(*command)
                    server.check()
        self.assert_alive(server)

    @unittest.expectedFailure
    def test_delete_root(self):
        """wd_cmd_delete (commands.c) accepts "/" and deletes the files folder itself if its setting is absolute."""
        server = self.start_server(start=False, tester=ALL_PRIVILEGES)
        server.settings["files"] = server.path("files")
        server.write_config()
        server.start()
        self.login(server, "tester").exchange("DELETE", "/")
        self.assertTrue(os.path.exists(server.file("readme.txt")))

    # Connections

    def test_connections_without_tls(self):
        server = self.start_server()
        for port in (server.port, server.port + 1):
            for data in (b"", b"HELLO\x04", os.urandom(500), b"\x16\x03\x01\xff\xff" + b"x" * 100, b"\x80\x2e\x01\x00\x02"):
                with self.subTest(port=port - server.port, data=data[:5]):
                    with socket.create_connection(("127.0.0.1", port), 5) as raw:
                        raw.sendall(data)
            self.assert_alive(server)

    def test_half_open_connections(self):
        """Connections that never finish the handshake do not keep others from being served."""
        server = self.start_server()
        for port in (server.port, server.port + 1):
            for number in range(20):
                raw = socket.create_connection(("127.0.0.1", port), 5)
                self.addCleanup(raw.close)
                if number % 2:
                    raw.sendall(b"\x16\x03\x01\x02")        # the beginning of a ClientHello
        self.assert_alive(server)
        self.assertEqual(b"Hello, Wired\n", self.login(server).download("/readme.txt"))

    def test_idle_connections_without_login(self):
        server = self.start_server()
        connections = [self.connect(server) for _ in range(10)]
        for connection in connections[5:]:
            connection.hello()
        idle_transfer = client.Connection(server.port + 1)
        self.addCleanup(idle_transfer.close)
        self.assert_alive(server)

    def test_disconnect_at_every_stage(self):
        server = self.start_server()
        stages = (
            lambda connection: None,
            lambda connection: connection.send_raw(b"HEL"),
            lambda connection: connection.send("HELLO"),
            lambda connection: (connection.hello(), connection.send("USER", "guest"), connection.send("PASS", "")),
            lambda connection: (connection.login(), connection.send_raw(b"SAY 1")),
            lambda connection: (connection.login(), connection.send("LISTRECURSIVE", "/")),
            lambda connection: (connection.login(), connection.send("GET", "/readme.txt", 0)),
        )
        for number, stage in enumerate(stages):
            for method in ("close", "reset"):
                with self.subTest(stage=number, method=method):
                    connection = server.connect()
                    stage(connection)
                    getattr(connection, method)()
                    self.assert_alive(server)
        wait_until(lambda: server.status()["users"] == 0)

    def test_disconnect_during_transfer(self):
        size = 3000000
        server = self.start_server(files={"files/data": bytes(size)}, tester=dict(
            ALL_PRIVILEGES, download_speed=200000, upload_speed=200000))
        for upload in (False, True):
            for control_first in (False, True):
                for method in ("close", "reset"):
                    with self.subTest(upload=upload, control_first=control_first, method=method):
                        tester = server.connect().login("tester")
                        if upload:
                            transfer, _ = tester.start_upload("/up-%s-%s" % (control_first, method), bytes(size))
                            transfer.write(bytes(30000))
                        else:
                            transfer = tester.start_download("/data")
                            transfer.read_some(30000)
                        for connection in (tester, transfer) if control_first else (transfer, tester):
                            getattr(connection, method)()
                        wait_until(lambda: (server.status()["downloads"], server.status()["uploads"]) == (0, 0))
                        self.assert_alive(server)

    def assert_chat_works(self, server, *connections):
        """What the first connection says reaches all of them within 3 s."""
        connections[0].send("SAY", 1, "still there?")
        for connection in connections:
            connection.wait_for(300, timeout=3, match=lambda message: message.fields[2] == "still there?")
        server.check()

    def test_incomplete_command_does_not_block_others(self):
        server = self.start_server()
        first, second, attacker = (self.login(server) for _ in range(3))
        attacker.send_raw(b"SA")
        time.sleep(0.5)
        self.assert_chat_works(server, first, second)

    @unittest.expectedFailure
    def test_client_that_does_not_read_does_not_block_others(self):
        """wd_broadcast (server.c) writes to one user after the other without a time limit."""
        server = self.start_server()
        first, second, _attacker = (self.login(server) for _ in range(3))
        try:
            for _ in range(20):     # more than the socket buffers of the attacker hold
                first.send("SAY", 1, "x" * 200000)
                first.wait_for(300, timeout=3)
                second.wait_for(300, timeout=3)
        except client.ReplyTimeout as error:
            self.fail("chat is blocked: %s" % str(error)[:100])
        self.assert_chat_works(server, first, second)

    def test_command_after_full_read_buffer(self):
        """The server reads 1024 bytes at a time. If a command ends exactly there, the next one is still in the buffer
        of OpenSSL, where select() does not see it."""
        guest = self.login(self.start_server())
        first = b"SAY 1" + FS
        guest.send_raw(first + b"x" * (1023 - len(first)) + EOT + b"PING" + EOT)
        guest.wait_for(202, timeout=3)
