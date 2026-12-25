"""Chat, messages, news, files and the other commands, against a real server."""

import os
import signal
import termios
import time

import harness
from wiretest import WireTestCase


class ChatTest(WireTestCase):
    def test_chat_and_messages(self):
        server, wire = self.start_connected()
        other = self.login(server, nick="morris")
        wire.expect("morris has joined")
        wire.command("hello from wire")
        self.assertEqual("hello from wire", other.wait_for(300).fields[2])
        wire.expect("hello from wire")
        wire.command("/me waves")
        self.assertEqual("waves", other.wait_for(301).fields[2])
        other.send("SAY", 1, "hello from morris")
        wire.expect("<morris> hello from morris")
        wire.command("/msg morris a private word")
        message = other.wait_for(305)
        self.assertEqual("a private word", message.fields[1])
        wire.expect("Opened new window for private messages with morris")
        other.send("MSG", message.fields[0], "a private answer")
        wire.expect("<morris> a private answer")
        wire.command("typed in the window")
        self.assertEqual("typed in the window", other.wait_for(305).fields[1])
        wire.command("/close")
        wire.command("/reply again")
        self.assertEqual("again", other.wait_for(305).fields[1])
        wire.command("/topic The new topic")
        wire.expect("Topic: The new topic")
        wire.expect_screen(lambda lines: lines[0] == "The new topic")
        wire.command("/info morris")
        for text in ("Nick:        morris", "Login:       guest", "Client:      Test/1.0", "Login Time:  00:"):
            wire.expect(text)
        wire.command("/nick caesar")
        self.assertEqual("caesar", other.wait_for(304, match=lambda message: message.fields[4] == "caesar").fields[4])
        wire.command("/status busy")
        other.wait_for(304, match=lambda message: message.fields[5] == "busy")
        wire.command("/kick morris bye")
        wire.expect("morris was kicked by caesar: bye")
        self.assertEqual(0, wire.quit())

    def test_private_chat(self):
        server, wire = self.start_connected()
        other = self.login(server, nick="morris")
        wire.expect("morris has joined")
        wire.command("/privchat morris")
        wire.expect("Opened new window for private chat")
        cid = other.wait_for(331).fields[0]
        # The others learn that a user has joined just before the user gets their messages.
        other.exchange("JOIN", cid)
        wire.expect("morris has joined")
        wire.command("in private")
        self.assertEqual([cid, "in private"], other.wait_for(300).fields[::2])
        wire.command("/close")
        other.send("SAY", cid, "nobody listens")
        other.sync()
        # The other way round: wire is invited.
        cid = other.request("PRIVCHAT", reply=330).fields[0]
        uid = next(uid for uid, user in other.users().items() if user["login"] == "admin")
        other.send("INVITE", uid, cid)
        wire.expect("Opened new window for private chat")
        other.wait_for(302, match=lambda message: message.fields[0] == cid)
        wire.command("accepted")
        self.assertEqual([cid, "accepted"], other.wait_for(300).fields[::2])
        wire.sync()

    def test_ignore(self):
        server, wire = self.start_connected()
        other = self.login(server, nick="morris")
        wire.command("/ignore (")
        wire.expect("Could not compile")
        wire.command("/ignore morr")
        wire.expect('Ignoring "morr"')
        other.send("SAY", 1, "you cannot read this")
        other.sync()
        wire.command("/ping")
        wire.expect("Ping reply after")
        wire.command("/unignore 1")
        wire.expect("No longer ignoring")
        other.send("SAY", 1, "but this")
        wire.expect("but this")
        self.assertNotIn("you cannot read this", wire.output)

    def test_news(self):
        _, wire = self.start_connected()
        for number in range(12):
            wire.command("/post entry %d." % number)
            wire.expect("entry %d." % number)
        wire.command("/news -2")
        wire.expect("Displayed 2 posts")
        wire.command("/clear")
        wire.command("/news -ALL")
        wire.expect_screen("entry 5.")
        wire.command("/clearnews")
        wire.sync()

    def test_unicode_is_sent_unchanged(self):
        server, wire = self.start_connected(LANG=None)
        other = self.login(server, nick="môrris")
        for text in ("grüße, 日本語 🎉", "e\u0301"):
            wire.command(text)
            self.assertEqual(text, other.wait_for(300).fields[2])
        # Editing works on characters, not on bytes.
        wire.type("日本語")
        wire.type("\x7f\x7fx\r")
        self.assertEqual("日x", other.wait_for(300).fields[2])
        # Completion of a name that is not ASCII.
        wire.type("mô\thi\r")
        self.assertEqual("môrris: hi", other.wait_for(300).fields[2])

    def test_other_charset(self):
        server, wire = self.start_connected()
        other = self.login(server, nick="morris")
        wire.command("/charset ISO-8859-1")
        wire.expect("Using character set ISO-8859-1")
        wire.type(b"gr\xfc\xdfe\r")
        self.assertEqual("grüße", other.wait_for(300).fields[2])
        other.send("SAY", 1, "zurück")
        wire.expect("zur\ufffdck")
        wire.command("/charset nonsense")
        wire.expect("Could not use charset")


class CommandTest(WireTestCase):
    def test_files(self):
        server, wire = self.start_connected()
        wire.command("/ls")
        wire.expect("Listing of /")
        for text in ("Drop Box/", "Uploads/", "folder/", "readme.txt"):
            wire.expect_screen(text)
        wire.command("/clear")
        wire.command("/ls folder")
        wire.expect("Listing of /folder")
        wire.expect_screen("inner.txt")
        wire.command("/ls -r")
        wire.expect_screen("deeper.txt")
        wire.command("/ls -x")
        wire.expect("Usage: ls")
        wire.command("/cd folder")
        wire.command("/pwd")
        wire.expect("Current working directory: /folder")
        wire.command('/mkdir "new one"')
        harness.wait_until(lambda: os.path.isdir(server.file("folder", "new one")))
        wire.command('/mv inner.txt "new one/moved.txt"')
        harness.wait_until(lambda: os.path.exists(server.file("folder", "new one", "moved.txt")))
        wire.command('/comment "new one/moved.txt" "a comment"')
        wire.command('/stat "new one/moved.txt"')
        for text in ("Path:      /folder/new one/moved.txt", "Size:      6 bytes", "Comment:   a comment"):
            wire.expect(text)
        wire.command("/type deep uploads")
        wire.command("/stat deep")
        wire.expect("Kind:      Uploads Folder")
        wire.command("/rm new*")
        harness.wait_until(lambda: not os.path.exists(server.file("folder", "new one")))
        wire.command("/comment missing* text")
        wire.command("/search deeper")
        wire.expect("Search results:")
        wire.expect("deeper.txt")
        wire.command("/stat missing")
        wire.expect("File or directory not found")

    def test_completion(self):
        server = self.start_server()
        wire = self.start_wire()
        for name in ("a file.txt", "back\\slash.txt", "it's.txt"):
            server.write("files/names/" + name, name)
        self.open(wire, server.port)
        wire.command("/cd names")
        for start, name in (("/stat a", "a file.txt"), ('/stat "a', "a file.txt"), ("/stat b", "back\\slash.txt"),
                            ("/stat i", "it's.txt")):
            wire.type(start + "\t")
            time.sleep(0.3)
            wire.type("\r")
            wire.expect("Path:      /names/" + name)
        wire.type("/s\t\t")
        wire.expect("Possible matches:")
        wire.expect_screen("serverinfo")
        wire.type("\x15/stat trailing\\\t\x15")
        wire.sync()

    def test_other_commands(self):
        _, wire = self.start_connected()
        for command, reply in (("/help", "Commands:"), ("/help open", "Usage: open"), ("/ping", "Ping reply after"),
                               ("/serverinfo", "Fingerprint:  "), ("/uptime", "Up 00:"), ("/version", "OpenSSL 3"),
                               ("/version", "Wire %s" % harness.VERSION),
                               ("/who", "Users currently online:"), ("/broadcast to all", "to all"), ("/", "Command not recognized"),
                               ("/ admin", "Command not recognized"), ("/nonsense", "Command not recognized"),
                               ("/start 5", "Could not find transfer"), ("/start x", "Usage: start"),
                               ("/stop 5", "Could not find transfer"), ("/trust", "No certificate has been refused"),
                               ("/open -P 70000 127.0.0.1", "70000 is not a valid port"), ("/open", "Usage: open"),
                               ("/info nobody", "Client not found"), ("/icon missing", "No such file"),
                               ("/load missing", "No such file"), ("/timestamp %S", "Using timestamp format %S")):
            with self.subTest(command=command):
                wire.command(command)
                wire.expect(reply)
        wire.command("/log chat.log")
        wire.expect("saved")
        self.assertIn(b"Usage: open", self.read("chat.log"))

    def test_reconnect(self):
        server, wire = self.start_connected()
        wire.command("/close")
        wire.expect("Connection to 127.0.0.1 closed")
        wire.command("/close")
        wire.expect("Not connected")
        self.open(wire, server.port)
        # Without closing first.
        self.open(wire, server.port)
        server.stop()
        wire.expect("Connection to 127.0.0.1 closed")
        wire.command("/open -P %d 127.0.0.1" % server.port)
        wire.expect("Could not connect to 127.0.0.1")
        wire.command("/ls")
        wire.expect("Not connected")
        server.start()
        self.open(wire, server.port)
        wire.sync()

    def test_wrong_password(self):
        server = self.start_server()
        wire = self.start_wire()
        wire.command("/open -l admin -p wrong -P %d 127.0.0.1" % server.port)
        wire.expect("Login failed, wrong login or password")
        wire.expect("Connection to 127.0.0.1 closed")
        wire.sync()


class TerminalTest(WireTestCase):
    def assert_layout(self, wire, rows, columns):
        def complete(lines):
            divider = lines[rows - 3]
            return divider.startswith("[wire] ") and len(divider) <= columns and lines[rows - 1] == ""
        wire.expect_screen(complete)
        self.assertEqual([], wire.screen.unexpected)

    def test_types_and_sizes(self):
        server = self.start_server()
        for term, rows, columns in (("xterm-256color", 24, 80), ("vt100", 24, 80), ("xterm", 50, 132),
                                    ("screen-256color", 10, 40), ("vt100", 8, 20), ("linux", 200, 300)):
            with self.subTest(term=term, rows=rows, columns=columns):
                wire = self.start_wire(term=term, rows=rows, columns=columns)
                self.open(wire, server.port)
                self.assert_layout(wire, rows, columns)
                wire.command("/help")
                wire.command("/ls")
                wire.command("/echo done.")
                wire.expect("] done.")
                self.assert_layout(wire, rows, columns)
                self.assertEqual(0, wire.quit())

    def test_unusable_terminal(self):
        for term in ("dumb", "nonsense", None):
            with self.subTest(term=term):
                wire = self.start_wire(term=term)
                if term is None:    # vt100 is assumed
                    wire.sync()
                    continue
                wire.expect("this type of terminal is not supported")
                self.assertEqual(1, wire.wait_exit())

    def test_resize(self):
        server, wire = self.start_connected(rows=24, columns=80)
        other = self.login(server, nick="morris")
        for number in range(60):
            other.send("SAY", 1, "line %d %s" % (number, "日本" * 20))
        wire.expect("line 59")
        wire.type("half a line")
        for rows, columns in ((40, 120), (10, 30), (3, 5), (1, 1), (24, 80)):
            wire.resize(rows, columns)
            time.sleep(0.2)
        wire.expect_screen(lambda lines: lines[22] == "half a line")
        self.assert_layout(wire, 24, 80)
        for _ in range(50):
            os.kill(wire.process.pid, signal.SIGWINCH)
        wire.type("\r")
        self.assertEqual("half a line", other.wait_for(300, match=lambda message: message.fields[1] != str(other.uid)).fields[2])

    def test_scrolling(self):
        _, wire = self.start_connected(rows=24, columns=80)
        for number in range(80):
            wire.command("/echo number %d." % number)
            wire.expect("[wire] number %d." % number)
        wire.type("\x1b[1~")
        wire.expect_screen(lambda lines: lines[21].endswith("TOP"))
        wire.type("\x1b[6~")
        wire.expect_screen(lambda lines: lines[21].endswith("%"))
        wire.type("\x1b[5~\x1b[5~\x1b[5~")
        wire.expect_screen(lambda lines: lines[21].endswith("TOP"))
        wire.type("\x1b[4~")
        wire.expect_screen(lambda lines: "number 79." in lines[20] and "number 60." in lines[1])
        wire.type("\x0c")
        wire.sync()

    def test_wide_characters_wrap_at_the_edge(self):
        server, wire = self.start_connected(rows=24, columns=41, LC_ALL="en_US.UTF-8")
        wire.command("/timestamp")
        wire.command("/clear")
        other = self.login(server, nick="m")
        other.send("SAY", 1, "日" * 30)
        # "<m> " leaves 37 columns, enough for 18 of the characters.
        wire.expect_screen(lambda lines: "<m> " + "日" * 18 in lines and "日" * 12 in lines)

    def test_long_input_stays_in_its_line(self):
        server, wire = self.start_connected(rows=24, columns=40)
        other = self.login(server, nick="morris")
        text = "".join("%03d," % number for number in range(100))
        wire.type(text)
        wire.expect_screen(lambda lines: "099," in lines[22])
        self.assert_layout(wire, 24, 40)
        wire.type("\r")
        self.assertEqual(text, other.wait_for(300).fields[2])

    def test_endings(self):
        server = self.start_server()
        for name, action in (("quit", lambda wire: wire.command("/quit")), ("Ctrl-C", lambda wire: wire.type("\x03")),
                             ("Ctrl-D", lambda wire: wire.type("\x04")),
                             ("TERM", lambda wire: wire.process.send_signal(signal.SIGTERM)),
                             ("HUP", lambda wire: wire.process.send_signal(signal.SIGHUP))):
            with self.subTest(ending=name):
                wire = self.start_wire()
                self.open(wire, server.port)
                action(wire)
                self.assertEqual(0, wire.wait_exit())
                self.assertEqual(wire.initial_modes, termios.tcgetattr(wire.master))

    def test_crash_restores_the_terminal(self):
        wire = self.start_wire(ASAN_OPTIONS="handle_segv=0")
        wire.sync()
        wire.process.send_signal(signal.SIGSEGV)
        self.assertEqual(-signal.SIGSEGV, wire.wait_exit())
        self.assertEqual(wire.initial_modes, termios.tcgetattr(wire.master))

    def test_suspend(self):
        wire = self.start_wire()
        wire.sync()
        raw = termios.tcgetattr(wire.master)
        self.assertFalse(raw[3] & (termios.ECHO | termios.ICANON))
        wire.process.send_signal(signal.SIGSTOP)
        termios.tcsetattr(wire.master, termios.TCSANOW, wire.initial_modes)
        wire.process.send_signal(signal.SIGCONT)
        harness.wait_until(lambda: termios.tcgetattr(wire.master) == raw)
        wire.sync()
