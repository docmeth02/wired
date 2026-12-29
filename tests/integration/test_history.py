"""Wired 1.2: the stored public chat, its changes and the read markers."""

import concurrent.futures
import datetime
import itertools
import os
import random
import re
import sqlite3
import threading
import time
import unittest

import client
import system
from harness import account_line, slowness, user_fields, wait_until
from test_extensions import ExtensionsTestCase
from test_identities import IdentityTestCase

DAY = 86400
MODERATOR = dict(password="secret", clear_news=1, set_topic=1, delete_accounts=1, create_accounts=1, edit_accounts=1)
MEMBER = dict(password="secret")
WITHOUT_ENTRIES = "x1 draft=1 transfers=1 rights=1"
DATE = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d$")


class HistoryTestCase(ExtensionsTestCase, IdentityTestCase):
    def start(self, config=None, rights=None, **accounts):
        """Like start_server(), with the users "member" and "moderator". `rights` are added to the accounts."""
        accounts = {"member": MEMBER, "moderator": MODERATOR, "guest": {}, **accounts}
        lines = [account_line(user_fields(name, **fields)) for name, fields in accounts.items()]
        for name, setting in (rights or {}).items():
            lines = [line[:-1] + "::rights=" + setting + "\n" if line.startswith(name + ":") else line for line in lines]
        return self.start_server(config, files={"users": "".join(lines)})

    def member(self, server, name="member", **options):
        return self.extended(server, name, "secret", **options)

    def say(self, connection, *texts, command="SAY"):
        """The numbers of the entries."""
        numbers = []
        for text in texts:
            result = connection.run(command, 1, text)
            self.assertEqual(0, result.code)
            numbers.append(int(result.attributes["id"]))
        return numbers if len(numbers) != 1 else numbers[0]

    def entries(self, connection, *attributes, code=0):
        """The entries as dictionaries with the attributes, and whether there are more."""
        result = connection.run("ENTRIES", "c1", *attributes)
        self.assertEqual(code, result.code)
        entries = [{**message.named(client.ENTRY_FIELDS), **message.attributes} for message in result.messages
                   if message.code == 350]
        connection.pending += [message for message in result.messages if message.code != 350]
        return entries, result.attributes.get("more")

    def texts(self, connection, *attributes):
        return [entry["text"] for entry in self.entries(connection, *attributes)[0]]

    def assert_codes(self, connection, cases):
        for code, *command in cases:
            with self.subTest(command):
                self.assertEqual(code, connection.run(*command).code)

    def assert_nothing(self, connection, *codes):
        self.assertEqual([], [message for message in connection.sync() if message.code in codes])


class EntriesTest(HistoryTestCase):
    def test_negotiation(self):
        server = self.start()
        store, = self.query(server, "SELECT identifier FROM store")[0]
        base = {"protocol": "1.2", "command": "262144", "text": "65536"}
        entries = {**base, "store": store, "history": "604800", "latest": "25", "lines": "100"}
        for offer, granted, parameters in (
                ("entries=1", "entries=1", entries), ("entries=3", "entries=1", entries),
                ("entries=1 change=1", "entries=1 change=1", {**entries, "edit": "900"}),
                ("change=9 entries=1", "entries=1 change=2", {**entries, "edit": "900", "reactions": "12"}), ("change=1", "", base)):
            with self.subTest(offer):
                connection = self.connect(server)
                connection.hello()
                connection.negotiate("x1 draft=1 " + offer)
                self.assertEqual("x1 draft=1 " + granted if granted else "x1 draft=1", connection.extension)
                now = connection.parameters.pop("time", None)
                self.assertEqual(parameters, connection.parameters)
                self.assertEqual("edit" in parameters, now is not None)
                if now:
                    self.assertLess(abs(datetime.datetime.fromisoformat(now).timestamp() - time.time()), 5)
        self.reload(server, history_time=0)
        changed = connection = self.member(server)
        self.assertEqual(("0", "0"), (changed.parameters["history"], changed.parameters["edit"]))
        self.reload(server, history_time=3600)
        parameters = connection.wait_for(210).fields[1]
        self.assertIn("store=%s history=3600 latest=25 edit=900" % store, parameters)

    def test_messages(self):
        """What a line looks like to all kinds of sessions."""
        server = self.start()
        member, old, tags = self.member(server), self.plain(server), self.extended(server, extension=WITHOUT_ENTRIES)
        for command, code in (("SAY", 300), ("ME", 301)):
            result = member.run(command, 1, "hello")
            own = [message for message in result.messages if message.code == code][0]
            self.assertEqual({"id"}, set(result.attributes))
            self.assertEqual({"id", "time"}, set(own.attributes))
            self.assertEqual(result.attributes["id"], own.attributes["id"])
            self.assertRegex(own.attributes["time"], DATE)
            for other in (old, tags):
                message = other.wait_for(code)
                self.assertEqual((["1", str(member.uid), "hello"], {}), (message.fields, message.attributes))
        old.send("SAY", 1, "from an old client")
        self.assertEqual({"id": "3"}, {key: value for key, value in member.wait_for(300).attributes.items() if key == "id"})
        self.assertEqual({}, tags.run("SAY", 1, "tagged").attributes)
        entries, more = self.entries(member)
        self.assertEqual("0", more)
        self.assertEqual([("1", "say", "hello", "member", "1"), ("2", "me", "hello", "member", "1"),
                          ("3", "say", "from an old client", "guest", "0"), ("4", "say", "tagged", "guest", "0")],
                         [tuple(entry[key] for key in ("id", "type", "text", "login", "member")) for entry in entries])
        self.assertTrue(all(set(entry) == {*client.ENTRY_FIELDS, "member"} and DATE.match(entry["time"]) for entry in entries))

    def test_private(self):
        """Nothing private is stored, but it has a time."""
        server = self.start()
        member, guest = self.member(server), self.extended(server)
        member.send("PRIVCHAT")
        cid = member.wait_for(330).fields[0]
        member.send("INVITE", guest.uid, cid)
        guest.wait_for(331)
        guest.send("JOIN", cid)
        member.wait_for(302, match=lambda message: message.fields[0] == cid)
        for command, code, attributes in ((("SAY", cid, "secret"), 300, {"time"}), (("ME", cid, "secret"), 301, {"time"}),
                                          (("TOPIC", cid, "secret"), 341, {"time", "member"}),
                                          (("MSG", guest.uid, "secret"), 305, {"time"})):
            self.assertEqual((0, {}), member.run(*command)[:2])
            self.assertEqual(attributes, set(guest.wait_for(code).attributes))
        self.assertEqual([], self.entries(member)[0])
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM entries"))

    def test_lines(self):
        """They stay together for those that know entries, and are always split for and by others."""
        server = self.start()
        member, old, tags = self.member(server), self.plain(server), self.extended(server, extension=WITHOUT_ENTRIES)
        for command, code in (("SAY", 300), ("ME", 301)):
            text = "\none\n\n  \ttwo\nthree\n"
            result = member.run(command, 1, text)
            own, = [message for message in result.messages if message.code == code]
            self.assertEqual((text, result.attributes["id"]), (own.fields[2], own.attributes["id"]))
            for other in (old, tags):
                other.send("PING")
                messages = []
                while not messages or messages[-1].code != 202:
                    messages.append(other.wait_for(code, 202))
                self.assertEqual([(["1", str(member.uid), line], {}) for line in ("one", "  \ttwo", "three")],
                                 [(message.fields, message.attributes) for message in messages[:-1]])
        self.assertEqual([text] * 2, self.texts(member))
        old.send("SAY", 1, "one\r\ntwo\n\nthree\x01")
        old.sync()
        self.assertEqual((0, {}), tags.run("ME", 1, "four\nfive")[:2])
        self.assertEqual(["one", "two", "three ", "four", "five"], self.texts(member)[2:])

    def test_most_lines(self):
        """Empty ones count, and one that is longer than allowed says nothing."""
        server = self.start()
        member, old = self.member(server), self.plain(server)
        numbers = [self.say(member, "\n" * 99 + "x", command=command) for command in ("SAY", "ME")]
        for command in ("SAY", "ME"):
            self.assertEqual(542, member.run(command, 1, "\n" * 100 + "x").code)
            self.assertEqual(542, member.run(command, 1, "x" + "\n" * 100).code)
        self.assertEqual(["x", "x"], [message.fields[2] for message in old.sync() if message.code in (300, 301)])
        self.assertEqual(0, member.run("EDIT", numbers[0], "a\n" * 99).code)
        self.assertEqual(542, member.run("EDIT", numbers[0], "a\n" * 100).code)
        self.assertEqual(["a\n" * 99, "\n" * 99 + "x"], self.texts(member))
        self.assert_nothing(old, 300, 301, 353)

    def test_lines_in_a_private_chat(self):
        server = self.start()
        member, guest, old = self.member(server), self.extended(server), self.plain(server)
        member.send("PRIVCHAT")
        cid = member.wait_for(330).fields[0]
        for user in (guest, old):
            member.send("INVITE", user.uid, cid)
            user.wait_for(331)
            user.send("JOIN", cid)
            member.wait_for(302, match=lambda message: message.fields[0] == cid)
        self.assertEqual(0, member.run("SAY", cid, "one\n\ntwo").code)
        self.assertEqual("one\n\ntwo", guest.wait_for(300).fields[2])
        self.assertEqual(["one", "two"], [old.wait_for(300).fields[2] for _ in range(2)])
        self.assertEqual(542, member.run("SAY", cid, "\n" * 100 + "x").code)
        self.assert_nothing(guest, 300)

    def test_ranges(self):
        server = self.start()
        member = self.member(server)
        self.say(member, *map(str, range(1, 61)))
        ids = lambda *attributes: ([int(entry["id"]) for entry in self.entries(member, *attributes)[0]],
                                   member.run("ENTRIES", "c1", *attributes).attributes["more"])
        for attributes, first, last, more in (
                ((), 11, 60, "1"), (("limit=60",), 1, 60, "0"), (("limit=59",), 2, 60, "1"), (("after=0",), 1, 50, "1"),
                (("after=0", "limit=1"), 1, 1, "1"), (("after=57",), 58, 60, "0"), (("before=4",), 1, 3, "0"),
                (("before=30", "limit=2"), 28, 29, "1"), (("after=10", "before=20"), 11, 19, "0"),
                (("after=10", "before=20", "limit=3"), 11, 13, "1"), (("limit=2", "limit=5"), 59, 60, "1"),
                (("unknown=1", "without", "limit=1"), 60, 60, "1"), (("after=60",), 1, 0, "0"), (("before=1",), 1, 0, "0"),
                (("before=0",), 1, 0, "0"), (("after=20", "before=10"), 1, 0, "0"),
                (("after=99999999999999999999999",), 1, 0, "0")):
            with self.subTest(attributes):
                self.assertEqual((list(range(first, last + 1)), more), ids(*attributes))

    def test_errors(self):
        server = self.start()
        member = self.member(server)
        self.say(member, "text")
        self.assert_codes(member, (
            (503, "ENTRIES"), (503, "ENTRIES", ""), (503, "ENTRIES", "1"), (503, "ENTRIES", "c"), (503, "ENTRIES", "c1x"),
            (503, "ENTRIES", "m1"), (540, "ENTRIES", "c2"), (540, "ENTRIES", "b7"), (540, "ENTRIES", "t1"),
            (542, "ENTRIES", "c1", "limit=0"), (542, "ENTRIES", "c1", "limit=201"), (542, "ENTRIES", "c1", "limit="),
            (542, "ENTRIES", "c1", "after=-1"), (542, "ENTRIES", "c1", "before=x"), (542, "ENTRIES", "c1", "sort=last"),
            (503, "EDIT", 1), (503, "EDIT", "x", "text"), (503, "EDIT", "-1", "text"), (542, "EDIT", 1, ""),
            (542, "EDIT", 1, "\n\n"), (542, "EDIT", 1, "\n" * 100 + "x"), (542, "EDIT", 1, "a\x01"), (542, "EDIT", 1, "x" * 65537), (540, "EDIT", 2, "text"),
            (540, "EDIT", 0, "text"), (540, "EDIT", "9" * 40, "text"),
            (503, "DELETEENTRY"), (503, "DELETEENTRY", "c1"), (540, "DELETEENTRY", 2), (540, "DELETEENTRY", 1, "tree=1"),
            (542, "DELETEENTRY", 1, "tree=2"), (503, "SEEN"), (503, "SEEN", "c1"), (503, "SEEN", "c1", "x"),
            (503, "SEEN", 1, 1), (540, "SEEN", "c7", 1), (540, "SEEN", "b7", 1)))
        self.assertEqual(["text"], self.texts(member))

    def test_without_capability_or_tag(self):
        server = self.start()
        commands = (("ENTRIES", "c1"), ("EDIT", 1, "x"), ("DELETEENTRY", 1), ("SEEN", "c1", 1), ("MARKERS",))
        for extension, missing in (("x1 draft=1 transfers=1", commands), ("x1 draft=1 entries=1", commands[1:3])):
            connection = self.member(server, extension=extension)
            for command in missing:
                self.assertEqual(501, connection.run(*command).code)
        plain, member = self.plain(server), self.member(server)
        for command in commands:
            for connection, code in ((plain, 501), (member, 503)):
                connection.send(*command)
                self.assertEqual(code, connection.wait_for(code).code)
        early = self.connect(server)
        early.hello()
        early.negotiate()
        self.assertEqual(516, early.run("ENTRIES", "c1").code)

    def test_idle_time(self):
        server = self.start(member=dict(MEMBER, get_user_info=1))
        member, watcher = self.member(server), self.member(server)
        for command, active in ((("SEEN", "c1", 1), False), (("MARKERS",), False), (("ENTRIES", "c1"), True)):
            before = watcher.info(member.uid)["idle_time"]
            time.sleep(1.1)
            self.assertEqual(0, member.run(*command).code)
            self.assertEqual(active, before != watcher.info(member.uid)["idle_time"], command)

    def test_long_answers(self):
        server = self.start()
        members = [self.member(server), self.member(server, "moderator")]
        for number in range(40):
            self.say(members[number % 2], "%d " % number + "x" * 65000)
        entries, more = self.entries(members[0], "after=0")
        self.assertTrue(0 < len(entries) < 20 and more == "1", len(entries))
        texts = []
        while more == "1":
            texts += [entry["text"] for entry in entries]
            entries, more = self.entries(members[0], "after=" + entries[-1]["id"])
        texts += [entry["text"] for entry in entries]
        self.assertEqual(list(range(40)), [int(text.split()[0]) for text in texts])

    def test_rate_limits(self):
        server = self.start()
        member, other, guest, old = self.member(server), self.member(server), self.extended(server), self.extended(server)
        for command, count in ((("ENTRIES", "c1"), 60), (("EDIT", 99, "x"), 30), (("SEEN", "c1", 0), 120)):
            for number in range(count):
                self.assertNotEqual(541, (member, other)[number % 2].run(*command).code)
            result = member.run(*command)
            self.assertEqual((541, {"retry"}), (result.code, set(result.attributes)))
            self.assertTrue(1 <= int(result.attributes["retry"]) <= 60)
        self.assertEqual((541, 541), (other.run("DELETEENTRY", 99).code, other.run("MARKERS").code))
        # Guests count for their address, and not for the account of a member.
        for number in range(60):
            self.assertEqual(0, (guest, old)[number % 2].run("ENTRIES", "c1").code)
        self.assertEqual((541, 541), (guest.run("ENTRIES", "c1").code, old.run("ENTRIES", "c1").code))
        self.assertEqual(0, self.member(server, "moderator").run("ENTRIES", "c1").code)


class VisibilityTest(HistoryTestCase):
    def test_rights(self):
        """The right decides at the login where the history begins."""
        server = self.start(rights={"none": "read-latest=0 read-history=0"}, none=MEMBER)
        self.say(self.member(server), *map(str, range(1, 31)))
        for login, password, expected in (("member", "secret", range(1, 31)), ("guest", "", range(6, 31)), ("none", "secret", ())):
            with self.subTest(login):
                user = self.extended(server, login, password)
                self.assertEqual(list(map(str, expected)), self.texts(user, "limit=200"))
                self.assertEqual("0", self.entries(user, "after=1", "limit=200")[1])
        sessions = [self.extended(server), self.extended(server, "none", "secret")]
        self.say(sessions[1], "new", "newer")
        self.assertEqual([*map(str, range(6, 31)), "new", "newer"], self.texts(sessions[0]))
        self.assertEqual(["new", "newer"], self.texts(sessions[1]))

    def test_rights_change(self):
        """One that is gained counts at once, one that is lost at the next login."""
        server = self.start(rights={"changing": "read-latest=0 read-history=0"}, changing=MEMBER)
        self.say(self.member(server), *map(str, range(1, 31)))
        user = self.member(server, "changing")
        watcher = self.login(server, "moderator", "secret")
        for setting, count in (("read-latest=0 read-history=0", 0), ("read-latest=1 read-history=0", 25),
                               ("read-latest=0 read-history=0", 25), ("read-latest=0 read-history=1", 30),
                               ("read-latest=0 read-history=0", 30)):
            with self.subTest(setting):
                self.edit(server, "users", lambda text: re.sub(r"(changing:.*rights=)[^:\n]*", r"\g<1>" + setting, text))
                self.reload(server)
                watcher.wait_for(602)
                self.assertEqual(count, len(self.texts(user)))
        self.assertEqual(0, len(self.texts(self.member(server, "changing"))))

    def test_right_is_gained_while_the_database_fails(self):
        server = self.start(rights={"changing": "read-latest=0 read-history=0"}, changing=MEMBER)
        author, user = self.member(server), self.member(server, "changing")
        user.close()
        self.say(author, *map(str, range(10)))
        user = self.member(server, "changing")
        self.say(author, *map(str, range(10, 20)))
        self.assertEqual([*map(str, range(10, 20))], self.texts(user))
        system.move_database(server.path("database"), server.path("moved"))
        author.run("SAY", 1, "not stored")
        self.edit(server, "users", lambda text: text.replace("read-latest=0", "read-latest=1"))
        self.reload(server)
        user.wait_for(602)
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.1)
        self.assertEqual([*map(str, range(20))], self.texts(user))

    def test_what_is_not_visible_does_not_exist(self):
        server = self.start(rights={"none": "read-latest=0 read-history=0 moderate=1"}, none=MEMBER)
        author, none = self.member(server), self.member(server, "none")
        none.close()
        before = self.say(author, "before")
        none = self.member(server, "none")
        after = self.say(author, "after")
        self.assertEqual((540, 540), (none.run("EDIT", before, "x").code, none.run("DELETEENTRY", before).code))
        self.assertEqual(0, author.run("EDIT", before, "changed before").code)
        self.assertEqual(0, author.run("EDIT", after, "changed after").code)
        self.assertEqual(0, author.run("DELETEENTRY", before).code)
        self.assertEqual("changed after", none.wait_for(353).fields[6])
        self.assert_nothing(none, 353, 354)
        self.assertEqual(["1"], [message.fields[2] for message in none.run("MARKERS").messages if message.fields[0] == "c1"])
        self.assertEqual(0, none.run("DELETEENTRY", after).code)

    def test_topic_is_always_sent(self):
        server = self.start(rights={"guest": "read-latest=0"})
        self.assertEqual(0, self.member(server, "moderator").run("TOPIC", 1, "topic").code)
        guest = self.connect(server)
        guest.hello()
        guest.negotiate()
        guest.send("USER", "guest")
        result = guest.run("PASS", "")
        topic = [message for message in result.messages if message.code == 341][0]
        self.assertEqual(("topic", "", "1", "1"), (topic.fields[5], topic.fields[3], topic.attributes["id"], topic.attributes["member"]))
        self.assertEqual(topic.fields[4], topic.attributes["time"])
        self.assertEqual([], self.texts(guest))

    def test_addresses(self):
        """Only the privilege shows the one of a topic, and nothing shows one of an entry."""
        server = self.start(info=dict(MEMBER, get_user_info=1))
        moderator = self.member(server, "moderator")
        moderator.run("TOPIC", 1, "topic")
        self.say(self.extended(server), "text")
        for name, address in (("info", "127.0.0.1"), ("member", "")):
            user = self.connect(server)
            user.hello()
            user.negotiate()
            user.send("USER", name)
            topic = [message for message in user.run("PASS", client.password_hash("secret")).messages if message.code == 341][0]
            self.assertEqual(address, topic.fields[3])
            self.assertNotIn("127.0.0.1", repr(self.entries(user)))


class ChangesTest(HistoryTestCase):
    def test_edit(self):
        server = self.start()
        member, guest = self.member(server), self.extended(server)
        old, unaware = self.plain(server), self.extended(server, extension="x1 draft=1 entries=1")
        number = self.say(member, "one")
        for connection in (old, unaware):
            connection.wait_for(300)
        member.run("NICK", "renamed")
        result = member.run("EDIT", number, "two")
        self.assertEqual((0, {}), result[:2])
        for message in (result.messages[-1], guest.wait_for(353)):
            entry = {**message.named(client.ENTRY_FIELDS), **message.attributes}
            self.assertRegex(entry.pop("edited"), DATE)
            self.assertRegex(entry.pop("time"), DATE)
            self.assertEqual({"conversation": "c1", "id": str(number), "type": "say", "nick": "member", "login": "member",
                              "text": "two", "member": "1"}, entry)
        entry = self.entries(guest)[0][0]
        self.assertEqual(("two", True), (entry["text"], "edited" in entry))
        for connection in (old, unaware):
            self.assert_nothing(connection, 353, 354, 357, 300)

    def test_delete(self):
        server = self.start()
        member, guest, old = self.member(server), self.extended(server), self.plain(server)
        numbers = self.say(member, "one", "two")
        old.sync()
        result = member.run("DELETEENTRY", numbers[0])
        self.assertEqual((0, {}), result[:2])
        self.assertEqual((["c1", str(numbers[0])], {}), (guest.wait_for(354).fields, result.messages[-1].attributes))
        self.assertEqual(540, member.run("DELETEENTRY", numbers[0]).code)
        self.assertEqual(540, member.run("EDIT", numbers[0], "x").code)
        self.assertEqual(["two"], self.texts(guest))
        self.assert_nothing(old, 353, 354, 357, 300, 341)
        server.stop()
        with open(server.path("database"), "rb") as file:
            self.assertEqual([b"two"], re.findall(rb"membermember(one|two)", file.read()))

    def test_owners(self):
        """An entry belongs to the account of a member and to the connection of a guest."""
        server = self.start(password=dict(password="secret"))
        member, second = self.member(server), self.member(server)
        guest, other_guest, moderator = self.extended(server), self.extended(server), self.member(server, "moderator")
        by_member, by_guest = self.say(member, "member"), self.say(guest, "guest")
        for connection, number, code in ((second, by_member, 0), (other_guest, by_member, 516), (moderator, by_member, 516),
                                         (guest, by_guest, 0), (other_guest, by_guest, 516), (member, by_guest, 516)):
            self.assertEqual(code, connection.run("EDIT", number, "changed").code)
        for connection, number in ((other_guest, by_guest), (member, by_guest), (guest, by_member)):
            self.assertEqual(516, connection.run("DELETEENTRY", number).code)
        self.assertEqual(0, moderator.run("DELETEENTRY", by_member).code)
        guest.close()
        self.assertEqual(516, self.extended(server).run("DELETEENTRY", by_guest).code)
        self.assertEqual(0, moderator.run("DELETEENTRY", by_guest).code)
        # The same after a restart, which ends the connections.
        by_member = self.say(member, "member")
        server.restart()
        self.assertEqual(0, self.member(server).run("EDIT", by_member, "again").code)

    def test_too_late(self):
        server = self.start()
        member, moderator = self.member(server), self.member(server, "moderator")
        late, just = self.say(member, "late", "just in time")
        self.query(server, "UPDATE entries SET time = time - 901 WHERE number = ?", late)
        self.query(server, "UPDATE entries SET time = time - 880 WHERE number = ?", just)
        self.assert_codes(member, ((546, "EDIT", late, "x"), (546, "DELETEENTRY", late), (0, "EDIT", just, "x"),
                                   (0, "DELETEENTRY", just)))
        self.assertEqual((516, 0), (moderator.run("EDIT", late, "x").code, moderator.run("DELETEENTRY", late).code))

    def test_topics(self):
        server = self.start(setter=dict(MEMBER, set_topic=1))
        setter, moderator, old = self.member(server, "setter"), self.member(server, "moderator"), self.plain(server)
        for number, topic in enumerate(("one", "two"), 1):
            result = setter.run("TOPIC", 1, topic)
            self.assertEqual((0, {}), result[:2])
            message = result.messages[-1]
            self.assertEqual((str(number), "1", {"id", "time", "member"}),
                             (message.attributes["id"], message.attributes["member"], set(message.attributes)))
            self.assertEqual(topic, old.wait_for(341).fields[5])
        self.assertEqual(["topic", "topic"], [entry["type"] for entry in self.entries(setter)[0]])
        self.assert_codes(setter, ((516, "EDIT", 2, "x"), (516, "DELETEENTRY", 2)))
        self.assert_codes(moderator, ((516, "EDIT", 2, "x"), (0, "DELETEENTRY", 1)))
        self.assert_nothing(old, 341)
        # The current one is replaced by an empty one, for everybody.
        result = moderator.run("DELETEENTRY", 2)
        self.assertEqual([354, 341], [message.code for message in result.messages])
        self.assertEqual((["1", "moderator", "moderator"], "", "3"),
                         (result.messages[1].fields[:3], result.messages[1].fields[5], result.messages[1].attributes["id"]))
        self.assertEqual("", old.wait_for(341).fields[5])
        self.assertEqual([("3", "")], [(entry["id"], entry["text"]) for entry in self.entries(setter)[0]])

    def test_reader_waits_for_nobody(self):
        """Entries can still be read, changed and deleted while somebody does not read what is sent."""
        server = self.start()
        member, sleeper = self.member(server), self.extended(server)
        sleeper.socket.settimeout(5)
        for number in range(30):
            sleeper.send_tagged("ENTRIES", "c1")
        for number in range(80):
            number = self.say(member, "x" * 60000)
        self.assertEqual(0, member.run("EDIT", number, "short", timeout=10).code)
        self.assertEqual("short", self.texts(member, "limit=1")[0])
        self.assert_alive(server)


class AccountsTest(HistoryTestCase):
    def test_delete_with_entries(self):
        server = self.start()
        moderator, member, second = self.member(server, "moderator"), self.member(server), self.plain(server, "member", "secret")
        guest, old = self.extended(server), self.plain(server)
        self.say(member, "one", "two")
        second.send("SAY", 1, "three")
        kept = self.say(guest, "kept")
        member.run("SEEN", "c1", 1)
        old.wait_for(300, match=lambda message: message.fields[2] == "kept")
        result = moderator.run("DELETEUSER", "member", "entries=1")
        self.assertEqual((0, {}), result[:2])
        self.assertEqual([["c1"]], [message.fields for message in result.messages if message.code == 357])
        self.assertEqual(["c1"], guest.wait_for(357).fields)
        self.assertEqual(["kept"], self.texts(guest))
        for connection in (moderator, guest, old):
            self.assert_nothing(connection, 353, 354, 357, 341)
        member.wait_closed()
        second.wait_closed()
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM markers"))
        # Another account with this name has nothing to do with it.
        moderator.run("CREATEUSER", *user_fields("member", "secret"))
        self.assertEqual(516, self.member(server).run("DELETEENTRY", kept).code)

    def test_delete_without_entries(self):
        server = self.start()
        moderator, member = self.member(server, "moderator"), self.member(server)
        number = self.say(member, "one")
        self.assertEqual(0, moderator.run("DELETEUSER", "member", "entries=0").code)
        self.assert_nothing(moderator, 353, 354, 357)
        self.assertEqual([("one", "member")], [(entry["text"], entry["login"]) for entry in self.entries(moderator)[0]])
        moderator.run("CREATEUSER", *user_fields("member", "secret"))
        self.assertEqual((516, 516), (self.member(server).run("EDIT", number, "x").code,
                                      self.member(server).run("DELETEENTRY", number).code))

    def test_effective_rights(self):
        """Clients must know whether they can delete the entries of others, also after a change."""
        server = self.start(rights={"special": "moderate=1 react=0 later-version=1"}, special=MEMBER)
        rights = lambda message: message.attributes["effective"].split()
        special, moderator = self.member(server, "special"), self.member(server, "moderator")
        for connection, expected in ((special, True), (moderator, True), (self.member(server), False)):
            message = connection.run("PRIVILEGES").messages[-1]
            self.assertEqual((602, 23, {"effective"}), (message.code, len(message.fields), set(message.attributes)))
            self.assertEqual(expected, "moderate" in rights(message))
        self.assertFalse({"react", "later-version"} & set(rights(special.run("PRIVILEGES").messages[-1])))
        for other in (self.extended(server), self.member(server, extension="x1 draft=1 entries=1")):
            self.assertEqual("change=" in other.extension, "effective" in other.run("PRIVILEGES").messages[-1].attributes)
        self.edit(server, "users", lambda text: text.replace("moderate=1", "moderate=0"))
        self.reload_with(server)
        self.assertNotIn("moderate", rights(special.wait_for(602)))
        number = self.say(moderator, "text")
        self.assertEqual(516, special.run("DELETEENTRY", number).code)

    def test_needs_the_right_and_the_capability(self):
        server = self.start(manager=dict(MEMBER, delete_accounts=1), victim=MEMBER, other=MEMBER)
        manager = self.member(server, "manager")
        self.say(self.member(server, "victim"), "one")
        self.assertEqual(516, manager.run("DELETEUSER", "victim", "entries=1").code)
        self.assertEqual(542, manager.run("DELETEUSER", "victim", "entries=2").code)
        self.assertIn("victim", server.identities())
        # As before for all others, which can not have sent this on purpose.
        self.assertEqual([], self.login(server, "manager", "secret").exchange("DELETEUSER", "victim", "entries=1"))
        self.assertNotIn("victim", server.identities())
        self.assertEqual(["one"], self.texts(manager))
        self.assertEqual(0, manager.run("DELETEUSER", "other", "entries=0").code)

    def test_delete_oneself_with_the_topic(self):
        server = self.start()
        moderator, guest, old = self.member(server, "moderator"), self.extended(server), self.plain(server)
        moderator.run("TOPIC", 1, "mine")
        for connection in (guest, old):
            connection.wait_for(341)
        self.say(moderator, "one")
        moderator.send_tagged("DELETEUSER", "moderator", "entries=1")
        messages = moderator.wait_closed()
        self.assertEqual("0", [message for message in messages if message.code == 211][0].fields[1])
        self.assertEqual([357, 341], [guest.wait_for(357, 341).code for _ in range(2)])
        topic = old.wait_for(341).fields
        self.assertEqual(("moderator", ""), (topic[2], topic[5]))
        self.assertEqual([("topic", "")], [(entry["type"], entry["text"]) for entry in self.entries(guest)[0]])

    def test_renamed_account(self):
        server = self.start()
        number = self.say(self.member(server), "one")
        self.edit(server, "users", lambda text: text.replace("member:", "new-name:"))
        self.reload_with(server)
        renamed = self.member(server, "new-name")
        self.assertEqual("member", self.entries(renamed)[0][0]["login"])
        self.assertEqual(0, renamed.run("EDIT", number, "two").code)

    def reload_with(self, server):
        watcher = self.login(server, "moderator", "secret")
        self.reload(server)
        watcher.wait_for(602)

    def test_delete_after_another_program_has_renamed_it(self):
        """The session still has the old name if the server has not read the file again."""
        server = self.start()
        member, moderator = self.member(server), self.member(server, "moderator")
        self.say(member, "one")
        self.edit(server, "users", lambda text: text.replace("member:", "new-name:"))
        self.assertEqual(0, moderator.run("DELETEUSER", "new-name", "entries=1").code)
        member.wait_closed()
        self.assertEqual([], self.texts(moderator))

    def test_writing_while_the_account_is_removed(self):
        """Nothing that was written with it is left, whoever was first."""
        server = self.start()
        moderator = self.member(server, "moderator")
        for _ in range(8):
            moderator.run("CREATEUSER", *user_fields("victim", "secret", set_topic=1))
            victims = [self.member(server, "victim"), self.plain(server, "victim", "secret")]

            def write(victim):
                try:
                    for number in range(2000):
                        victim.send("TOPIC" if number % 20 == 0 else "SAY", 1, "from the victim")
                except (client.ProtocolError, OSError):
                    pass

            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                tasks = [pool.submit(write, victim) for victim in victims]
                time.sleep(random.random() * 0.1)
                self.assertEqual(0, moderator.run("DELETEUSER", "victim", "entries=1").code)
                for task in tasks:
                    task.result()
            self.assertEqual([], [entry for entry in self.entries(moderator, "limit=200")[0] if entry["login"] == "victim"])
            self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM entries WHERE login = 'victim'"))
            for victim in victims:
                victim.close()


class UnfinishedDeletionTest(HistoryTestCase):
    """The entries of a deleted account go later if they can't at once."""

    def start_and_fail(self, interrupted="entries"):
        """The account is gone, and its entries, or those on the board, can't be deleted."""
        server = self.start(manager=MODERATOR, member=dict(MEMBER, post_news=1, set_topic=1))
        manager, member = self.member(server, "manager"), self.member(server)
        board = "b%d" % self.query(server, "SELECT number FROM boards WHERE news")[0][0]
        manager.run("TOPIC", 1, "older")
        self.assertEqual(0, member.run("TOPIC", 1, "by the member").code)
        self.assertEqual(0, member.run("WRITE", board, "title", "topic by the member").code)
        self.say(member, "one", "two")
        self.say(manager, "kept")
        # The database can be tried again before the deletion comes to the board.
        for table in {interrupted, "posts"}:
            self.query(server, "CREATE TRIGGER failure_%s BEFORE DELETE ON %s BEGIN SELECT RAISE(ROLLBACK, 'disk is gone'); END" % (table, table))
        self.assertEqual(500, manager.run("DELETEUSER", "member", "entries=1").code)
        member.wait_closed()
        self.assertNotIn("member", server.identities())
        self.assertEqual(1, self.count(server, "accounts", "unwanted"))
        return server, manager, board

    def repair(self, server):
        for name, in self.query(server, "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'failure%'"):
            self.query(server, "DROP TRIGGER " + name)

    def count(self, server, table, condition="login = 'member'"):
        return self.query(server, "SELECT COUNT(*) FROM %s WHERE %s" % (table, condition))[0][0]

    def assert_deleted(self, server):
        self.assertEqual([0, 0, 0], [self.count(server, "entries"), self.count(server, "posts"), self.count(server, "accounts", "unwanted")])
        self.assertNotIn("topic by the member", server.read("news"))

    def test_after_a_failure(self):
        for interrupted in ("entries", "posts"):    # The chat comes first.
            with self.subTest(interrupted):
                server, manager, board = self.start_and_fail(interrupted)
                self.assertGreater(self.count(server, interrupted), 0)
                time.sleep(5.1)
                manager.sync()
                self.repair(server)
                self.reload(server)
                wait_until(lambda: self.count(server, "accounts", "unwanted") == 0)
                self.assertEqual(["c1", board] if interrupted == "entries" else [board], [message.fields[0] for message in manager.sync() if message.code == 357])
                self.assertEqual(["", "kept", "older"], sorted(self.texts(manager)))
                self.assert_deleted(server)

    def test_after_a_crash(self):
        """The topic is not replaced by an older one."""
        server, _, _ = self.start_and_fail()
        server.process.kill()
        server.process.wait()
        self.repair(server)
        server.start()
        self.assert_deleted(server)
        topic = self.login(server).wait_for(341).fields
        self.assertEqual("", topic[5])
        self.assertNotIn("member", topic)
        self.assertEqual(["", "kept", "older"], sorted(self.texts(self.member(server, "manager"))))

    def test_after_a_crash_before_it_has_begun(self):
        """The file has the account no more, but the database could not be told."""
        server = self.start(manager=MODERATOR)
        manager, member = self.member(server, "manager"), self.member(server)
        self.say(member, "one")
        self.say(manager, "kept")
        self.query(server, "CREATE TRIGGER failure BEFORE UPDATE ON accounts WHEN NEW.missing OR NEW.deleted BEGIN SELECT RAISE(ROLLBACK, 'disk is gone'); END")
        manager.run("DELETEUSER", "member", "entries=1")
        member.wait_closed()
        server.process.kill()
        server.process.wait()
        self.repair(server)
        self.assertGreater(self.count(server, "entries"), 0)
        server.start()
        self.assertEqual([0, 0], [self.count(server, "entries"), self.count(server, "accounts", "unwanted")])
        self.assertEqual([(1,)], self.query(server, "SELECT COUNT(*) FROM accounts WHERE deleted IS NOT NULL"))
        self.assertEqual(["kept"], self.texts(self.member(server, "manager")))

    def test_account_that_can_not_be_deleted(self):
        """It stays with its entries, also if it is missing later."""
        if system.user_id() == 0:
            self.skipTest("root can write everywhere")
        server = self.start(manager=MODERATOR)
        server.stop()
        os.mkdir(server.path("folder"))
        os.rename(server.path("users"), server.path("folder/users"))
        server.settings["users"] = "folder/users"
        server.write_config()
        server.start()
        manager, member = self.member(server, "manager"), self.member(server)
        self.say(member, "one")
        self.addCleanup(system.chmod, server.path("folder"), 0o700)
        system.chmod(server.path("folder"), 0o500)
        self.assertEqual(500, manager.run("DELETEUSER", "member", "entries=1").code)
        system.chmod(server.path("folder"), 0o700)
        self.assertEqual(0, self.count(server, "accounts", "unwanted"))
        self.say(member, "two")
        self.assertEqual(["one", "two"], self.texts(member))

    def test_others_go_on(self):
        """A deletion of very many entries is announced once, and nobody has to wait for all of it."""
        server = self.start(other=MEMBER)
        identity = server.identities()["member"]
        server.stop()
        self.query(server, "WITH RECURSIVE numbers (number) AS (SELECT 1 UNION ALL SELECT number + 1 FROM numbers WHERE number < 20000) "
                           "INSERT INTO entries (number, type, time, size, member, identity, nick, login, text) "
                           "SELECT number, 1, strftime('%s', 'now'), 300, 1, ?, 'member', 'member', 'text' FROM numbers", identity)
        self.query(server, "UPDATE store SET reserved = 20000")
        server.start()
        moderator, other, guest = self.member(server, "moderator"), self.member(server, "other"), self.extended(server)
        tag = moderator.send_tagged("DELETEUSER", "member", "entries=1")
        wait_until(lambda: self.count(server, "accounts", "unwanted") == 1)
        self.reload(server)     # This looks for unfinished deletions, and must leave this one alone.
        during = 0
        while self.count(server, "entries") > 0:
            self.say(other, "text")
            during += 1
        self.assertGreater(during, 1)
        self.assertEqual(["c1"], [message.fields[0] for message in moderator.result(tag).messages if message.code == 357])
        self.assertEqual(["c1"], [message.fields[0] for message in guest.sync() if message.code == 357])
        self.assertEqual(during, self.count(server, "entries", "login = 'other'"))


class MarkersTest(HistoryTestCase):
    def marker(self, connection):
        result = connection.run("MARKERS")
        self.assertEqual((0, {}), result[:2])
        message, = [message for message in result.messages if message.code == 356 and message.fields[0] == "c1"]
        connection.pending += [message for message in result.messages if message.code != 356]
        return tuple(map(int, message.fields[1:]))

    def test_markers(self):
        server = self.start()
        one, two, plain = self.member(server), self.member(server), self.plain(server, "member", "secret")
        other = self.member(server, "moderator")
        self.assertEqual((0, 0), self.marker(one))
        numbers = self.say(other, *"abc") + [self.say(one, "own")]
        self.assertEqual((0, 3), self.marker(one))
        for number, expected, sent in ((2, (2, 1), True), (1, (2, 1), False), (0, (2, 1), False), (2, (2, 1), False),
                                       (99999, (4, 0), True), (99999999999999999999, (4, 0), False)):
            with self.subTest(number):
                self.assertEqual((0, {}, []), (lambda result: (result.code, result.attributes, [
                    message for message in result.messages if message.code == 356]))(one.run("SEEN", "c1", number)))
                if sent:
                    self.assertEqual(["c1", *map(str, expected)], two.wait_for(356).fields)
                self.assertEqual(expected, self.marker(two))
        for connection in (plain, other, two):
            self.assert_nothing(connection, 356)
        self.assertEqual((0, 1), self.marker(other))
        other.run("TOPIC", 1, "is no news")
        self.assertEqual((4, 0), self.marker(one))
        server.restart()
        self.assertEqual((4, 0), self.marker(self.member(server)))
        self.assertEqual(numbers[-1] + 2, self.say(self.member(server), "next"))

    def test_new_account(self):
        """What was written before it existed is not unread."""
        server = self.start()
        moderator = self.member(server, "moderator")
        self.say(moderator, *"abc")
        moderator.run("CREATEUSER", *user_fields("new", "secret"))
        self.say(moderator, "d")
        new = self.member(server, "new")
        self.assertEqual((3, 1), self.marker(new))
        self.assertEqual(4, len(self.texts(new)))

    def test_deleted_entries(self):
        server = self.start()
        moderator, member = self.member(server, "moderator"), self.member(server)
        numbers = self.say(moderator, *"abc")
        moderator.run("DELETEENTRY", numbers[2])
        member.run("SEEN", "c1", 3)
        self.assertEqual((2, 0), self.marker(member))
        for number in numbers[:2]:
            moderator.run("DELETEENTRY", number)
        self.assertEqual((2, 0), self.marker(member))
        self.assertEqual(0, moderator.run("SEEN", "c1", 5).code)
        self.assertEqual((0, 0), self.marker(moderator))

    def test_guests(self):
        guest = self.extended(self.start())
        self.assertEqual((516, 516), (guest.run("MARKERS").code, guest.run("SEEN", "c1", 1).code))


class LimitsTest(HistoryTestCase):
    def test_time(self):
        server = self.start()
        member, moderator = self.member(server), self.member(server, "moderator")
        moderator.run("TOPIC", 1, "stays")
        self.say(member, "old", "new")
        self.query(server, "UPDATE entries SET time = time - ? WHERE number < 3", 8 * DAY)
        self.reload(server)
        wait_until(lambda: self.texts(member) == ["stays", "new"])
        self.reload(server, history_time=9 * DAY)
        moderator.run("TOPIC", 1, "another")
        self.query(server, "UPDATE entries SET time = time - ? WHERE number = 1", 2 * DAY)
        self.reload(server, history_time=DAY)
        wait_until(lambda: self.texts(member) == ["new", "another"])
        for connection in (member, moderator):
            self.assert_nothing(connection, 353, 354, 357)

    def test_expires_by_itself(self):
        """At the start, and then every minute."""
        server = self.start()
        self.say(self.member(server), "old", "new")
        server.stop()
        self.query(server, "UPDATE entries SET time = time - ? WHERE number = 1", 8 * DAY)
        server.start()
        self.assertEqual(["new"], self.texts(self.member(server)))

    def test_switched_off(self):
        server = self.start({"history time": 0})
        member, other, moderator = self.member(server), self.member(server), self.member(server, "moderator")
        self.assertEqual(("0", "0"), (member.parameters["history"], member.parameters["edit"]))
        self.assertEqual(1, self.say(member, "one"))
        self.assertEqual("1", other.wait_for(300).attributes["id"])
        moderator.run("TOPIC", 1, "topic")
        self.assertEqual(([], "0"), self.entries(member))
        self.assert_codes(moderator, ((540, "EDIT", 1, "x"), (540, "DELETEENTRY", 1), (540, "DELETEENTRY", 2)))
        self.assertIn(["c1", "0", "0"], [message.fields for message in member.run("MARKERS").messages])
        self.assertEqual([("topic",)], self.query(server, "SELECT text FROM entries"))
        server.restart()
        member = self.member(server)
        self.assertEqual(3, self.say(member, "two"))
        # What was stored is gone when it is switched off.
        self.reload(server, history_time=3600)
        member.wait_for(210)
        self.say(member, "stored")
        self.assertEqual(["topic", "stored"], self.texts(member))
        self.reload(server, history_time=0)
        wait_until(lambda: self.query(server, "SELECT text FROM entries") == [("topic",)])

    def test_size(self):
        """The oldest go first, and nobody has more than a share. All of it is delivered."""
        server = self.start({"history size": 1000000}, **{"m%d" % number: MEMBER for number in range(12)})
        member, watcher = self.member(server), self.member(server, "moderator")
        stored = [member.run("SAY", 1, "%d " % number + "x" * 9780).attributes for number in range(12)]
        self.assertEqual([True] * 10 + [False] * 2, ["id" in attributes for attributes in stored])
        received = [watcher.wait_for(300) for _ in range(12)]
        self.assertEqual([{"id", "time"}] * 10 + [{"time"}] * 2, [set(message.attributes) for message in received])
        self.assertEqual(541, member.run("EDIT", 1, "x" * 12000).code)
        self.assertEqual(0, member.run("EDIT", 1, "shorter").code)
        guests = [self.extended(server) for _ in range(2)]
        self.assertEqual(10, sum("id" in guest.run("SAY", 1, "y" * 9780).attributes for guest in guests for _ in range(6)))
        for number in range(12):
            other = self.member(server, "m%d" % number)
            for _ in range(9):
                self.assertIn("id", other.run("SAY", 1, "z" * 9780).attributes)
        size, = self.query(server, "SELECT SUM(size) FROM entries")[0]
        self.assertTrue(980000 < size <= 1000000, size)
        entries, _ = self.entries(watcher, "after=0", "limit=1")
        self.assertGreater(int(entries[0]["id"]), 10)
        self.assertIn("id", member.run("SAY", 1, "again").attributes)
        self.assertLess(os.path.getsize(server.path("database")), 2500000)

    def test_chat_goes_on_while_entries_expire(self):
        server = self.start()
        server.stop()
        self.query(server, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 60000) INSERT INTO entries "
                           "(number, type, time, size, member, identity, nick, login, text) SELECT i, 1, ?, 250, 1, i, '', '', "
                           "'text' FROM n", int(time.time()))
        self.query(server, "UPDATE store SET reserved = 60000")
        server.start()
        member = self.member(server)
        self.begin_reload(server, history_size=1000000)
        longest = count = 0
        while self.query(server, "SELECT size FROM sizes WHERE name = ''")[0][0] > 1000000:
            start = time.monotonic()
            self.say(member, "text")
            longest = max(longest, time.monotonic() - start)
            count += 1
        self.assertGreater(count, 5)
        self.assertLess(longest, 0.7 * slowness())

    def test_settings(self):
        server = self.start({"history size": 5, "history time": "1.9"})
        member = self.member(server)
        self.assertEqual("1", member.parameters["history"])
        self.assertIn("id", member.run("SAY", 1, "x" * 65536).attributes)


class RestartTest(HistoryTestCase):
    def test_topic(self):
        server = self.start(info=dict(MEMBER, get_user_info=1))
        moderator = self.member(server, "moderator")
        moderator.run("NICK", "the nick")
        moderator.run("TOPIC", 1, "topic")
        before = self.login(server, "info", "secret").wait_for(341).fields
        self.assertEqual(["1", "the nick", "moderator", "127.0.0.1"], before[:4])
        server.restart()
        plain = self.login(server, "info", "secret")
        self.assertEqual(before, plain.wait_for(341).fields)
        self.member(server, "moderator").run("TOPIC", 1, "")
        plain.wait_for(341)
        server.restart()
        self.assertEqual("", self.login(server).wait_for(341).fields[5])

    def test_none_without_a_topic(self):
        server = self.start()
        server.restart()
        self.assert_nothing(self.login(server), 341)

    def test_killed_while_writing(self):
        """All that somebody has received is still there, and no number is used twice."""
        server = self.start()
        known, last = {}, 0
        for _ in range(8):
            writers = [self.member(server), self.member(server, "moderator"), self.plain(server)]
            watcher = self.member(server)
            running = True

            def write(connection):
                try:
                    for number in itertools.count():
                        connection.send_raw(b"@%d " % (number + 1) * (connection is not writers[2]) +
                                            b"SAY 1\x1c%d\x04" % random.randrange(10 ** 12))
                        if number % 10 == 0:
                            time.sleep(0.001)
                except (client.ProtocolError, OSError):
                    pass

            def watch():
                try:
                    while True:
                        message = watcher.wait_for(300)
                        received[int(message.attributes["id"])] = message.fields[2]
                except (client.ProtocolError, OSError):
                    pass

            received = {}
            threads = [threading.Thread(target=write, args=(writer,)) for writer in writers] + [threading.Thread(target=watch)]
            for thread in threads:
                thread.start()
            time.sleep(0.1 + random.random() * 0.3)
            server.process.kill()
            server.process.wait()
            for connection in writers + [watcher]:
                try:
                    connection.socket.shutdown(2)
                except OSError:
                    pass
            for thread in threads:
                thread.join()
            self.assertTrue(received)
            self.assertGreater(min(received), last)
            known.update(received)
            self.assertEqual([("ok",)], self.query(server, "PRAGMA integrity_check"))
            stored = dict(self.query(server, "SELECT number, text FROM entries"))
            self.assertLessEqual(received.items(), stored.items())
            last = max(stored)
            server.start()
            self.assertGreater(self.say(self.member(server), "after the restart"), last)
            last = max(last, self.query(server, "SELECT MAX(number) FROM entries")[0][0])


class OrderTest(HistoryTestCase):
    def test_many_senders(self):
        """All get the same in the same order, which is that of the numbers and of the history."""
        server = self.start()
        senders = [self.member(server) for _ in range(3)] + [self.plain(server) for _ in range(3)] + [
            self.extended(server, extension=WITHOUT_ENTRIES) for _ in range(2)]
        readers = [self.member(server), self.extended(server), self.plain(server), self.extended(server, extension=WITHOUT_ENTRIES)]
        count = 60

        def send(sender):
            for number in range(count):
                sender.send("SAY" if number % 3 else "ME", 1, "%d %d" % (sender.uid, number))
                if number % 20 == 0:
                    sender.sync()

        def receive(reader):
            messages = [reader.wait_for(300, 301) for _ in range(count * len(senders))]
            return [message.fields[2] for message in messages], [message.attributes.get("id") for message in messages]

        with concurrent.futures.ThreadPoolExecutor(len(senders) + len(readers)) as pool:
            results = [pool.submit(receive, reader) for reader in readers]
            for task in [pool.submit(send, sender) for sender in senders]:
                task.result()
            results = [result.result() for result in results]
        texts, numbers = results[0]
        self.assertEqual(list(map(str, range(1, len(texts) + 1))), numbers)
        for others, _ in results[1:]:
            self.assertEqual(texts, others)
        history, more, last = [], "1", 0
        while more == "1":
            entries, more = self.entries(readers[0], "after=%d" % last, "limit=200")
            history += [entry["text"] for entry in entries]
            last = int(entries[-1]["id"])
        self.assertEqual(texts, history)

    def test_edit_against_delete(self):
        """All see the same end, and nothing comes after the deletion."""
        server = self.start()
        member, moderator, watcher = self.member(server), self.member(server, "moderator"), self.member(server)
        for _ in range(25):
            number = self.say(member, "text")
            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                edit = pool.submit(member.run, "EDIT", number, "changed")
                delete = pool.submit(moderator.run, "DELETEENTRY", number)
                self.assertIn(edit.result().code, (0, 540))
                self.assertEqual(0, delete.result().code)
            changes = [message.code for message in watcher.sync() if message.code in (353, 354)]
            self.assertEqual([353, 354] if edit.result().code == 0 else [354], changes)
        self.assertEqual([], self.texts(watcher))

    def test_reload_against_writing(self):
        server = self.start()
        member, watcher = self.member(server), self.member(server, "moderator")
        stop = threading.Event()

        def reload():
            for number in itertools.count():
                if stop.is_set():
                    return
                self.reload(server, history_time=3600 + number, history_size=50000000 - number)

        thread = threading.Thread(target=reload)
        thread.start()
        try:
            numbers = [self.say(member, "text") for _ in range(400)]
        finally:
            stop.set()
            thread.join()
        self.assertEqual(list(range(1, 401)), numbers)
        self.assertEqual(numbers, [int(watcher.wait_for(300).attributes["id"]) for _ in numbers])


class FailureTest(HistoryTestCase):
    def assert_chat_works(self, server, *sessions):
        """Without numbers, and with an error for all that needs the database."""
        for session in sessions:
            result = session.run("SAY", 1, "not stored")
            self.assertEqual((0, {}), result[:2])
            self.assertEqual({"time"}, set([message for message in result.messages if message.code == 300][-1].attributes))
            self.assert_codes(session, ((500, "ENTRIES", "c1"), (500, "EDIT", 1, "x"), (500, "DELETEENTRY", 1),
                                        (500, "SEEN", "c1", 1), (500, "MARKERS")))
        new = self.member(server, extension=client.EXTENSION)
        self.assertEqual((WITHOUT_ENTRIES + " settings=1 monitor=1", {"protocol", "command", "text"}), (new.extension, set(new.parameters)))
        self.assertEqual(501, new.run("ENTRIES", "c1").code)

    def test_while_running(self):
        server = self.start()
        moderator, member = self.member(server, "moderator"), self.member(server)
        moderator.run("TOPIC", 1, "stored topic")
        self.say(member, "stored")
        system.move_database(server.path("database"), server.path("moved"))
        self.assertEqual({}, member.run("SAY", 1, "lost").attributes)
        self.assert_chat_works(server, member, moderator)
        result = moderator.run("TOPIC", 1, "topic")
        self.assertEqual((0, {"time", "member"}), (result.code, set(result.messages[-1].attributes)))
        self.assertEqual("topic", self.login(server).wait_for(341).fields[5])
        self.assertEqual(500, moderator.run("DELETEUSER", "guest", "entries=1").code)
        self.assertIn("guest", server.identities())
        # The parameters stay as they are.
        self.reload(server)
        self.assertIn("store=", member.wait_for(210).fields[1])
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.1)
        number = self.say(member, "stored again")
        self.assertGreater(number, 2)
        self.assertEqual(["stored topic", "stored", "stored again"], self.texts(member))
        self.assertEqual("topic", self.login(server).wait_for(341).fields[5])

    def test_locked(self):
        """It is not read-only, but nothing can be written; the chat goes on at once."""
        server = self.start()
        member = self.member(server)
        self.say(member, "one")
        other_program = sqlite3.connect(server.path("database"), isolation_level=None)
        self.addCleanup(other_program.close)
        other_program.execute("BEGIN IMMEDIATE")
        start = time.monotonic()
        for _ in range(20):
            self.assertEqual({}, member.run("SAY", 1, "not stored").attributes)
        self.assertLess(time.monotonic() - start, 3.0)
        other_program.execute("ROLLBACK")
        time.sleep(5.1)
        self.assertGreater(self.say(member, "two"), 1)
        self.assertEqual(["one", "two"], self.texts(member))

    def test_unusable_at_the_start(self):
        def newer(server):
            self.query(server, "PRAGMA user_version = 99")

        def damaged(server):
            with open(server.path("database"), "r+b") as file:
                file.write(os.urandom(4096))

        def read_only(server):
            system.chmod(server.path("database"), 0o400)

        for damage in (newer, damaged, read_only):
            with self.subTest(damage.__name__):
                server = self.start()
                self.say(self.member(server), "one")
                server.stop()
                damage(server)
                if damage is read_only and os.access(server.path("database"), os.W_OK):
                    continue
                server.start()
                self.assert_chat_works(server)
                plain = self.plain(server)
                plain.send("SAY", 1, "hello")
                self.assertEqual("hello", plain.wait_for(300).fields[2])
                self.assert_nothing(plain, 341)

    def test_full(self):
        """A step that fails stands for a full disk."""
        server = self.start()
        member = self.member(server)
        self.say(member, "one")
        server.stop()
        self.query(server, "CREATE TRIGGER full BEFORE INSERT ON entries WHEN length(NEW.text) > 1000 BEGIN "
                           "SELECT RAISE(ABORT, 'full'); END")
        server.start()
        member = self.member(server)
        result = member.run("SAY", 1, "x" * 2000)
        self.assertEqual((0, {}), result[:2])
        self.assert_alive(server)
        time.sleep(5.1)
        self.assertEqual(["one"], self.texts(member))

    def test_from_the_version_before(self):
        """The identities stay, and entries can be added."""
        server = self.start()
        identities = server.identities()
        server.stop()
        store, = self.query(server, "SELECT identifier FROM store")[0]
        accounts = self.query(server, "SELECT type, identity, name, fields, created FROM accounts")
        os.unlink(server.path("database"))
        self.query(server, "CREATE TABLE store (identifier TEXT NOT NULL)")
        self.query(server, "CREATE TABLE accounts (number INTEGER PRIMARY KEY AUTOINCREMENT, type INTEGER NOT NULL, identity TEXT "
                           "NOT NULL, name TEXT NOT NULL, fields TEXT NOT NULL, created INTEGER NOT NULL, login INTEGER, "
                           "missing INTEGER, deleted INTEGER, UNIQUE (type, identity))")
        self.query(server, "INSERT INTO store VALUES (?)", store)
        for account in accounts:
            self.query(server, "INSERT INTO accounts (type, identity, name, fields, created) VALUES (?, ?, ?, ?, ?)", *account)
        self.query(server, "PRAGMA user_version = 1")
        server.start()
        member = self.member(server)
        self.assertEqual((identities, store), (server.identities(), member.parameters["store"]))
        self.assertEqual(1, self.say(member, "one"))


if __name__ == "__main__":
    unittest.main()
