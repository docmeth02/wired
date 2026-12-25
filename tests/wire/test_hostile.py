"""A server that sends malformed and malicious messages."""

import hashlib
import os
import random
import socket
import subprocess
import time

from hostileserver import HELLO, HostileServer
from wiretest import WireTestCase

DATE = "2026-01-01T00:00:00+00:00"
CODES = (200, 201, 202, 300, 301, 302, 303, 304, 305, 306, 307, 308, 309, 310, 311, 320, 321, 322, 330, 331, 332,
         340, 341, 400, 401, 402, 410, 411, 420, 421, 500, 501, 502, 503, 510, 511, 512, 513, 514, 515, 516, 520,
         521, 522, 523, 524, 602)

# These end the connection.
LOGIN_REFUSED = (510, 511)
OTHER_CODES = [code for code in CODES if code not in LOGIN_REFUSED]

# Clears the screen, sets the title, changes colours, writes to the clipboard, 8 bit controls, right to left override.
INJECTION = ("\x1b[2J\x1b]0;PWNED\x07\x1b[31m\x1b]52;c;UFdORUQ=\x07\x9b2J\x90q\x9c\r\b\x7f\x00\x0e\u202e\u2066\u206f\u2028").encode()


class HostileTestCase(WireTestCase):
    def start_connected(self, replies=None, transfer=None, login=True, **options):
        server = HostileServer(replies=replies, transfer=transfer)
        self.addCleanup(server.close)
        wire = self.start_wire(**options)
        if login:
            self.open(wire, server.port)
            wire.expect("Users currently online:")
        else:
            wire.command("/open -l admin -p secret -P %d 127.0.0.1" % server.port)
        return server, wire

    def sync(self, server, wire):
        """Wait until wire has handled everything that the server sent so far."""
        self.marker = getattr(self, "marker", 0) + 1
        # An unknown message is reported in every state, even if there are no users any more.
        server.send((299, "handled %d." % self.marker))
        wire.expect("handled %d." % self.marker)

    def local_files(self):
        """Everything in the home folder except for wire's own files."""
        found = []
        for folder, _, names in os.walk(self.home):
            found += [os.path.relpath(os.path.join(folder, name), self.home) for name in names]
        return sorted(name for name in found if not name.startswith((".wire/", "sanitizer")))

    def folder(self, *paths, data=b"data"):
        """Replies that make a download of /folder find these paths."""
        def stat(arguments):
            if arguments[0] == "/folder":
                return [(402, "/folder", 1, len(paths), DATE, DATE, "", "")]
            return [(402, arguments[0], 0, len(data), DATE, DATE, hashlib.sha1(data).hexdigest(), "")]

        return {"STAT": stat,
                "LISTRECURSIVE": [(410, path, 0, len(data), DATE, DATE) for path in paths] + [(411, "/folder", 0)],
                "GET": lambda arguments: [(400, arguments[0], arguments[1], "key")]}

    @staticmethod
    def sender(data):
        return lambda connection, request: connection.sendall(data)


class HostileTest(HostileTestCase):
    # Messages

    def test_every_number_of_fields(self):
        server, wire = self.start_connected()
        for code in OTHER_CODES:
            for count in range(17):
                for field in (b"", b"1", b"x", b"99999999999999999999999", b"-1"):
                    server.send(b"%d " % code + b"\x1c".join([field] * count) + b"\x04")
            self.sync(server, wire)

    def join(self, server, uid, nick=None):
        server.send((302, 1, uid, 0, 0, 0, nick or "user%d" % uid, "guest", "127.0.0.1", "", "", ""))

    def test_message_window_limit(self):
        server, wire = self.start_connected()
        for uid in range(100, 160):
            self.join(server, uid)
            server.send((305, uid, "hello"))
        self.sync(server, wire)
        self.assertEqual(1, wire.output.count("Too many message windows"))
        # The first conversation goes on, in the second window.
        server.send((305, 100, "still here"))
        self.sync(server, wire)
        wire.type("\x0e")
        wire.expect("still here")
        wire.command("answer")
        self.assertEqual(["100", "answer"], server.wait_command("MSG"))
        # The last window that was opened is the previous one of the first.
        wire.type("\x10\x10")
        wire.expect("private messages with user149")

    def test_invitation_limit(self):
        server, wire = self.start_connected()
        for cid in range(100, 160):
            for _ in range(3):
                server.send((331, cid, 7))
        self.sync(server, wire)
        # The current window is the last chat, which still works.
        wire.command("anyone?")
        self.assertEqual(["149", "anyone?"], server.wait_command("SAY"))
        self.assertEqual([[str(cid)] for cid in range(100, 150)], server.commands("JOIN"))
        # A closed window makes room for another chat.
        wire.command("/close")
        server.wait_command("LEAVE")
        server.send((331, 200, 7))
        server.wait_command("JOIN", 51)
        wire.type("\x0e")
        wire.expect("Too many private chats, ignoring invitations")
        self.assertEqual(1, wire.output.count("Too many private chats"))

    def test_user_limit(self):
        server, wire = self.start_connected()
        for uid in range(100, 5200):
            server.send((310, 1, uid, 0, 0, 0, "user%d" % uid, "guest", "127.0.0.1", "", "", ""))
        self.join(server, 6000, "latecomer")
        self.sync(server, wire)
        self.assertEqual(1, wire.output.count("The user list is full"))
        self.assertNotIn("latecomer", wire.output)
        self.assertIn("5000 users", wire.output)
        # Users who are in the list already can change, and others can take the place of those who leave.
        self.join(server, 100, "renamed")
        server.send((303, 1, 101))
        self.join(server, 6001, "successor")
        self.sync(server, wire)
        self.assertIn("renamed has joined", wire.output)
        self.assertIn("successor has joined", wire.output)

    def test_long_nick_is_cut_off(self):
        server, wire = self.start_connected()
        self.join(server, 100, "x" * 100000)
        self.sync(server, wire)
        self.assertLess(wire.output.count("x"), 5000)

    def test_results_are_displayed_once(self):
        server, wire = self.start_connected(replies={
            "SEARCH": [(420, "/result%d." % number, 0, 1, DATE, DATE) for number in range(20)] + [(421,)] * 50})
        wire.command("/search result")
        wire.command("/ping")
        wire.expect("Ping reply")
        self.assertEqual(1, wire.output.count("result5."))

    def test_refused_login(self):
        for code in LOGIN_REFUSED:
            with self.subTest(code=code):
                server, wire = self.start_connected(replies={"PASS": []}, login=False)
                server.wait_command("PASS")
                server.send((code, "Refused"))
                wire.expect("Login failed")
                wire.expect("Connection to 127.0.0.1 closed")
                wire.sync()

    def test_malformed_messages(self):
        server, wire = self.start_connected()
        for message in (b"\x04", b" \x04", b"300\x04", b"3\x04", b"abc def\x04", b"-300 1\x1c8\x1chi\x04", b"0 \x04",
                        b"99999999999 x\x04", b"300 1\x1c8\x1c\xff\xfe\xc0\x80\xed\xa0\x80\x04", b"300 1\x1c8\x1c\0\x04",
                        b"\x1c\x1d\x1e\x04", b"300  1\x1c8\x1chi\x04"):
            server.send(message)
        self.sync(server, wire)

    def test_random_messages(self):
        server, wire = self.start_connected()
        choice = random.Random(5)
        pieces = [b"1", b"7", b"8", b"", b"\xff", b"\x1b[2J", b"%@%s%n", DATE.encode(), b"/", b"..", b"\xe6\x97\xa5",
                  b"-1", b"18446744073709551615", b"x" * 3000]
        for _ in range(3000):
            fields = [choice.choice(pieces) for _ in range(choice.randrange(17))]
            server.send(b"%d " % choice.choice(OTHER_CODES) + b"\x1c".join(fields) + b"\x04")
        self.sync(server, wire)
        self.assertEqual([], wire.screen.unexpected)

    def test_partial_message_does_not_block(self):
        server, wire = self.start_connected()
        server.send(b"300 1\x1c8\x1cfirst half")
        time.sleep(0.3)
        wire.sync()
        server.send(b", second half\x04")
        wire.expect("first half, second half")

    def test_endless_message(self):
        server, wire = self.start_connected()
        server.send(b"300 1\x1c8\x1c" + b"x" * 500000 + b"\x04")
        self.sync(server, wire)
        try:
            for _ in range(64):
                server.send(b"x" * 65536)
        except OSError:
            pass
        wire.expect("Connection to 127.0.0.1 closed")
        wire.sync()

    def test_long_line(self):
        """Wrapping takes memory and time in proportion to the length of the line."""
        server, wire = self.start_connected(rows=24, columns=40)
        server.send((300, 1, 8, "x" * 900000))
        largest = 0
        while "handled" not in wire.output:
            if largest == 0:
                server.send((299, "handled"))
            largest = max(largest, int(subprocess.run(["ps", "-o", "rss=", "-p", str(wire.process.pid)],
                                                      capture_output=True).stdout))
        self.assertLess(largest, 500000)

    def test_many_fields(self):
        server, wire = self.start_connected()
        server.send(b"300 " + b"\x1c" * 900000 + b"\x04")
        started = time.monotonic()
        self.sync(server, wire)
        self.assertLess(time.monotonic() - started, 10)

    def test_joined_emoji_are_kept(self):
        server, wire = self.start_connected()
        server.send((300, 1, 8, "\U0001f469\u200d\U0001f680"))
        wire.expect("\U0001f469\u200d\U0001f680")

    def test_messages_before_the_login(self):
        for reply in ([(300, 1, 8, "hi")], [(201, 1)], [(400, "/x", 0, "key")], [(200, *HELLO[:3])], [(200,)]):
            with self.subTest(reply=reply):
                server = HostileServer(replies={"HELLO": reply})
                self.addCleanup(server.close)
                wire = self.start_wire()
                wire.command("/open -l admin -p secret -P %d 127.0.0.1" % server.port)
                wire.expect("Connected using")
                time.sleep(0.2)
                wire.command("/close")
                wire.sync()
                self.assertEqual([], server.commands("PASS"))

    # Terminal injection

    def test_control_sequences(self):
        def fields(count, *numbers):
            return [number if number else b"evil" + INJECTION + b"end" for number in
                    list(numbers) + [None] * (count - len(numbers))]

        server, wire = self.start_connected(replies={
            "STAT": [b"402 " + b"\x1c".join(fields(8, None, b"0", b"5")) + b"\x04"],
            "LIST": [b"410 /" + b"\x1c".join(fields(5, None, b"0", b"5")) + b"\x04", b"411 /\x1c0\x04"],
            "SEARCH": [b"420 /" + b"\x1c".join(fields(5, None, b"0", b"5")) + b"\x04", b"421 \x04"],
            "NEWS": [b"320 " + b"\x1c".join(fields(3)) + b"\x04", b"321 \x04"],
            "INFO": [b"308 " + b"\x1c".join(fields(16, b"8", b"0", b"0", b"0")) + b"\x04"]})
        for code, message in ((300, fields(3, b"1", b"8")), (301, fields(3, b"1", b"8")), (305, fields(2, b"8")),
                              (302, fields(11, b"1", b"9", b"0", b"0", b"0")),
                              (304, fields(6, b"9", b"0", b"0", b"0")), (306, fields(3, b"9", b"8")),
                              (309, fields(2, b"8")), (322, fields(3)), (341, fields(6, b"1")),
                              (200, fields(7)), (500, fields(1))):
            server.send(b"%d " % code + b"\x1c".join(message) + b"\x04")
        self.sync(server, wire)
        for command in ("/stat x", "/ls", "/search x", "/news", "/info brutus", "/serverinfo", "/who"):
            wire.command(command)
            wire.sync()
            self.sync(server, wire)
        wire.type("/stat /ev\t\t")
        wire.type("\x15")
        wire.sync()
        self.assertIn("evil", wire.output)
        self.assertEqual([], wire.screen.unexpected)
        for sequence in (b"\x1b]", b"\x1b[31m", b"\x9b2J", b"\xe2\x80\xae", b"\xe2\x81\xa6", b"\x00", b"\x0e", b"\x07PW"):
            self.assertNotIn(sequence, wire.raw)

    def test_control_characters_are_replaced(self):
        """Every kind of text is displayed, with all C0, DEL and C1 characters replaced."""
        controls = "".join(map(chr, [*range(1, 4), *range(5, 9), *range(11, 13), *range(14, 28), 0x7f, *range(0x80, 0xa0), 0x61c, 0x200e, 0x200f,
                                     *range(0x2060, 0x2065)]))
        text = "<" + controls + ">"
        shown = "<" + "\ufffd" * len(controls) + ">"
        server, wire = self.start_connected(replies={
            "NEWS": [(320, "nick", DATE, "news" + text), (321,)],
            "LIST": [(410, "/file" + text, 0, 5, DATE, DATE), (411, "/", 0)],
            "INFO": [(308, 8, 0, 0, 0, "info" + text, "login", "::1", "host", "client", "cipher", 1, DATE, DATE, "", "",
                      "status")]})
        for message, start in (((300, 1, 8, "chat" + text), "chat"), ((301, 1, 8, "action" + text), "action"),
                               ((309, 8, "broadcast" + text), "broadcast"),
                               ((341, 1, "nick", "login", "::1", DATE, "topic" + text), "topic"),
                               ((322, "nick", DATE, "posted" + text), "posted"),
                               ((304, 8, 0, 0, 0, "nick" + text, ""), "nick")):
            with self.subTest(text=start):
                server.send(message)
                wire.expect(start + shown)
        for command, start in (("/news", "news"), ("/ls", "file"), ("/info nick\t", "info")):
            with self.subTest(text=start):
                wire.command(command)
                wire.expect(start + shown)
        server.send((305, 8, "message" + text))
        self.sync(server, wire)
        wire.type("\x0e")   # the next window
        wire.expect("message" + shown)
        wire.type("\x10")
        server.send((200, "app", "1.1", "server" + text, "description" + text, DATE, 1, 1))
        self.sync(server, wire)
        wire.command("/serverinfo")
        wire.expect("server" + shown)
        wire.expect("description" + shown)
        self.assertEqual([], wire.screen.unexpected)

    def test_a_message_cannot_imitate_another(self):
        server, wire = self.start_connected()
        server.send((300, 1, 8, "hello\n12:00 [wire] Forged"))
        wire.expect("Forged")
        wire.expect_screen(lambda lines: any("Forged" in line for line in lines)
                           and not any(line.startswith("12:00 [wire] Forged") for line in lines))

    # Downloads

    def test_paths_stay_in_the_download_folder(self):
        self.write("outside", b"mine")
        paths = ["/folder/../../outside2", "/folder/..", "/folder/.", "/folder//x", "/folder/a/../../../outside3",
                 "/other/file", "/folderx/file", "../up", "outside4", "", "/", "/folder/", "/folder/~/x/..",
                 "/folder/good"]
        _, wire = self.start_connected(replies=self.folder(*paths), transfer=self.sender(b"data"))
        wire.transfer("/get /folder", "Finished directory download")
        self.assertEqual(["Downloads/folder/good", "outside"], self.local_files())
        self.assertEqual(b"data", self.read("Downloads/folder/good"))
        self.assertEqual(b"mine", self.read("outside"))

    def test_local_links_are_not_followed(self):
        os.mkdir(self.path("elsewhere"))
        self.write("mine", b"mine")
        self.write("Downloads/folder/good", b"")
        os.symlink(self.path("elsewhere"), self.path("Downloads/folder/link"))
        os.symlink(self.path("mine"), self.path("Downloads/folder/b.WiredTransfer"))
        os.symlink(self.path("elsewhere/new"), self.path("Downloads/folder/c"))
        server, wire = self.start_connected(replies=self.folder(*["/folder/" + name for name in ("link/a", "b", "c")]),
                                            transfer=self.sender(b"data"))
        wire.transfer("/get /folder", '"/folder/link/a", it could be written outside', '"/folder/b"', '"/folder/c"',
                      "Finished directory download")
        self.assertEqual([], os.listdir(self.path("elsewhere")))
        self.assertEqual(b"mine", self.read("mine"))
        self.assertEqual([], server.transfers)

    def test_names_of_single_files(self):
        def stat(arguments):
            return [(402, answer, 0, 4, DATE, DATE, "", "")]

        _, wire = self.start_connected(replies={"STAT": stat, "GET": lambda arguments: [(400, answer, 0, "key")]},
                                       transfer=self.sender(b"data"))
        for answer in ("/..", "/x/..", "..", ".", "", "/tmp/../../../../evil", "\0", "~/evil"):
            wire.command("/get /x")
            wire.sync()
        time.sleep(0.5)
        wire.sync()
        for name in self.local_files():
            self.assertTrue(name.startswith("Downloads/"), name)
        self.assertFalse(os.path.exists(os.path.join(os.path.dirname(self.home), "evil")))

    def test_control_characters_in_local_names(self):
        _, wire = self.start_connected(replies=self.folder("/folder/a\x1b[2Jb"), transfer=self.sender(b"data"))
        wire.transfer("/get /folder", "Finished directory download")
        for name in self.local_files():
            self.assertTrue(name.isprintable(), repr(name))

    def test_more_data_than_announced(self):
        _, wire = self.start_connected(replies=self.folder("/folder/a"), transfer=self.sender(b"data" * 100000))
        wire.transfer("/get /folder", "The server sent more than the size of the file")
        self.assertEqual(["Downloads/folder/a.WiredTransfer"], self.local_files())
        self.assertLessEqual(len(self.read("Downloads/folder/a.WiredTransfer")), 4)

    def test_less_data_than_announced(self):
        _, wire = self.start_connected(replies=self.folder("/folder/a"), transfer=self.sender(b"da"))
        wire.command("/get /folder")
        wire.expect("Starting transfer")
        wire.sync()
        time.sleep(0.3)
        wire.sync()
        self.assertNotIn("Downloads/folder/a", self.local_files())

    def test_huge_and_invalid_sizes(self):
        _, wire = self.start_connected(replies={
            "STAT": lambda arguments: [(402, "/f", 0, size, DATE, DATE, "", "")],
            "GET": lambda arguments: [(400, "/f", 0, "key")]}, transfer=self.sender(b"data"))
        for size in ("18446744073709551615", "9223372036854775808", "99999999999999999999999", "-1", "x", ""):
            wire.command("/stat /f")
            wire.expect("Size:")
            wire.command("/get /f")
            wire.sync()
            time.sleep(0.2)
            wire.sync()
        self.assertLess(sum(os.path.getsize(self.path(name)) for name in self.local_files()), 1000)

    def test_wrong_offset(self):
        replies = self.folder("/folder/a")
        for offset in ("5", "-1", "18446744073709551615"):
            with self.subTest(offset=offset):
                replies["GET"] = lambda arguments, offset=offset: [(400, arguments[0], offset, "key")]
                _, wire = self.start_connected(replies=replies, transfer=self.sender(b"data"))
                wire.transfer("/get /folder", "Invalid offset from server")

    def test_folder_with_many_existing_files(self):
        self.write("Downloads/folder/a", b"mine")
        server, wire = self.start_connected(replies=self.folder(*["/folder/a"] * 1000))
        wire.transfer("/get /folder", "Finished directory download")
        self.assertEqual([], server.commands("GET"))
        wire.sync()

    def test_transfer_that_was_not_requested(self):
        server, wire = self.start_connected(transfer=self.sender(b"data"))
        for message in ((400, "/etc/passwd", 0, "key"), (401, "/x", 1), (402, "/x", 0, 1, DATE, DATE, "", ""),
                        (410, "/x", 0, 1, DATE, DATE), (411, "/", 0)):
            server.send(message)
        self.sync(server, wire)
        self.assertEqual([], server.transfers)
        self.assertEqual([], self.local_files())

    def test_connection_lost_during_a_transfer(self):
        def transfer(connection, request):
            connection.sendall(b"da")
            server.control.shutdown(socket.SHUT_RDWR)    # its own thread closes it
            time.sleep(0.5)

        server, wire = self.start_connected(replies=self.folder("/folder/a", "/folder/b"), transfer=transfer)
        wire.command("/get /folder")
        wire.expect("Connection to 127.0.0.1 closed")
        wire.sync()
        time.sleep(0.6)
        wire.sync()
