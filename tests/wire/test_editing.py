"""The input line: keys, characters, pasting and ~/.editrc."""

import signal
import socket
import termios
import time

from wiretest import WireTestCase

LEFT, RIGHT, UP, DOWN = "\x1b[D", "\x1b[C", "\x1b[A", "\x1b[B"
PASTE, PASTE_END = "\x1b[200~", "\x1b[201~"


class EditingTest(WireTestCase):
    def start(self, **options):
        """A wire whose lines arrive at another user."""
        server, self.wire = self.start_connected(**options)
        self.other = self.login(server, nick="môrris")

    def sent(self, *keys):
        """What wire sends after the keys, each of which arrives on its own."""
        for key in keys:
            self.wire.type(key)
            time.sleep(0.02)
        self.wire.type("\r")
        return self.received()

    def received(self):
        return self.other.wait_for(300).fields[2]

    def line(self, text, column=None):
        self.wire.expect_screen(lambda lines: lines[-2] == text)
        if column is not None:
            self.wire.expect_screen(lambda lines: (self.wire.screen.row, self.wire.screen.column) == (len(lines) - 2, column))

    def test_keys(self):
        self.start()
        for keys, text in ((("abc", LEFT, LEFT, "x"), "axbc"),
                           (("abc", "\x1bOD", "x", "\x1bOC", "y"), "abxcy"),
                           (("abc", "\x02\x02", "x", "\x06", "y"), "axbyc"),
                           (("abc", "\x01", "x", "\x05", "y"), "xabcy"),
                           (("abc", "\x1b[H", "x", "\x1b[F", "y"), "xabcy"),
                           (("abc", "\x01", "\x04", "\x1b[3~"), "c"),
                           (("abc", "\x08", "\x7f"), "a"),
                           (("one /two/three  ", "\x17", "x"), "one x"),
                           (("one two", "\x1b\x7f", "x"), "one x"),
                           (("one two", LEFT, "\x15"), "o"),
                           (("one two", "\x01", "\x0b", "x"), "x"),
                           (("one two", "\x15", "a ", "\x19"), "a one two"),
                           (("one two", "\x1bb", "x"), "one xtwo"),
                           (("ab", "\x14"), "ba")):
            with self.subTest(keys=keys):
                self.assertEqual(text, self.sent(*keys))

    def test_history(self):
        self.start()
        for text in ("first", "second", "日本 third"):
            self.assertEqual(text, self.sent(text))
        self.assertEqual("second!", self.sent(UP, UP, "!"))
        self.wire.type("unfinished" + UP)
        self.line("second!")
        self.assertEqual("unfinished", self.sent(DOWN))
        # The search for an earlier line.
        self.assertEqual("first", self.sent("\x12", "fir", "\x1b", "\x05"))

    def test_characters(self):
        self.start()
        letters = "".join(map(chr, range(0xA1, 0x100))).replace("\xad", "")
        for text in (letters, "ΑΩ Жя אב 日本語 한글", "🎉👍🏽👨‍👩‍👧🇩🇪", "e\u0301a\u0308", "\u00a0x"):
            with self.subTest(text=text):
                self.assertEqual(text, self.sent(text))
                # Byte by byte.
                for byte in text[:8].encode():
                    self.wire.type(bytes([byte]))
                self.assertEqual(text[:8], self.sent())

    def test_wide_and_combining_characters(self):
        self.start()
        self.wire.type("a日本e\u0301b")
        self.line("a日本e\u0301b", 7)
        for column in (6, 5, 3, 1, 0, 0):
            self.wire.type(LEFT)
            self.line("a日本e\u0301b", column)
        for column in (1, 3, 5, 6, 7, 7):
            self.wire.type(RIGHT)
            self.line("a日本e\u0301b", column)
        self.wire.type("\x7f\x7f")
        self.line("a日本", 5)
        self.wire.type("e\u0301" + LEFT + "\x04" + LEFT + "\x7f")
        self.line("a本", 1)
        self.assertEqual("ax本", self.sent("x"))

    def test_long_line(self):
        self.start(rows=24, columns=40)
        text = "".join("%02d日" % number for number in range(50))
        self.wire.type(text)
        self.wire.expect_screen(lambda lines: lines[22].endswith("49日") and lines[23] == "")
        self.wire.type("\x01")
        self.wire.expect_screen(lambda lines: lines[22].startswith("00日01日") and self.wire.screen.column == 0)
        self.wire.type("x" + RIGHT * 60)
        self.wire.expect_screen(lambda lines: "19日20日" in lines[22])
        for columns in (30, 100, 40):
            self.wire.resize(24, columns)
            self.wire.expect_screen(lambda lines: "19日2" in lines[22] and lines[21].startswith("[wire]"))
        self.assertEqual([], self.wire.screen.unexpected)
        self.assertEqual("x" + text, self.sent())

    def test_control_characters_are_displayed_harmlessly(self):
        self.start()
        self.wire.type(PASTE + "a\x1b[31mb\tc\u009bd\u202ee" + PASTE_END)
        self.wire.expect_screen(lambda lines: lines[22].startswith("a^[[31mb^Ic"))
        self.assertNotIn(b"\x1b[31mb", self.wire.raw)
        self.assertNotIn("\u202e".encode(), self.wire.raw)
        self.assertEqual([], self.wire.screen.unexpected)

    def test_paste(self):
        self.start()
        self.assertIn(b"\x1b[?2004h", self.wire.raw)
        for text, result in (("one\rtwo\nthree\r", "one\ntwo\nthree\n"), ("one\r\ntwo", "one\ntwo"), ("/quit", "/quit"),
                             ("日本🎉\t" * 4000, "日本🎉\t" * 4000)):
            with self.subTest(text=text[:20]):
                # The server sends every line of it by itself.
                lines = [self.sent("<>", LEFT, PASTE + text + PASTE_END)]
                lines += [self.received() for _ in range(result.count("\n"))]
                self.assertEqual("<" + result + ">", "\n".join(lines))
        # In pieces, while messages arrive.
        for part in (PASTE[:3], PASTE[3:] + "one", "\rtwo" + PASTE_END[:4]):
            self.wire.type(part)
            self.other.send("SAY", 1, "meanwhile")
            self.other.wait_for(300)
        self.assertEqual("one", self.sent(PASTE_END[4:], "."))
        self.assertEqual("two.", self.received())
        self.wire.quit()
        self.assertTrue(self.wire.raw.rstrip().rfind(b"\x1b[?2004l") > self.wire.raw.rfind(b"\x1b[?2004h"))

    def test_input_beyond_the_limit(self):
        self.start()
        self.wire.type(PASTE + "x" * 40000 + PASTE_END + "\x19y")
        self.assertEqual("x" * 29999, self.sent("\x7f"))

    def test_escape_key_does_not_stop_anything(self):
        self.start()
        self.wire.type("half\x1b")
        self.other.send("SAY", 1, "still displayed")
        self.wire.expect("still displayed")
        self.line("half")

    def test_input_during_a_command_is_not_echoed(self):
        self.start()
        self.wire.type("/help\rone\r/help\rtwo\rthr")
        self.assertEqual("one", self.received())
        self.assertEqual("two", self.received())
        self.line("thr", 3)

    def test_completion_in_the_middle(self):
        self.start()
        self.assertEqual("ask môrris about", self.sent("ask mô about", *[LEFT] * 6, "\t", "\x7f"))
        self.assertEqual("don't môrris ", self.sent("don't mô", "\t"))

    def test_local_file_completion(self):
        self.write("local files/it's [1].txt", b"content")
        _, wire = self.start_connected()
        wire.command("/cd Uploads")
        wire.type("/put ~/lo\t")
        wire.expect_screen(lambda lines: lines[22] == "/put ~/local\\ files/")
        wire.type("i\t")
        wire.transfer("", "completed")

    def test_editrc(self):
        # Vi mode, a key for another program and one for wire, and settings that would break wire.
        self.write(".editrc", b"# comment\n\nbind -v\nother:bind ^A ed-delete-prev-char\nwire:bind ^T ed-move-to-beg\n"
                              b"bind ^N ed-delete-prev-char\nedit off\nsetty +echo\n")
        self.start()
        self.assertEqual("xabc", self.sent("abc", "\x14", "x"))
        self.assertEqual("ab", self.sent("abc", "\x1b", "x"))
        self.assertEqual("one", self.sent("one two", "\x1b", "b", "h", "D"))
        self.assertEqual("abc", self.sent("abc", "\x0e"))

    def test_inputrc_is_ignored(self):
        self.write(".inputrc", b'"a": "b"\n')
        self.start()
        self.assertEqual("a", self.sent("a"))


class InterruptionTest(WireTestCase):
    def quits(self, target, *actions):
        for action in actions:
            wire = self.start_wire()
            wire.command("/open -P %d %s" % (target[1], target[0]))
            wire.expect("Trying " + target[0])
            time.sleep(0.3)
            start = time.monotonic()
            wire.resize(30, 100)
            time.sleep(0.3)
            self.assertIsNone(wire.process.poll())
            action(wire)
            self.assertEqual(0, wire.wait_exit())
            self.assertLess(time.monotonic() - start, 5)
            self.assertEqual(wire.initial_modes[3], termios.tcgetattr(wire.master)[3])

    def test_during_a_connection_attempt(self):
        # Nothing answers there, see the test of libwired.
        self.quits(("127.0.0.2", 9), lambda wire: wire.type("\x03"), lambda wire: wire.process.send_signal(signal.SIGTERM))

    def test_during_the_handshake(self):
        with socket.create_server(("127.0.0.1", 0)) as listener:
            self.quits(listener.getsockname(), lambda wire: wire.type("\x03"))
