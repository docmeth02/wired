"""The input line: keys, characters, pasting and ~/.editrc."""

import signal
import socket
import termios
import time

from harness import wait_until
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
        wait_until(lambda: self.wire.raw.rfind(b"\x1b[?2004l") > self.wire.raw.rfind(b"\x1b[?2004h"))

    def test_paste_after_the_start_of_a_combination(self):
        self.start()
        for key in ("\x1b", "\x18", "\x16", "\x12"):
            with self.subTest(key=key):
                self.wire.type("<>" + LEFT + key)
                time.sleep(0.2)
                self.wire.type(PASTE + "one\r/quit\r" + PASTE_END)
                if key == "\x12":
                    # The search ends, and leaves the line as it was.
                    self.wire.expect("one^J/quit^J")
                    self.wire.type("\x05\x15")
                else:
                    self.line("<one^J/quit^J>", 13)
                    self.wire.type("\x05\x15")
                self.assertEqual("next", self.sent("next"))
        self.assertEqual([], self.other.pending)

    def test_paste_in_the_command_mode_of_vi(self):
        self.write(".editrc", b"bind -v\n")
        self.start()
        self.wire.type("abc\x1b")
        time.sleep(0.2)
        self.wire.type(PASTE + "ione\r/quit\rx" + PASTE_END)
        self.line("abione^J/quit^Jxc")
        self.wire.type("0D")
        self.line("", 0)
        # Other keys of wire.
        self.wire.type("iabc\x1b")
        time.sleep(0.2)
        self.wire.type(LEFT + LEFT)
        self.line("abc", 0)
        self.wire.type(RIGHT + "\x1b[3~")
        self.line("ac", 1)
        self.wire.type("\x0c")
        self.assertEqual("xac", self.sent("I", "x"))
        self.assertEqual([], self.other.pending)

    def test_split_sequences(self):
        self.start()
        for start in range(2, len(PASTE)):
            for key, end in ((PASTE, PASTE_END), (PASTE_END, "")):
                with self.subTest(key=key, start=start):
                    self.wire.type("" if key == PASTE else PASTE + "one\r")
                    self.wire.type(key[:start])
                    self.wire.resize(30, 100 + start)
                    time.sleep(0.15)
                    self.wire.type(key[start:] + ("one\r" if key == PASTE else "") + end)
                    self.line("one^J")
                    self.wire.type("\x15")
                    self.assertEqual("next", self.sent("next"))
        self.wire.type("abc\x1b[")
        time.sleep(0.15)
        self.wire.type("D")
        self.line("abc", 2)

    def test_words_and_unknown_keys(self):
        self.start()
        for left, right in (("\x1b[1;5D", "\x1b[1;5C"), ("\x1b[1;3D", "\x1b[1;3C")):
            self.wire.type("one two three" + left + left)
            self.line("one two three", 4)
            self.wire.type(right)
            self.line("one two three", 7)
            self.wire.type("\x05\x15")
        self.assertEqual("ab", self.sent("a", *("\x1b" + key for key in ("OP", "[15~", "[24;2~", "[1;2A", "[Z", "[I")), "b"))

    def test_input_beyond_the_limit(self):
        self.start()
        self.wire.type(PASTE + "x" * 40000 + PASTE_END + "\x19y")
        self.assertEqual("x" * 29999, self.sent("\x7f"))
        # A completion does not make it longer either.
        text = "x" * 29996 + " mô"
        self.assertEqual(text, self.sent(PASTE + text + PASTE_END, "\t"))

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


class PasswordEditingTest(WireTestCase):
    def test_password(self):
        server = self.start_server(secret={"password": "pässword x"})
        wire = self.start_wire()
        wire.command("/open -l secret -P %d 127.0.0.1" % server.port)
        wire.expect("Password: ")
        for text in ("wrong\x15", "wrong\x17", "wrong\x1bb" + LEFT + UP + "\x15", "päss\t\x0c", PASTE + "woxe\u0301" + PASTE_END,
                     "\x7f\x08", "rd ", "\x04", "x"):
            wire.type(text)
            time.sleep(0.05)
        self.assertEqual("Password:", wire.screen.lines()[22])
        wire.type("\r")
        wire.expect("Logged in")
        # Deleted text is not kept either.
        wire.type("<\x19>")
        wire.expect_screen(lambda lines: lines[22] == "<>")
        self.assertNotIn(b"wrong", wire.raw)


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

    def test_signal_before_the_wait(self):
        with socket.create_server(("127.0.0.1", 0)) as listener:
            for delay in range(20):
                wire = self.start_wire()
                wire.sync()
                wire.command("/open -P %d 127.0.0.1" % listener.getsockname()[1])
                time.sleep(delay * 0.0002)
                start = time.monotonic()
                wire.process.send_signal(signal.SIGINT)
                self.assertEqual(0, wire.wait_exit())
                self.assertLess(time.monotonic() - start, 5)
