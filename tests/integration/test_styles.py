"""Wired 1.2: formatted text, and what sessions without it receive instead."""

import concurrent.futures
import importlib.util
import itertools
import json
import os
import random
import re
import threading
import time
import unittest

import client
import system
from harness import REPOSITORY
from test_history import WITHOUT_ENTRIES, HistoryTestCase

WITHOUT_STYLE = client.EXTENSION.replace(" style=1", "")
TEXT, STYLE = "The manual is here", "bold:4,6 link:14,4:https://example.org/m"
FALLBACK = "The manual is here (https://example.org/m)"


def examples():
    with open(os.path.join(REPOSITORY, "tests", "fixtures", "styles.json"), encoding="utf-8") as file:
        return json.load(file)["examples"]


def other_check():
    """The check in the test server of Wired Classic, which was written apart from the one in wired."""
    path = os.path.join(REPOSITORY, "WiredMac", "Tests", "styles.py")
    spec = importlib.util.spec_from_file_location("styles", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class StylesTestCase(HistoryTestCase):
    def sessions(self, server):
        """One of each kind that differs, with what they see of a formatted text."""
        return ((self.member(server), True), (self.member(server, extension=WITHOUT_STYLE), False),
                (self.member(server, extension=WITHOUT_ENTRIES), False), (self.plain(server), False))

    def entry_messages(self, connection):
        return [message for message in connection.run("ENTRIES", "c1").messages if message.code == 350]

    def assert_text(self, message, formatted, text=TEXT, style=STYLE, fallback=FALLBACK):
        self.assertEqual((text, style) if formatted else (fallback, None),
                         (message.fields[-1] if message.code < 350 else message.fields[6], message.attributes.get("style")))


class StylesTest(StylesTestCase):
    def test_negotiation(self):
        server = self.start()
        for offer, granted in (("entries=1 style=1", "entries=1 style=1"), ("style=3 entries=1", "entries=1 style=1"),
                               ("style=1", ""), ("entries=1", "entries=1")):
            with self.subTest(offer):
                connection = self.connect(server)
                connection.hello()
                connection.negotiate("x1 draft=1 " + offer)
                self.assertEqual(("x1 draft=1 " + granted).strip(), connection.extension)
                self.assertEqual("256" if "style" in granted else None, connection.parameters.get("styles"))

    def test_examples(self):
        """What is accepted arrives as it was sent, and in other sessions as the text that the clients expect."""
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        for example in examples():
            with self.subTest(example["name"]):
                results = [sender.run("MSG", receiver.uid, example["text"], "style=" + example["style"]).code
                           for receiver, _ in receivers]
                self.assertEqual([0 if example["accepted"] else 542] * len(receivers), results)
                for receiver, formatted in receivers if example["accepted"] else ():
                    self.assert_text(receiver.wait_for(305), formatted, example["text"], example["style"] or None, example["fallback"])
        for receiver, _ in receivers:
            self.assert_nothing(receiver, 305)

    def test_random(self):
        """The server decides like the test server of Wired Classic, and makes the same text for older clients."""
        styles, generator = other_check(), random.Random(12)
        server = self.start()
        sender, receiver = self.member(server), self.plain(server)
        pieces = ("a", "bc", " ", "\n", "\n", "ü", "😀", "e\u0301", "http://a.example")
        arguments = {"color": ("red", "bright-white", "brown"), "item": ("1", "4", "5"), "number": ("2", "02"),
                     "link": ("http://a.example", "https://b.example:1/%20?#", "https://b.example/%2", "http://a b", "wired://[::1]")}
        accepted = 0
        for _ in range(1500):
            text = "a" + "".join(generator.choices(pieces, k=generator.randrange(9)))
            size = len(text.encode())
            borders = [0] + [place + 1 for place, byte in enumerate(text.encode()) if byte == 10]
            ranges = []
            for _ in range(generator.randrange(1, 5)):
                kind = generator.choice(styles.KINDS)
                start = generator.choice(borders) if generator.random() < 0.7 else generator.randrange(size)
                ends = [border - 1 for border in borders if border - 1 > start] + [size]
                end = generator.choice(ends) if generator.random() < 0.7 else generator.randrange(start, size + 2)
                argument = generator.choice(arguments.get(kind, ("",)) if generator.random() < 0.9 else ("", "red", "1"))
                ranges.append((start, "%s:%d,%d%s" % (kind, start, end - start, ":" + argument if argument else "")))
            style = " ".join(each for _, each in sorted(ranges, key=lambda each: each[0]))
            with self.subTest(text=text, style=style):
                valid = styles.is_valid(text.encode(), style)
                self.assertEqual(0 if valid else 542, sender.run("MSG", receiver.uid, text, "style=" + style).code)
                if valid:
                    self.assertEqual(styles.fallback(text.encode(), style).decode(), receiver.wait_for(305).fields[1])
                accepted += valid
        self.assertGreater(accepted, 200)

    def test_random_addresses(self):
        styles, generator = other_check(), random.Random(5)
        sender = self.member(self.start())
        pieces = ("a", "example.org", "[", "]", "[::1]", "[1.2.3.4]", ":", ":80", ":99999", "/", "?", "#", "%20", "%zz", "%2", "@", "-",
                  "_", ".", "&", "=", "'", "~", "!", "\\", "\"", "<", "http://")
        accepted = 0
        for _ in range(3000):
            address = generator.choice(("http://", "https://", "wired://", "ftp://")) + "".join(
                generator.choices(pieces, k=generator.randrange(1, 6)))
            with self.subTest(address):
                valid = styles.ADDRESS.fullmatch(address) is not None
                self.assertEqual(0 if valid else 542, sender.run("MSG", sender.uid, "text", "style=link:0,4:" + address).code)
                accepted += valid
        self.assertGreater(accepted, 200)

    def test_chat(self):
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        for command, code in (("SAY", 300), ("ME", 301)):
            self.assertEqual(0, sender.run(command, 1, TEXT, "style=" + STYLE).code)
            self.assertEqual(0, sender.run(command, 1, "plain", "style=").code)
            for receiver, formatted in receivers:
                self.assert_text(receiver.wait_for(code), formatted)
                self.assert_text(receiver.wait_for(code), formatted, "plain", None, "plain")
        for receiver, formatted in receivers[:2]:
            for message in self.entry_messages(receiver)[::2]:
                self.assert_text(message, formatted)

    def test_lines(self):
        """The positions are those of the whole text, also where each line comes alone."""
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        text, style = "see\nquoted\n\nthe manual\n\nend", "quote:4,7 link:16,6:https://example.org/m"
        self.assertEqual(0, sender.run("SAY", 1, text, "style=" + style).code)
        lines = ["see", "> quoted", "> ", "the manual (https://example.org/m)", "end"]
        for index, (receiver, formatted) in enumerate(receivers):
            with self.subTest(index):
                if index < 2:
                    self.assert_text(receiver.wait_for(300), formatted, text, style, "\n".join(lines[:4] + ["", "end"]))
                else:
                    self.assertEqual(lines, [receiver.wait_for(300).fields[2] for _ in lines])
                self.assert_nothing(receiver, 300)

    def test_private_chat(self):
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        sender.send("PRIVCHAT")
        cid = sender.wait_for(330).fields[0]
        for receiver, _ in receivers:
            sender.run("INVITE", receiver.uid, cid)
            receiver.wait_for(331)
            receiver.send("JOIN", cid)
            receiver.sync()
        for command, code in (("SAY", 300), ("ME", 301), ("TOPIC", 341)):
            self.assertEqual(0, sender.run(command, cid, TEXT, "style=" + STYLE).code)
            for receiver, formatted in receivers:
                self.assert_text(receiver.wait_for(code), formatted)

    def test_topic(self):
        """It keeps its formatting for those who join later, and over a restart."""
        server = self.start()
        moderator, receivers = self.member(server, "moderator"), self.sessions(server)
        self.assertEqual(542, moderator.run("TOPIC", 1, TEXT, "style=bold:0,99").code)
        self.assertEqual(0, moderator.run("TOPIC", 1, TEXT, "style=" + STYLE).code)
        for receiver, formatted in receivers:
            self.assert_text(receiver.wait_for(341), formatted)
        for _ in range(2):
            for receiver, formatted in self.sessions(server):
                self.assert_text(receiver.wait_for(341), formatted)
            server.restart()
        moderator = self.member(server, "moderator")
        moderator.wait_for(341)
        topics = [message for message in moderator.run("TOPIC", 1, "plain").messages if message.code == 341]
        self.assert_text(topics[0], True, "plain", None)

    def test_edit(self):
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        number = self.say(sender, "text")
        for style, code in (("bold:0,99", 542), (STYLE, 0)):
            self.assertEqual(code, sender.run("EDIT", number, TEXT, "style=" + style).code)
        for receiver, formatted in receivers[:2]:
            self.assert_text(receiver.wait_for(353), formatted)
            self.assert_text(self.entry_messages(receiver)[0], formatted)
        # Without the attribute, the formatting is gone.
        self.assertEqual(0, sender.run("EDIT", number, TEXT).code)
        for receiver, formatted in receivers[:2]:
            self.assert_text(receiver.wait_for(353), formatted, TEXT, None, TEXT)
        for receiver, _ in receivers[2:]:
            self.assert_nothing(receiver, 353)
        self.assertEqual([(None,)], self.query(server, "SELECT style FROM entries"))
        # The entry is looked for first.
        self.assertEqual(540, sender.run("EDIT", 99, TEXT, "style=bold:0,99").code)

    def test_nothing_is_said_after_an_error(self):
        server = self.start()
        moderator, receivers = self.member(server, "moderator"), self.sessions(server)
        number = self.say(moderator, "text")
        for command in (("SAY", 1), ("ME", 1), ("TOPIC", 1), ("MSG", receivers[0][0].uid), ("EDIT", number)):
            self.assertEqual(542, moderator.run(*command, TEXT, "style=bold:0,0").code)
        for receiver, _ in receivers:
            receiver.wait_for(300)
            self.assert_nothing(receiver, 300, 301, 305, 341, 353)
        self.assertEqual(["text"], self.texts(moderator))

    def test_needs_the_right(self):
        server = self.start(rights={"moderator": "style-text=0"})
        user = self.member(server, "moderator")
        number = self.say(user, "text")
        commands = (("SAY", 1), ("ME", 1), ("TOPIC", 1), ("MSG", user.uid), ("EDIT", number))
        for style, code in ((STYLE, 516), ("nonsense", 516), ("", 0)):
            for command in commands:
                with self.subTest(command, style=style):
                    self.assertEqual(code, user.run(*command, TEXT, "style=" + style).code)
        self.edit(server, "users", lambda text: text.replace("style-text=0", "style-text=1"))
        self.reload(server)
        user.wait_for(602)
        for command in commands:
            self.assertEqual(0, user.run(*command, TEXT, "style=" + STYLE).code)

    def test_right_changes_while_sending(self):
        """What was refused is received by nobody, and everything else by all, with its formatting."""
        server = self.start(rights={"member": "style-text=0"})
        sender, reader, plain = self.member(server), self.member(server), self.plain(server)
        finished = threading.Event()

        def change():
            for value in itertools.cycle("10"):
                if finished.is_set():
                    break
                self.edit(server, "users", lambda text: re.sub("style-text=.", "style-text=" + value, text))
                self.reload(server)

        with concurrent.futures.ThreadPoolExecutor() as pool:
            changes = pool.submit(change)
            try:
                results = []
                deadline = time.monotonic() + client.TIMEOUT
                # It depends on the reloads when the right is there. Each answer has to come at least once.
                while len(results) < 400 or (set(results) != {0, 516, 542} and time.monotonic() < deadline):
                    text = "text %d" % (len(results) + 1)
                    is_wrong = len(results) % 5 == 4
                    results.append(sender.run("SAY", 1, text, "style=quote:0,4 quote:0,4" if is_wrong else
                                              "style=quote:0,%d" % len(text)).code)
            finally:
                finished.set()
            changes.result()
        self.assertEqual({0, 516, 542}, set(results))
        accepted = ["text %d" % index for index, code in enumerate(results, 1) if code == 0]
        received = [message for message in reader.sync() if message.code == 300]
        self.assertEqual([(text, "quote:0,%d" % len(text)) for text in accepted],
                         [(message.fields[2], message.attributes["style"]) for message in received])
        self.assertEqual(["> " + text for text in accepted],
                         [message.fields[2] for message in plain.sync() if message.code == 300])

    def test_without_the_capability(self):
        """The attribute is one that the server doesn't know there, whatever it contains."""
        server = self.start()
        receiver = self.member(server)
        for sender, _ in self.sessions(server)[1:]:
            for style in (STYLE, "nonsense"):
                sender.send("SAY", 1, TEXT, "style=" + style)
                self.assert_text(receiver.wait_for(300), True, TEXT, None)
                sender.send("MSG", receiver.uid, TEXT, "style=" + style)
                self.assert_text(receiver.wait_for(305), True, TEXT, None)

    def test_errors_without_a_tag(self):
        server = self.start(rights={"member": "style-text=0"})
        moderator, member = self.member(server, "moderator"), self.member(server)
        for command in (("SAY", 1), ("ME", 1), ("TOPIC", 1), ("MSG", member.uid)):
            moderator.send(*command, TEXT, "style=nonsense")
            self.assertEqual(["Content Refused"], moderator.wait_for(542).fields)
            if command[0] != "TOPIC":
                member.send(*command, TEXT, "style=" + STYLE)
                self.assertEqual(["Permission Denied"], member.wait_for(516).fields)

    def test_longest(self):
        """The largest text with the most formatting that is possible fits into the messages of everybody."""
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        address = "http://a.example/" + "x" * (2048 - 17)
        style = " ".join("link:%d,1:%s" % (place, address) for place in range(7))
        text = "a" * (65536 - 7 * (2048 + 3))
        fallback = "".join("a (%s)" % address for _ in range(7)) + "a" * (len(text) - 7)
        self.assertEqual(542, sender.run("SAY", 1, text + "a", "style=" + style).code)
        self.assertEqual(0, sender.run("SAY", 1, text, "style=" + style).code)
        for receiver, formatted in receivers:
            self.assert_text(receiver.wait_for(300), formatted, text, style, fallback)
        self.assert_text(self.entry_messages(sender)[0], True, text, style)

    def test_while_the_database_fails(self):
        """The formatting is delivered like the text, but nothing is stored."""
        server = self.start()
        sender, receivers = self.member(server), self.sessions(server)
        system.move_database(server.path("database"), server.path("moved"))
        result = sender.run("SAY", 1, TEXT, "style=" + STYLE)
        self.assertEqual((0, {}), (result.code, result.attributes))
        for receiver, formatted in receivers:
            self.assert_text(receiver.wait_for(300), formatted)


if __name__ == "__main__":
    unittest.main()
