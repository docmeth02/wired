"""Wired 1.2: replies in the public chat, and the places that deleted entries leave for them."""

import os
import random

import client
import system
from test_history import MEMBER, HistoryTestCase

FIRST_VERSION = client.EXTENSION.replace("change=2", "change=1")


class RepliesTestCase(HistoryTestCase):
    def answer(self, connection, number, text="answer", command="SAY"):
        return int(self.result(connection, 0, command, 1, text, "reply=%d" % number).attributes["id"])

    def result(self, connection, code, *command):
        result = connection.run(*command)
        self.assertEqual(code, result.code, command)
        return result

    def tree(self, connection, *attributes):
        """What each entry answers, or None where only the place is left."""
        entries, _ = self.entries(connection, "after=0", "limit=200", *attributes)
        for entry in entries:
            if "deleted" in entry:
                self.assertEqual(("1", "", "", ""), tuple(entry[key] for key in ("deleted", "nick", "login", "text")))
                self.assertLessEqual(set(entry), {*client.ENTRY_FIELDS, "deleted", "reply"})
        return {int(entry["id"]): (int(entry.get("reply", 0)), None if "deleted" in entry else entry["text"]) for entry in entries}

    def changes(self, connection):
        """The numbers of the entries in the messages, with a sign for those that are gone."""
        return [int(message.fields[1]) * (-1 if message.code == 354 else 1) for message in connection.sync()
                if message.code in (353, 354)]


class RepliesTest(RepliesTestCase):
    def test_messages(self):
        server = self.start()
        member, new = self.member(server), self.extended(server)
        others = self.extended(server, extension=FIRST_VERSION), self.plain(server)
        question = self.say(member, "question")
        for command, code in (("SAY", 300), ("ME", 301)):
            result = self.result(member, 0, command, 1, "answer", "reply=%d" % question)
            own, = [message for message in result.messages if message.code == code]
            for message in (own, new.wait_for(code, match=lambda message: message.fields[2] == "answer")):
                self.assertEqual({"id": result.attributes["id"], "reply": str(question)},
                                 {key: value for key, value in message.attributes.items() if key != "time"})
            for other in others:
                self.assertNotIn("reply", other.wait_for(code, match=lambda message: message.fields[2] == "answer").attributes)
        expected = {1: (0, "question"), 2: (1, "answer"), 3: (1, "answer")}
        self.assertEqual(expected, self.tree(new))
        self.assertEqual({number: (0, text) for number, (_, text) in expected.items()}, self.tree(others[0]))
        self.assertEqual(0, member.run("EDIT", 2, "changed").code)
        self.assertEqual("1", new.wait_for(353).attributes["reply"])
        self.assertNotIn("reply", others[0].wait_for(353).attributes)
        server.restart()
        self.assertEqual({**expected, 2: (1, "changed")}, self.tree(self.member(server)))

    def test_what_can_be_answered(self):
        """Entries of the public chat that exist for the user, also topics."""
        server = self.start(rights={"none": "read-latest=0 read-history=0", "member": "manage-boards=1"}, none=MEMBER)
        member, moderator = self.member(server), self.member(server, "moderator")
        before = self.say(member, "before")
        none = self.member(server, "none")
        self.assertEqual(0, moderator.run("TOPIC", 1, "topic").code)
        topic = int(member.wait_for(341, match=lambda message: message.fields[5] == "topic").attributes["id"])
        self.answer(none, topic)
        board = self.result(member, 0, "CREATEBOARD", "board").attributes["id"]
        post = self.result(member, 0, "WRITE", "b" + board, "post").attributes["id"]
        member.send("PRIVCHAT")
        private = member.wait_for(330).fields[0]
        for connection, code, chat, reply in ((none, 540, 1, before), (member, 540, 1, 99), (member, 540, 1, post), (member, 540, private, topic),
                                              (member, 540, private, 99), (member, 542, 1, "x"), (member, 542, 1, 0),
                                              (member, 542, 1, ""), (member, 540, 1, "9" * 30)):
            for command in ("SAY", "ME"):
                with self.subTest((chat, reply)):
                    self.result(connection, code, command, chat, "text", "reply=%s" % reply)
        member.send("SAY", 1, "text", "reply=99")
        self.assertEqual(["Not Found"], member.wait_for(540).fields)
        # A reply is sent also to those for whom the other entry does not exist.
        number = self.answer(member, before)
        self.assertEqual(str(before), none.wait_for(300, match=lambda message: message.fields[2] == "answer"
                                                    and message.fields[1] == str(member.uid)).attributes["reply"])
        self.assertEqual((before, "answer"), self.tree(none)[number])
        self.answer(none, number)

    def test_first_version_can_not_answer(self):
        """As with any attribute that is unknown, it says the text."""
        server = self.start()
        for extension in (FIRST_VERSION, "x1 draft=1"):
            connection = self.member(server, extension=extension)
            for reply in ("1", "99", "x"):
                self.result(connection, 0, "SAY", 1, "text", "reply=" + reply)
        self.assertEqual({number: (0, "text") for number in range(1, 7)}, self.tree(self.member(server)))

    def test_without_a_history(self):
        server = self.start({"history time": 0})
        member = self.member(server)
        self.result(member, 540, "SAY", 1, "text", "reply=%d" % self.say(member, "question"))

    def test_while_the_database_fails(self):
        """What it answers could not be told, so it is not said."""
        server = self.start()
        member, other = self.member(server), self.member(server)
        question = self.say(member, "question")
        other.sync()
        system.move_database(server.path("database"), server.path("moved"))
        self.result(member, 500, "SAY", 1, "text", "reply=%d" % question)
        self.result(member, 0, "SAY", 1, "text")
        self.assertEqual([{"time"}], [set(message.attributes) for message in other.sync() if message.code == 300])

    def test_without_room(self):
        """A reply that is not stored any more is still one."""
        server = self.start({"history size": 1})
        member, other = self.member(server), self.member(server)
        question = self.say(member, "question")
        while "id" in (attributes := self.result(member, 0, "SAY", 1, "x" * 60000, "reply=%d" % question).attributes):
            pass
        self.assertEqual({}, attributes)
        messages = [message for message in other.sync() if message.code == 300]
        self.assertEqual({"time", "reply"}, set(messages[-1].attributes))


class PlacesTest(RepliesTestCase):
    def test_deletion(self):
        server = self.start()
        member, new = self.member(server), self.extended(server)
        first, plain = self.extended(server, extension=FIRST_VERSION), self.plain(server)
        self.say(member, "question")
        for number in (1, 2, 3, 1):
            self.answer(member, number)
        for watcher in (new, first, plain):
            watcher.sync()
        for number, expected in ((2, [2]), (3, [3]), (1, [1]), (4, [-4, -3, -2]), (5, [-5, -1])):
            with self.subTest(number):
                self.result(member, 0, "DELETEENTRY", number)
                messages = [message for message in new.sync() if message.code in (353, 354)]
                self.assertEqual(expected, [int(message.fields[1]) * (-1 if message.code == 354 else 1) for message in messages])
                for message in messages:
                    if message.code == 353:
                        self.assertEqual(["c1", str(number), "say", "", "", ""], message.fields[:3] + message.fields[4:])
                        self.assertEqual({"deleted": "1", **({"reply": str(number - 1)} if number > 1 else {})}, message.attributes)
                self.assertEqual(expected, self.changes(first))
        self.assertEqual({}, self.tree(new))
        self.assert_nothing(plain, 353, 354)

    def test_place(self):
        """Only its replies can be added to. Whoever does not know replies sees the place as well."""
        server = self.start()
        member, other, moderator = self.member(server), self.extended(server), self.member(server, "moderator")
        self.say(member, "question")
        self.answer(other, 1)
        self.result(moderator, 0, "DELETEENTRY", 1)
        for connection in (member, moderator):
            self.assert_codes(connection, ((540, "EDIT", 1, "text"), (540, "DELETEENTRY", 1)))
        self.assertEqual("1", self.entries(self.extended(server, extension=FIRST_VERSION))[0][0]["deleted"])
        self.assertEqual("1", self.entries(self.extended(server, extension="x1 draft=1 entries=1"))[0][0]["deleted"])
        self.assertEqual(3, self.answer(other, 1))
        self.assertEqual({1: (0, None), 2: (1, "answer"), 3: (1, "answer")}, self.tree(member))
        self.result(other, 0, "DELETEENTRY", 3)
        self.assertEqual({1: (0, None), 2: (1, "answer")}, self.tree(member))

    def test_unread(self):
        server = self.start()
        member, other = self.member(server), self.extended(server)
        self.say(other, "question")
        self.answer(other, 1)
        unread = lambda: [message.fields[2] for message in member.run("MARKERS").messages if message.code == 356 and message.fields[0] == "c1"]
        self.assertEqual(["2"], unread())
        self.result(other, 0, "DELETEENTRY", 1)
        self.assertEqual(["1"], unread())

    def test_current_topic(self):
        server = self.start()
        moderator, member = self.member(server, "moderator"), self.member(server)
        self.result(moderator, 0, "TOPIC", 1, "topic")
        self.answer(member, 1)
        self.result(moderator, 0, "DELETEENTRY", 1)
        messages = [message for message in member.sync() if message.code in (353, 341)]
        self.assertEqual([(353, ""), (341, "")], [(message.code, message.fields[6 if message.code == 353 else 5]) for message in messages[-2:]])
        self.assertEqual({1: (0, None), 2: (1, "answer"), 3: (0, "")}, self.tree(member))
        server.restart()
        self.assertEqual({1: (0, None), 2: (1, "answer"), 3: (0, "")}, self.tree(self.member(server)))

    def test_places_that_are_not_visible(self):
        """Each user gets the messages about the entries that exist for this user."""
        server = self.start(rights={"none": "read-latest=0 read-history=0"}, none=MEMBER)
        member = self.member(server)
        self.say(member, "question")
        self.answer(member, 1)
        none = self.member(server, "none")
        self.answer(member, 2)
        none.sync()
        for number, expected in ((1, []), (2, []), (3, [-3])):
            self.result(member, 0, "DELETEENTRY", number)
            self.assertEqual(expected, self.changes(none))

    def test_account(self):
        """The result is the same as if the entries were deleted one by one, with the latest first."""
        server = self.start(leaving=MEMBER)
        leaving, member, moderator = self.member(server, "leaving"), self.member(server), self.member(server, "moderator")
        self.say(leaving, "question")
        for connection, number in ((leaving, 1), (member, 1), (leaving, 3), (leaving, 4), (member, 2), (leaving, 6)):
            self.answer(connection, number)
        self.result(moderator, 0, "DELETEUSER", "leaving", "entries=1")
        self.assertEqual(["c1"], [message.fields[0] for message in member.sync() if message.code == 357])
        self.assertEqual({1: (0, None), 2: (1, None), 3: (1, "answer"), 6: (2, "answer")}, self.tree(member))
        self.result(member, 0, "DELETEENTRY", 6)
        self.assertEqual({1: (0, None), 3: (1, "answer")}, self.tree(member))

    def test_random_changes(self):
        """A client that only applies the messages has the same as the server."""
        generator = random.Random(self.id())
        server = self.start()
        users = [self.member(server, "moderator"), self.extended(server)]
        watcher, first = self.member(server), self.extended(server, extension=FIRST_VERSION)
        entries, known = {}, []
        for _ in range(60):
            user = generator.randrange(2)
            present = [number for number, (author, _) in entries.items() if author == user]
            if present and generator.random() < 0.45:
                number = generator.choice(present)
                self.result(users[user], 0, "DELETEENTRY", number)
                entries[number] = (None, entries[number][1])
                while number and entries[number][0] is None and number not in [reply for _, reply in entries.values()]:
                    number = entries.pop(number)[1]
            elif entries and generator.random() < 0.8:
                reply = generator.choice(list(entries))
                entries[self.answer(users[user], reply)] = (user, reply)
            else:
                entries[self.say(users[user], "text")] = (user, 0)
        for connection in (watcher, first):
            tree = {}
            known.append(tree)
            for message in connection.sync():
                if message.code == 300:
                    tree[int(message.attributes["id"])] = int(message.attributes.get("reply", 0)), message.fields[2]
                elif message.code == 353:
                    tree[int(message.fields[1])] = int(message.attributes.get("reply", 0)), None
                elif message.code == 354:
                    del tree[int(message.fields[1])]
        self.assertEqual({number: (reply, author is not None) for number, (author, reply) in entries.items()},
                         {number: (reply, text is not None) for number, (reply, text) in known[0].items()})
        self.assertEqual(known, [self.tree(connection) for connection in (watcher, first)])
