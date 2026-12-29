"""Wired 1.2: emojis that members add to entries of the public chat and of boards."""

import os

import client
import system
from harness import account_line, user_fields
from test_boards import GS, WITHOUT_ALL_BOARDS, BoardsTestCase, grants
from test_replies import FIRST_VERSION
from test_rights import rights_line

THUMB, HEART, KEYCAP = "\N{THUMBS UP SIGN}", "\N{HEAVY BLACK HEART}\N{VARIATION SELECTOR-16}", "1\N{VARIATION SELECTOR-16}\N{COMBINING ENCLOSING KEYCAP}"
LIMIT, ACCOUNT_LIMIT = 12, 4


class ReactionsTestCase(BoardsTestCase):
    def react(self, connection, entry, emoji=THUMB, add=1, code=0):
        """The change that all sessions are told, if there is one."""
        connection.sync()
        result = connection.run("REACT", entry, emoji, add)
        self.assertEqual(code, result.code)
        return [message.fields for message in result.messages if message.code == 355]

    def reactions(self, connection, entry, code=0):
        result = connection.run("REACTIONS", entry)
        self.assertEqual(code, result.code)
        return [message.fields for message in result.messages if message.code == 355]

    def summary(self, connection, conversation, entry):
        """The attribute in the list of the entries."""
        found, = [listed for listed in self.listed(connection, conversation) if listed["id"] == str(entry)]
        return found.get("reactions")

    def entries_of_both(self, member):
        """An entry of the chat and one of a board, with their conversations."""
        return ("c1", str(self.say(member, "text"))), ("b" + self.board, self.write(member, "b" + self.board))


class ReactionsTest(ReactionsTestCase):
    def start_with_board(self, **options):
        server = self.start_boards(anna=dict(password="secret"), **options)
        admin = self.extended(server, "admin", "secret")
        self.board = self.create(admin)
        return server, admin

    def test_messages(self):
        server, admin = self.start_with_board()
        member, anna = self.member(server), self.member(server, "anna", nick="Anna")
        guest, first = self.extended(server), self.extended(server, extension=FIRST_VERSION)
        plain = self.plain(server)
        for conversation, entry in self.entries_of_both(member):
            with self.subTest(conversation):
                for connection in (guest, first, plain):
                    connection.sync()
                expected = [[entry, HEART, "1", "Anna", "anna", "1"], [entry, THUMB, "1", "Anna", "anna", "1"],
                            [entry, HEART, "1", "member", "member", "2"], [entry, HEART, "0", "Anna", "anna", "1"]]
                self.assertEqual([expected[0]], self.react(anna, entry, HEART))
                self.assertEqual([expected[1]], self.react(anna, entry))
                self.assertEqual([expected[2]], self.react(member, entry, HEART))
                self.assertEqual([], self.react(member, entry, HEART), "already there")
                self.assertEqual("%s:2:1 %s:1" % (HEART, THUMB), self.summary(member, conversation, entry))
                self.assertEqual("%s:2:1 %s:1:1" % (HEART, THUMB), self.summary(anna, conversation, entry))
                self.assertEqual("%s:2 %s:1" % (HEART, THUMB), self.summary(guest, conversation, entry))
                seen = self.received(guest, 355)
                self.assertEqual([[entry, HEART, "1", "Anna", "anna", "2"], expected[2], expected[1]], self.reactions(guest, entry))
                self.assertEqual([expected[3]], self.react(anna, entry, HEART, 0))
                self.assertEqual([], self.react(anna, entry, HEART, 0), "already gone")
                self.assertEqual(expected, [message.fields for message in seen + self.received(guest, 355)])
                self.assertEqual([], self.received(first, 355, 357))
                self.assertEqual([], self.received(plain, 355, 357))
                self.assertIsNone(self.summary(first, conversation, entry))
                self.assertEqual("%s:1:1 %s:1" % (HEART, THUMB), self.summary(member, conversation, entry))
        server.restart()
        self.assertEqual("%s:1:1 %s:1" % (HEART, THUMB), self.summary(self.member(server), conversation, entry))

    def test_not_in_changes(self):
        server, admin = self.start_with_board()
        member = self.member(server)
        for _, entry in self.entries_of_both(member):
            self.react(member, entry)
            self.assertEqual(0, member.run("EDIT", entry, "changed").code)
            message = admin.wait_for(353, match=lambda message: message.fields[1] == entry)
            self.assertNotIn("reactions", message.attributes)
            self.assertEqual(1, len(self.reactions(member, entry)), "stay")

    def test_who_can(self):
        server, admin = self.start_with_board(users=rights_line(user_fields("mute", "secret"), "react=0") +
                                              rights_line(user_fields("new", "secret"), "read-history=0 read-latest=0") +
                                              account_line(user_fields("open")))
        member = self.member(server)
        entries = self.entries_of_both(member)
        self.assertEqual(0, admin.run("EDITBOARD", self.board, grants(("user", "new", 0, None, None))).code)
        guest, mute, new = self.extended(server), self.member(server, "mute"), self.member(server, "new")
        nobody = self.extended(server, "open")
        for _, entry in entries:
            self.react(member, entry)
            for connection, code, reading in ((guest, 516, 0), (nobody, 516, 0), (mute, 516, 0), (new, 540, 540)):
                self.react(connection, entry, HEART, code=code)
                self.react(connection, entry, THUMB, 0, code=code)
                self.assertEqual(1 if reading == 0 else 0, len(self.reactions(connection, entry, reading)))
            self.assertEqual([], self.received(new, 355))
        first = self.extended(server, "member", "secret", extension=FIRST_VERSION)
        for connection in (first, self.extended(server, "member", "secret", extension=client.TAGS_ONLY)):
            self.assertEqual((501, 501), (connection.run("REACT", 1, THUMB, 1).code, connection.run("REACTIONS", 1).code))

    def test_errors(self):
        server, admin = self.start_with_board()
        member = self.member(server)
        for (_, entry), connection in zip(self.entries_of_both(member), (member, self.member(server, "anna"))):
            for emoji in ("", "a", ":", "+1", "\u00e9", "\u4e2d", THUMB + ":", THUMB + " ", THUMB + "\n", THUMB * 2, "\u202e" + THUMB, "\x85"):
                self.react(connection, entry, emoji, code=542)
            self.react(connection, entry, "a", 0)
            for emoji in (THUMB + "\U0001f3fd", "\U0001f1e9\U0001f1ea", "\U0001f469\u200d\U0001f4bb", KEYCAP):
                self.react(connection, entry, emoji)
        self.assertEqual([503, 503, 503, 503], [member.run(*command).code for command in (
            ("REACT", "x", THUMB, 1), ("REACT", 1, THUMB, 2), ("REACT", 1, THUMB, ""), ("REACTIONS", "x"))])
        self.assertEqual((503, 503), (member.run("REACT", 1, THUMB).code, member.run("REACTIONS").code))
        self.react(member, 999, code=540)
        self.reactions(member, 999, code=540)

    def test_limit(self):
        server, admin = self.start_with_board(first=dict(password="secret"), second=dict(password="secret"))
        self.assertEqual(str(LIMIT), admin.parameters["reactions"])
        self.assertNotIn("reactions", self.extended(server, extension=FIRST_VERSION).parameters)
        member, anna = self.member(server), self.member(server, "anna")
        others = [self.member(server, name) for name in ("first", "second")]
        emojis = [chr(0x1F600 + index) for index in range(LIMIT + 1)]
        entry = self.write(member, "b" + self.board)
        for index, connection in enumerate((member, *others)):
            for emoji in emojis[index * ACCOUNT_LIMIT:(index + 1) * ACCOUNT_LIMIT]:
                self.react(connection, entry, emoji)
            for emoji in emojis[index * ACCOUNT_LIMIT - 1], emojis[LIMIT]:
                self.react(connection, entry, emoji, code=542)
        self.react(member, entry, emojis[0], code=0)
        self.react(anna, entry, emojis[LIMIT], code=542)
        self.react(anna, entry, emojis[0])
        self.assertEqual([emojis[0] + ":2:1"] + [emoji + ":1" for emoji in emojis[1:LIMIT]],
                         self.summary(anna, "b" + self.board, entry).split(" "))
        self.react(member, entry, emojis[1], 0)
        self.react(anna, entry, emojis[LIMIT])

    def test_rate(self):
        server, admin = self.start_with_board()
        member = self.member(server)
        entry = self.say(member, "text")
        codes = [member.run("REACT", entry, THUMB, index % 2).code for index in range(31)]
        self.assertEqual([0] * 30 + [541], codes)
        self.assertEqual(0, member.run("EDIT", entry, "changed").code, "counted on its own")

    def test_deleted_entries(self):
        server, admin = self.start_with_board()
        member = self.member(server)
        board = "b" + self.board
        chat, topic = self.say(member, "text"), self.write(member, board)
        answer = member.run("SAY", 1, "answer", "reply=%d" % chat).attributes["id"]
        self.write(member, "t" + topic)
        for conversation, entry in (("c1", str(chat)), (board, topic)):
            with self.subTest(conversation):
                self.react(member, entry)
                self.assertEqual(0, member.run("DELETEENTRY", entry).code)
                self.react(member, entry, HEART, code=540)
                self.react(member, entry, THUMB, 0, code=540)
                self.reactions(member, entry, code=540)
                self.assertIsNone(self.summary(member, conversation, entry), "the place is left")
        self.react(member, answer)
        self.assertEqual(0, member.run("DELETEENTRY", answer).code)
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM reactions"))

    def test_deleted_accounts(self):
        """With and without the entries, each conversation is announced once, and only to those who know reactions."""
        for entries in ((), ("entries=1",)):
            with self.subTest(entries):
                server, admin = self.start_with_board()
                member, anna = self.member(server), self.member(server, "anna")
                first, guest = self.extended(server, extension=FIRST_VERSION), self.extended(server)
                other = self.create(admin, "Untouched")
                both = self.entries_of_both(member)
                self.write(anna, "b" + self.board)
                for _, entry in both:
                    self.react(anna, entry)
                    self.react(member, entry)
                self.write(member, "b" + other)
                for connection in (first, guest):
                    connection.sync()
                self.assertEqual(0, admin.run("DELETEUSER", "anna", *entries).code)
                conversations = lambda connection: sorted(message.fields[0] for message in self.received(connection, 357))
                self.assertEqual(["b" + self.board, "c1"], conversations(guest))
                self.assertEqual(["b" + self.board] if entries else [], conversations(first))
                for conversation, entry in both:
                    self.assertEqual("%s:1:1" % THUMB, self.summary(member, conversation, entry))
                    self.assertEqual([[entry, THUMB, "1", "member", "member", "1"]], self.reactions(member, entry))

    def test_without_the_store(self):
        server, admin = self.start_with_board()
        member = self.member(server)
        entry = self.say(member, "text")
        system.move_database(server.path("database"), server.path("moved"))
        self.react(member, entry, code=500)
        self.reactions(member, entry, code=500)
        self.assertNotIn("reactions", self.member(server).parameters)
