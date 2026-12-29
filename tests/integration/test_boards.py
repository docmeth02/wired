"""Wired 1.2: boards, who can do what on them, and their topics."""

import concurrent.futures
import itertools
import os
import re
import threading
import time
import unittest

import client
import system
from harness import account_line, group_fields, user_fields, wait_until
from test_history import DATE, HistoryTestCase
from test_rights import MANAGER, RightsTestCase, rights_line

GS, RS = "\x1d", "\x1e"
WITHOUT_ALL_BOARDS = "manage-boards=0"
NEWS = "1"      # the board that every server has
WITHOUT_BOARDS = client.EXTENSION.replace(" boards=1", "")
WITHOUT_CHANGE = "x1 draft=1 entries=1 boards=1"
# "manage-boards" follows from the first and "moderate" from the second one.
ADMIN = dict(password="secret", edit_accounts=1, clear_news=1, create_accounts=1, delete_accounts=1, elevate_privileges=1)


def grants(*items):
    """The attribute "access" for ("user" or "group", name, read, topics, replies); None is not set."""
    return "access=" + GS.join(RS.join((kind, name) + tuple("" if value is None else str(value) for value in values))
                               for kind, name, *values in items)


class BoardsTestCase(HistoryTestCase):
    def start_boards(self, users="", groups="", config=None, **accounts):
        """With "admin", who can do everything, "member" and "guest"."""
        accounts = {"admin": ADMIN, "member": dict(password="secret"), "guest": {}, **accounts}
        lines = "".join(account_line(user_fields(name, **fields)) for name, fields in accounts.items())
        return self.start_server(config, files={"users": lines + users, "groups": groups})

    def create(self, connection, name="Board", *attributes):
        result = connection.run("CREATEBOARD", name, *attributes)
        self.assertEqual(0, result.code)
        return result.attributes["id"]

    def boards(self, connection, code=0):
        """The attributes of all boards but the one of the news, by number."""
        result = connection.run("BOARDS")
        self.assertEqual(code, result.code)
        boards = {message.fields[0]: {"name": message.fields[1], **message.attributes} for message in result.messages
                  if message.code == 360}
        connection.pending += [message for message in result.messages if message.code != 360]
        return {number: board for number, board in boards.items() if number != NEWS}

    def write(self, connection, conversation, text="text", *attributes):
        result = connection.run("WRITE", conversation, text, *attributes)
        self.assertEqual(0, result.code)
        connection.pending += result.messages
        return result.attributes["id"]

    def listed(self, connection, conversation, *attributes, code=0):
        result = connection.run("ENTRIES", conversation, *attributes)
        self.assertEqual(code, result.code)
        connection.pending += [message for message in result.messages if message.code != 350]
        return [{**message.named(client.ENTRY_FIELDS), **message.attributes} for message in result.messages
                if message.code == 350]

    def numbers(self, connection, conversation, *attributes):
        return [entry["id"] for entry in self.listed(connection, conversation, *attributes)]

    def received(self, connection, *codes):
        """All messages with these codes until now."""
        messages = connection.sync()
        return [message for message in messages if message.code in codes]

    def can(self, connection, board):
        """What the session can do according to its own list: read, start topics, reply."""
        attributes = self.boards(connection).get(board)
        return "" if attributes is None else "r" + ("t" if "write" in attributes else "") + ("a" if "answer" in attributes else "")


class BoardsTest(BoardsTestCase):
    def test_create_and_list(self):
        server = self.start_boards()
        admin, member, guest = self.extended(server, "admin", "secret"), self.member(server), self.extended(server)
        result = admin.run("CREATEBOARD", "Plans", "about=What we want", "bulletin=1")
        self.assertEqual((0, {"id": "2"}), result[:2])
        self.assertEqual([361], [message.code for message in result.messages if message.code != 302])
        common = {"name": "Plans", "about": "What we want", "bulletin": "1", "position": "2", "topics": "0"}
        self.assertEqual({"2": {**common, "write": "1", "answer": "1", "unread": "0", "closed": "0", "access": ""}}, self.boards(admin))
        self.assertEqual({"2": {**common, "write": "1", "answer": "1", "unread": "0"}}, self.boards(member))
        self.assertEqual({"2": common}, self.boards(guest))
        for connection in (member, guest):
            message = connection.wait_for(361)
            self.assertEqual((["2", "Plans"], self.boards(connection)["2"]), (message.fields, {"name": "Plans", **message.attributes}))
        for connection in (admin, member, guest):
            message = next(message for message in connection.run("BOARDS").messages if message.code == 360)
            self.assertEqual(([NEWS, "News"], "1", "1"), (message.fields, message.attributes["news"], message.attributes["position"]))

    def test_order(self):
        server = self.start_boards()
        admin = self.extended(server, "admin", "secret")
        for name, position in (("a", 7), ("b", 0), ("c", 999999999), ("d", None), ("e", 7)):
            self.create(admin, name, *([] if position is None else ["position=%d" % position]))
        self.assertEqual(["b", "a", "e", "c", "d"], [board["name"] for board in self.boards(admin).values()])
        self.assertEqual("999999999", self.boards(admin)["5"]["position"])
        self.assertEqual(0, admin.run("EDITBOARD", 3, "position=8").code)
        self.assertEqual(["a", "e", "b", "c", "d"], [board["name"] for board in self.boards(admin).values()])
        server.restart()
        self.assertEqual(["a", "e", "b", "c", "d"],
                         [board["name"] for board in self.boards(self.extended(server, "admin", "secret")).values()])

    def test_edit_and_delete(self):
        server = self.start_boards()
        admin, member = self.extended(server, "admin", "secret"), self.member(server)
        board = self.create(admin, "Old", "about=text", "bulletin=1")
        topic = self.write(member, "b" + board)
        member.sync()
        self.assertEqual(0, admin.run("EDITBOARD", board, "name=New").code)
        self.assertEqual({"name": "New", "about": "text", "bulletin": "1", "write": "1", "answer": "1", "position": "2",
                          "topics": "1", "last": topic, "unread": "0"},
                         {"name": member.wait_for(361).fields[1], **self.boards(member)[board]})
        self.assertEqual(0, admin.run("EDITBOARD", board, "about=", "bulletin=0").code)
        self.assertEqual({"position", "topics", "last", "unread", "write", "answer"}, set(member.wait_for(361).attributes))
        self.assertEqual(0, admin.run("EDITBOARD", board).code)
        self.assertEqual("New", member.wait_for(361).fields[1])
        self.assertEqual((0, []), (admin.run("DELETEBOARD", board).code, self.received(admin, 361)))
        self.assertEqual([board], member.wait_for(362).fields)
        self.assertEqual({}, self.boards(member))
        for command in (("EDITBOARD", board, "name=x"), ("DELETEBOARD", board), ("ENTRIES", "b" + board),
                        ("ENTRIES", "t" + topic), ("WRITE", "t" + topic, "x"), ("EDIT", topic, "x"), ("DELETEENTRY", topic)):
            self.assertEqual(540, admin.run(*command).code, command)
        # Neither the number of a board nor that of an entry is used again, also after a restart.
        server.restart()
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM posts"))
        admin = self.extended(server, "admin", "secret")
        self.assertEqual("3", self.create(admin))
        self.assertGreater(int(self.write(admin, "b3")), int(topic))

    def test_errors(self):
        server = self.start_boards(groups=account_line(group_fields("Crew")))
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin)
        topic = self.write(admin, "b" + board)
        reply = self.write(admin, "t" + topic)
        other = self.write(admin, "b" + board)
        user = RS.join(("user", "member", "1", "", ""))
        self.assert_codes(admin, (
            (503, "CREATEBOARD"), (542, "CREATEBOARD", ""), (542, "CREATEBOARD", "x" * 101), (542, "CREATEBOARD", "a\nb"),
            (542, "CREATEBOARD", "x", "about=" + "x" * 1001), (542, "CREATEBOARD", "x", "about=a\tb"),
            (542, "CREATEBOARD", "x", "closed=2"), (542, "CREATEBOARD", "x", "closed="), (542, "CREATEBOARD", "x", "bulletin=yes"),
            (542, "CREATEBOARD", "x", "position=1000000000"), (542, "CREATEBOARD", "x", "position=-1"),
            (542, "CREATEBOARD", "x", "access=user"), (542, "CREATEBOARD", "x", "access=" + user + GS),
            (542, "CREATEBOARD", "x", "access=" + user + GS + user), (542, "CREATEBOARD", "x", "access=" + user.replace("1", "2")),
            (542, "CREATEBOARD", "x", "access=" + user.replace("user", "User")), (542, "CREATEBOARD", "x", "access=" + user + RS),
            (542, "CREATEBOARD", "x", grants(("user", "", 1, 1, 1))),
            (513, "CREATEBOARD", "x", grants(("user", "nobody", 1, None, None))),
            (513, "CREATEBOARD", "x", grants(("group", "member", None, 0, None))),
            (513, "CREATEBOARD", "x", grants(("user", "Crew", 1, 1, 1))),
            (503, "EDITBOARD"), (503, "EDITBOARD", "x"), (540, "EDITBOARD", 0), (540, "EDITBOARD", 9), (540, "EDITBOARD", "9" * 30),
            (542, "EDITBOARD", board, "name="), (542, "EDITBOARD", board, "name=" + "x" * 101), (542, "EDITBOARD", board, "news=2"),
            (503, "DELETEBOARD"), (503, "DELETEBOARD", "b2"), (540, "DELETEBOARD", 0), (540, "DELETEBOARD", 9),
            (516, "DELETEBOARD", NEWS), (516, "EDITBOARD", board, "news=1"),
            (540, "ENTRIES", "b9"), (540, "ENTRIES", "b0"), (540, "ENTRIES", "t9"), (540, "ENTRIES", "t" + reply),
            (503, "ENTRIES", "b"), (542, "ENTRIES", "b" + board, "sort=first"), (542, "ENTRIES", "b" + board, "sort="),
            (542, "ENTRIES", "t" + topic, "sort=last"),
            (540, "SEEN", "b9", 1), (540, "SEEN", "t" + reply, 1), (540, "SEEN", "t9", 1),
            (540, "DELETEENTRY", reply, "tree=1"), (540, "DELETEENTRY", 99, "tree=1"),
            (542, "EDIT", topic, "x", "title=" + "x" * 201), (542, "EDIT", topic, "x", "title=a\nb"),
            (540, "EDIT", 99, "text"), (540, "EDIT", 99, "a\nb"), (542, "EDIT", topic, "\n\n"), (542, "EDIT", topic, "x" * 65537)))
        writer = self.member(server)
        self.assert_codes(writer, (
            (503, "WRITE", "b" + board), (503, "WRITE", board, "x"), (542, "WRITE", "b" + board, ""), (542, "WRITE", "b" + board, "\n"),
            (542, "WRITE", "b" + board, "a\x01"), (542, "WRITE", "b" + board, "x" * 65537),
            (542, "WRITE", "b" + board, "x", "title=" + "x" * 201), (542, "WRITE", "t" + topic, "x", "reply=0"),
            (542, "WRITE", "t" + topic, "x", "reply=x"), (540, "WRITE", "c1", "x"), (540, "WRITE", "c2", "x"), (540, "WRITE", "b9", "x"),
            (540, "WRITE", "t9", "x"), (540, "WRITE", "t" + reply, "x"), (540, "WRITE", "t" + topic, "x", "reply=" + other),
            (540, "WRITE", "t" + topic, "x", "reply=99")))
        self.assertEqual([(1, "News"), (2, "Board")], self.query(server, "SELECT number, name FROM boards ORDER BY number"))
        self.assertEqual([(3,)], self.query(server, "SELECT COUNT(*) FROM posts"))
        self.assertEqual({"name": "Board", "position": "2", "topics": "2", "last": other, "unread": "0", "write": "1", "answer": "1",
                          "closed": "0", "access": ""}, self.boards(admin)[board])

    def test_limit_of_the_access(self):
        """The complete list counts, and not only what is sent."""
        names = ["%03d" % number + "x" * 900 for number in range(37)]
        server = self.start_boards(users="".join(account_line(user_fields(name)) for name in names))
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Board", grants(*(("user", name, 1, 1, 1) for name in names[:30])))
        before = self.boards(admin)[board]
        self.assertEqual(542, admin.run("EDITBOARD", board, "name=x", grants(*(("user", name, 1, 1, 1) for name in names[30:]))).code)
        self.assertEqual(before, self.boards(admin)[board])
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(*(("user", name, None, None, None) for name in names[:7])),).code)
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(*(("user", name, 1, 1, 1) for name in names[30:]))).code)
        self.assertEqual(names[7:], [item.split(RS)[1] for item in self.boards(admin)[board]["access"].split(GS)])

    def test_without_the_right(self):
        server = self.start_boards()
        admin, member, guest = self.extended(server, "admin", "secret"), self.member(server), self.extended(server)
        board = self.create(admin)
        for connection in (member, guest):
            self.assert_codes(connection, ((516, "CREATEBOARD", "x"), (516, "EDITBOARD", board, "name=x"), (516, "EDITBOARD", 99),
                                           (516, "DELETEBOARD", board), (516, "DELETEBOARD", 99), (516, "CREATEBOARD", "x", "access=x")))
        self.assertEqual(["Board"], [attributes["name"] for attributes in self.boards(member).values()])

    def test_other_sessions(self):
        """Plain ones, and those that don't know boards, never learn that there are any."""
        server = self.start_boards()
        admin = self.extended(server, "admin", "secret")
        others = [self.plain(server, "admin", "secret"), self.extended(server, "admin", "secret", extension=WITHOUT_BOARDS),
                  self.extended(server, "admin", "secret", extension=client.TAGS_ONLY)]
        board = self.create(admin)
        topic = self.write(admin, "b" + board)
        self.write(admin, "t" + topic)
        for command in (("EDIT", topic, "x"), ("DELETEENTRY", topic, "tree=1"), ("SEEN", "b" + board, 9), ("DELETEBOARD", board)):
            self.assertEqual(0, admin.run(*command).code)
        for other in others:
            self.assertEqual([], [message for message in other.sync() if message.code not in (200, 302)])
        board = self.create(admin)
        topic = self.write(admin, "b" + board)
        for command in (("BOARDS",), ("CREATEBOARD", "x"), ("EDITBOARD", board), ("DELETEBOARD", board), ("WRITE", "b" + board, "x")):
            self.assertEqual([501, 501], [other.run(*command).code for other in others[1:]], command)
            others[0].send(*command)
            self.assertEqual(501, others[0].wait_for(501).code)
        for command in (("ENTRIES", "b" + board), ("ENTRIES", "t" + topic), ("SEEN", "b" + board, 1), ("SEEN", "t" + topic, 1),
                        ("EDIT", topic, "x"), ("DELETEENTRY", topic), ("DELETEENTRY", topic, "tree=1")):
            self.assertEqual(540, others[1].run(*command).code, command)
        self.assertEqual(["c1"], [message.fields[0] for message in others[1].run("MARKERS").messages if message.code == 356])
        early = self.connect(server)
        early.hello()
        early.negotiate()
        self.assertEqual((516, 516), (early.run("BOARDS").code, early.run("WRITE", "b2", "x").code))

    def test_without_change(self):
        """Such a client only gets what is new."""
        server = self.start_boards()
        admin, member = self.extended(server, "admin", "secret"), self.member(server, extension=WITHOUT_CHANGE)
        board = self.create(admin)
        topic = self.write(member, "b" + board)
        self.assertEqual((0, 0), (admin.run("EDIT", self.write(admin, "t" + topic), "x").code, admin.run("DELETEENTRY", topic, "tree=1").code))
        self.assertEqual([361, 352, 352], [message.code for message in member.sync() if message.code in range(350, 370)])
        self.assertEqual((501, 501), (member.run("EDIT", topic, "x").code, member.run("DELETEENTRY", topic).code))


class DeletedAccountTest(BoardsTestCase):
    """What was set for an account or a group on a board counts as long as somebody is logged in with it."""

    def boards_during(self, server, command):
        """The boards that "eve" gets while the admin runs a command, before and after which there are more requests."""
        sessions = [self.extended(server, "eve", "secret") for _ in range(4)]
        done = threading.Event()

        def request(session):
            try:
                while not done.wait(0.002):
                    session.send_tagged("BOARDS")
            except OSError:
                pass    # The server has ended the session.

        with concurrent.futures.ThreadPoolExecutor(len(sessions)) as executor:
            futures = [executor.submit(request, session) for session in sessions]
            time.sleep(0.02)
            self.assertEqual(0, command().code)
            done.set()
            for future in futures:
                future.result()
        return {message.fields[0] for session in sessions for message in (session.sync() if self.stays else session.wait_closed())
                if message.code in (360, 361)}

    def test_account(self):
        self.stays = False
        server = self.start_boards(groups=account_line(group_fields("Crew")))
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Secret", "closed=1", grants(("group", "Crew", 1, 1, 1)))
        for _ in range(8):
            self.assertEqual(0, admin.run("CREATEUSER", *user_fields("eve", "secret", "Crew")).code)
            self.assertEqual(0, admin.run("EDITBOARD", board, grants(("user", "eve", 0, 0, 0))).code)
            boards = self.boards_during(server, lambda: admin.run("DELETEUSER", "eve"))
            # Windows drops what has not been read yet when the server ends a connection.
            self.assertEqual({NEWS}, boards | {NEWS} if system.WINDOWS else boards)

    def test_group(self):
        self.stays = True
        server = self.start_boards()
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Secret")
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("eve", "secret"), "rights=read-boards=0").code)
        for _ in range(8):
            self.assertEqual(0, admin.run("CREATEGROUP", *group_fields("Denied"), "rights=read-boards=1").code)
            self.assertEqual(0, admin.run("EDITBOARD", board, grants(("group", "Denied", 0, 0, 0))).code)
            self.assertEqual(0, admin.run("EDITUSER", *user_fields("eve", "secret", "Denied")).code)
            self.assertEqual({NEWS}, self.boards_during(server, lambda: admin.run("DELETEGROUP", "Denied")))

    def test_account_that_is_missing_for_a_long_time(self):
        """The database forgets it, but it still has a session if nobody has told the server to read the file again."""
        server = self.start_boards(account_line(user_fields("eve", "secret")))
        admin, eve = self.extended(server, "admin", "secret"), self.extended(server, "eve", "secret")
        board = self.create(admin, "Secret", grants(("user", "eve", 0, 0, 0)))
        self.edit(server, "users", lambda text: re.sub(r"eve:.*\n", "", text))
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("one")).code)
        self.query(server, "UPDATE accounts SET missing = 1 WHERE name = 'eve'")
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("two")).code)
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM access"))
        # Sessions stay as they are if the file can't be read.
        os.rename(server.path("users"), server.path("saved"))
        self.reload(server)
        os.rename(server.path("saved"), server.path("users"))
        self.assertEqual({}, self.boards(eve))
        self.assertEqual({board}, set(self.boards(admin)))
        self.reload(server)
        eve.wait_closed()


class AccessTest(BoardsTestCase):
    def test_order_of_the_rules(self):
        """All combinations of the right, a closed board, and the values for group and account."""
        cases = list(itertools.product((0, 1), (None, 0, 1), (None, 0, 1)))
        users = "".join(rights_line(user_fields("u%d" % right, "secret", "g%d" % right),
                                    "read-boards=1") for right in (0, 1))
        groups = "".join(rights_line(group_fields("g%d" % right), "read-boards=1 start-topics=%d write-replies=%d" % (right, right))
                         for right in (0, 1))
        server = self.start_boards(users, groups)
        admin = self.extended(server, "admin", "secret")
        sessions = [self.member(server, "u0"), self.member(server, "u1")]
        for closed, group, user in cases:
            attributes = ("closed=%d" % closed, grants(*(("group", "g%d" % right, 1, group, group) for right in (0, 1)),
                                                       *(("user", "u%d" % right, None, user, user) for right in (0, 1))))
            board = self.create(admin, "Board", *attributes)
            for right, session in enumerate(sessions):
                expected = user if user is not None else group if group is not None else 0 if closed else right
                with self.subTest(right=right, closed=closed, group=group, user=user):
                    self.assertEqual("rta" if expected else "r", self.can(session, board))
            self.assertEqual("rta", self.can(admin, board))
            self.assertEqual(0, admin.run("DELETEBOARD", board).code)

    def test_reading(self):
        """The same for reading, without which nothing else is possible."""
        users = "".join(rights_line(user_fields("u%d" % right, "secret", "g%d" % right)) for right in (0, 1))
        groups = "".join(rights_line(group_fields("g%d" % right), "read-boards=%d start-topics=1 write-replies=1" % right)
                         for right in (0, 1))
        server = self.start_boards(users, groups)
        admin = self.extended(server, "admin", "secret")
        sessions = [self.member(server, "u0"), self.member(server, "u1")]
        board = self.create(admin)
        for closed, group, user in itertools.product((0, 1), (None, 0, 1), (None, 0, 1)):
            self.assertEqual(0, admin.run("EDITBOARD", board, "closed=%d" % closed, grants(
                *(("group", "g%d" % right, group, 1, 1) for right in (0, 1)), *(("user", "u%d" % right, user, 1, 1) for right in (0, 1)))).code)
            for right, session in enumerate(sessions):
                expected = user if user is not None else group if group is not None else 0 if closed else right
                with self.subTest(right=right, closed=closed, group=group, user=user):
                    self.assertEqual("rta" if expected else "", self.can(session, board))
                    session.pending.clear()

    def test_what_can_be_done(self):
        """The attributes tell the truth."""
        server = self.start_boards(reader=dict(password="secret"), starter=dict(password="secret"), answerer=dict(password="secret"))
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Board", "closed=1", grants(("user", "reader", 1, None, None), ("user", "starter", 1, 1, 0),
                                                               ("user", "answerer", 1, 0, 1), ("user", "member", None, 1, 1),
                                                               ("user", "guest", 1, 1, 1)))
        topic = self.write(admin, "b" + board)
        for name, start, answer in (("reader", 516, 516), ("starter", 0, 516), ("answerer", 516, 0), ("member", 540, 540)):
            with self.subTest(name):
                session = self.member(server, name)
                self.assertEqual((start, answer), (session.run("WRITE", "b" + board, "x").code, session.run("WRITE", "t" + topic, "x").code))
        guest = self.extended(server)
        self.assertEqual((0, 0), (guest.run("WRITE", "b" + board, "x").code, guest.run("WRITE", "t" + topic, "x").code))
        self.assertEqual(516, guest.run("SEEN", "b" + board, 1).code)

    def test_unreadable_boards_do_not_exist(self):
        """Every command fails as if the number had never been assigned, and nothing else tells about them."""
        server = self.start_boards(moderator=dict(password="secret", clear_news=1, delete_accounts=1))
        admin, moderator, guest = self.extended(server, "admin", "secret"), self.member(server, "moderator"), self.extended(server)
        board = self.create(admin, "Secret", "closed=1")
        topic = self.write(admin, "b" + board, "secret")
        reply = self.write(admin, "t" + topic, "secret")
        for session in (moderator, guest):
            for command in (("ENTRIES", "b%s"), ("ENTRIES", "t%s"), ("WRITE", "b%s", "x"), ("WRITE", "t%s", "x"), ("EDIT", "%s", "x"),
                            ("EDIT", "%s", "a\nb"), ("DELETEENTRY", "%s"), ("DELETEENTRY", "%s", "tree=1"), ("SEEN", "b%s", 1),
                            ("SEEN", "t%s", 1), ("SEEN", "b%s", "x"), ("WRITE", "t%s", "x", "reply=" + reply)):
                numbers = (board, "77") if "b%s" in command else (topic, "77")
                results = [session.run(*(str(argument).replace("%s", number) for argument in command)) for number in numbers]
                with self.subTest(command):
                    self.assertEqual(results[0][:2], results[1][:2])
                    self.assertIn(results[0].code, (540, 542, 503))
            self.assertEqual({}, self.boards(session))
        own = self.create(admin, "Open")
        self.assertEqual(540, moderator.run("WRITE", "t" + self.write(admin, "b" + own), "x", "reply=" + reply).code)
        self.assertEqual({"c1", "b1", "b" + own}, {message.fields[0] for message in moderator.run("MARKERS").messages if message.code == 356})
        for session in (moderator, guest):
            session.sync()
        self.assertEqual((0, 0, 0), (admin.run("EDIT", topic, "x").code, admin.run("DELETEENTRY", reply).code,
                                     admin.run("DELETEBOARD", board).code))
        for session in (moderator, guest):
            self.assert_nothing(session, 352, 353, 354, 357, 361, 362)

    def test_changes_of_the_board(self):
        """Who gains and loses what, and gets which message."""
        server = self.start_boards(groups=account_line(group_fields("Crew")),
                                   users=account_line(user_fields("crew", "secret", "Crew")))
        admin, member, crew = self.extended(server, "admin", "secret"), self.member(server), self.member(server, "crew")
        board = self.create(admin)
        steps = (
            (("closed=1",), [361, "closed"], [362], [362]),
            (("name=x",), [361], [], []),
            ((grants(("group", "Crew", 1, None, None)),), [361], [], [361, ""]),
            ((grants(("user", "crew", None, None, 1)),), [361], [], [361, "a"]),
            ((grants(("user", "crew", 0, None, 1)),), [361], [], [362]),
            ((grants(("user", "crew", None, None, None)),), [361], [], [361, ""]),
            (("closed=0", grants(("group", "Crew", None, None, None))), [361], [361, "ta"], [361, "ta"]))
        for connection in (admin, member, crew):
            connection.sync()
        for attributes, *expected in steps:
            result = admin.run("EDITBOARD", board, *attributes)
            self.assertEqual(0, result.code)
            admin.pending += result.messages
            for name, connection, (code, *can) in (("admin", admin, expected[0]), *(
                    (name, connection, wanted or (None,)) for name, connection, wanted in (("member", member, expected[1]),
                                                                                           ("crew", crew, expected[2])))):
                messages = self.received(connection, 361, 362)
                with self.subTest(attributes, name=name):
                    self.assertEqual([code] if code else [], [message.code for message in messages])
                    if can and name != "admin":
                        self.assertEqual(can[0], ("t" if "write" in messages[0].attributes else "") + (
                            "a" if "answer" in messages[0].attributes else ""))
                        self.assertNotIn("closed", messages[0].attributes)
                        self.assertNotIn("access", messages[0].attributes)

    def test_changes_of_accounts(self):
        """The 361 and 362 follow the 602, also in sessions of others and after a change by another program."""
        users = (account_line(user_fields("crew", "secret", "Crew")) + account_line(user_fields("other", "secret")) +
                 rights_line(user_fields("lonely", "secret"), "read-boards=0"))
        server = self.start_boards(users, account_line(group_fields("Crew")))
        admin = self.extended(server, "admin", "secret")
        closed = self.create(admin, "Closed", "closed=1", grants(("group", "Crew", 1, 1, 1)))
        opened = self.create(admin, "Open")
        crew, other, lonely = self.member(server, "crew"), self.member(server, "other"), self.member(server, "lonely")
        everything = [(361, NEWS), (361, closed), (361, opened)]
        for name, connection, command, expected in (
                ("removed from the group", crew, ("EDITUSER", *user_fields("crew", "secret")), [(362, closed)]),
                ("added to the group", crew, ("EDITUSER", *user_fields("crew", "secret", "Crew")), [(361, closed)]),
                ("no change", crew, ("EDITUSER", *user_fields("crew", "secret", "Crew")), []),
                ("right of the group", crew, ("EDITGROUP", *group_fields("Crew"), "rights=read-boards=0"), [(362, opened)]),
                ("right again", crew, ("EDITGROUP", *group_fields("Crew"), "rights=read-boards="), [(361, opened)]),
                ("only write", crew, ("EDITGROUP", *group_fields("Crew"), "rights=start-topics=0"), [(361, opened)]),
                ("post news", other, ("EDITUSER", *user_fields("other", "secret", post_news=1)), [(361, NEWS)]),
                ("manage boards", other, ("EDITUSER", *user_fields("other", "secret", post_news=1), "rights=manage-boards=1"), everything),
                ("no longer", other, ("EDITUSER", *user_fields("other", "secret", post_news=1), "rights=manage-boards=0"),
                 [(361, NEWS), (362, closed), (361, opened)]),
                ("may read", lonely, ("EDITUSER", *user_fields("lonely", "secret"), "rights=read-boards=1"), [(361, opened)]),
                ("deleted group", crew, ("DELETEGROUP", "Crew"), [(362, closed), (361, opened)])):
            connection.sync()
            self.assertEqual(0, admin.run(*command).code)
            messages = self.received(connection, 602, 361, 362)
            with self.subTest(name):
                self.assertEqual([602] + [code for code, _ in expected], [message.code for message in messages])
                self.assertEqual(expected, [(message.code, message.fields[0]) for message in messages[1:]])
        other.sync()
        self.edit(server, "users", lambda text: re.sub(r"(other:.*:rights=)", r"\1read-boards=0 ", text))
        self.reload(server)
        other.wait_for(602)
        self.assertEqual([opened], other.wait_for(362).fields)

    def test_new_group_that_an_account_has_named_before(self):
        server = self.start_boards(rights_line(user_fields("early", "secret", "Crew"), "read-boards=0"))
        admin, early = self.extended(server, "admin", "secret"), self.member(server, "early")
        board = self.create(admin)
        self.assertEqual([], self.received(early, 361))
        self.assertEqual(0, admin.run("CREATEGROUP", *group_fields("Crew", download=1)).code)
        messages = self.received(early, 602, 361)
        self.assertEqual([602, 361], [message.code for message in messages])
        self.assertEqual(("1", board), (messages[0].fields[4], messages[1].fields[0]))

    def test_deleted_and_missing_accounts(self):
        """Values belong to the identity: a new account has none, a renamed one keeps them, and one that is gone can come back."""
        users = "".join(account_line(user_fields(name, "secret", "Crew" if name == "crew" else "")) for name in ("one", "two", "three", "crew"))
        server = self.start_boards(users, account_line(group_fields("Crew")))
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Board", "closed=1", grants(*(("user", name, 1, None, None) for name in ("one", "two", "three")),
                                                               ("group", "Crew", 1, None, None)))
        names = lambda: [item.split(RS)[1] for item in self.boards(admin)[board]["access"].split(GS) if item]
        self.assertEqual({"one", "two", "three", "Crew"}, set(names()))
        for command in (("DELETEUSER", "one"), ("CREATEUSER", *user_fields("one", "secret")), ("DELETEGROUP", "Crew"),
                        ("CREATEGROUP", *group_fields("Crew")), ("EDITUSER", *user_fields("crew", "secret", "Crew"))):
            self.assertEqual(0, admin.run(*command).code)
        self.assertEqual({"two", "three"}, set(names()))
        self.assertEqual(["", ""], [self.can(self.member(server, name), board) for name in ("one", "crew")])
        self.edit(server, "users", lambda text: text.replace("two:", "zwei:"))
        three = self.line(server, "three")
        self.edit(server, "users", lambda text: text.replace(three + "\n", ""))
        self.reload_completely(server)
        self.assertEqual({"zwei"}, set(names()))
        self.assertEqual("r", self.can(self.member(server, "zwei"), board))
        self.edit(server, "users", lambda text: text + account_line(user_fields("three", "secret")))
        self.assertEqual("", self.can(self.member(server, "three"), board))
        self.edit(server, "users", lambda text: re.sub("three:.*\n", three + "\n", text))
        self.reload_completely(server)
        self.assertEqual("r", self.can(self.member(server, "three"), board))
        self.assertEqual({"zwei", "three"}, set(names()))
        # After 90 days, it is as if it had been deleted.
        self.edit(server, "users", lambda text: re.sub("three:.*\n", "", text))
        self.reload_completely(server)
        server.stop()
        self.query(server, "UPDATE accounts SET missing = missing - 91 * 86400 WHERE missing IS NOT NULL")
        server.start()
        self.assertEqual([(1,)], self.query(server, "SELECT COUNT(*) FROM access"))
        self.edit(server, "users", lambda text: text + three + "\n")
        self.reload_completely(server)
        self.assertEqual("", self.can(self.member(server, "three"), board))

    def test_access_ends_during_a_long_answer(self):
        """Whoever is slow to receive the entries gets none of them after the 362."""
        server = self.start_boards()
        admin, member = self.extended(server, "admin", "secret"), self.member(server)
        board = self.create(admin)
        topic = self.write(admin, "b" + board)
        for number in range(16):
            self.write((admin, member)[number % 2], "t" + topic, "x" * 65536)
        member.sync()
        tags = [member.send_tagged("ENTRIES", "t" + topic) for _ in range(16)]
        time.sleep(0.5)
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        results = [member.result(tag) for tag in tags]
        codes = [message.code for result in results for message in result.messages if message.code in (350, 362)]
        self.assertEqual((0, 540, 362, 1), (results[0].code, results[-1].code, codes[-1], codes.count(362)))

    def test_access_that_could_not_be_announced(self):
        """The database has failed when it changed, but the user has found out."""
        server = self.start_boards(users=rights_line(user_fields("lonely", "secret"), "read-boards=0"))
        admin, lonely = self.extended(server, "admin", "secret"), self.member(server, "lonely")
        board = self.create(admin)
        system.move_database(server.path("database"), server.path("moved"))
        self.edit(server, "users", lambda text: text.replace("read-boards=0", "read-boards=1"))
        self.reload(server)
        lonely.wait_for(602)
        self.assert_nothing(lonely, 361)
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.1)
        self.assertIn(board, self.boards(lonely))
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual([board], [message.fields[0] for message in self.received(lonely, 362)])

    def test_deleted_group_comes_back(self):
        """Another program restores its line, and the server has not read it yet when a member logs in."""
        server = self.start_boards(account_line(user_fields("crew", "secret", "Crew")), account_line(group_fields("Crew")))
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Board", "closed=1", grants(("group", "Crew", 1, 1, 1)))
        self.assertEqual("rta", self.can(self.member(server, "crew"), board))
        before = server.read("users"), server.read("groups")
        self.assertEqual(0, admin.run("DELETEGROUP", "Crew").code)
        self.edit(server, "users", lambda _: before[0])
        self.edit(server, "groups", lambda _: before[1])
        self.assertEqual("", self.can(self.member(server, "crew"), board))
        self.reload_completely(server)
        self.assertEqual(("", ""), (self.can(self.member(server, "crew"), board), self.boards(admin)[board]["access"]))

    def test_account_that_was_just_added(self):
        """By another program, which has not told the server yet."""
        server = self.start_boards()
        admin = self.extended(server, "admin", "secret")
        self.edit(server, "users", lambda text: text + account_line(user_fields("new", "secret")))
        board = self.create(admin, "Board", "closed=1", grants(("user", "new", 1, 1, None)))
        self.assertEqual("rt", self.can(self.member(server, "new"), board))
        self.assertEqual(RS.join(("user", "new", "1", "1", "")), self.boards(admin)[board]["access"])

    def test_guest_that_becomes_a_member(self):
        """Sessions stay what they were at the login."""
        server = self.start_boards(shared={})
        admin, guest = self.extended(server, "admin", "secret"), self.extended(server, "shared")
        board = self.create(admin)
        self.assertEqual("r", self.can(guest, board))
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("shared", "secret")).code)
        self.assertEqual(("r", "rta"), (self.can(guest, board), self.can(self.member(server, "shared"), board)))

    def test_without_the_database(self):
        """Everything fails, and nobody loses or gains anything in the meantime without getting to know about it later."""
        server = self.start_boards()
        admin, member = self.extended(server, "admin", "secret"), self.member(server)
        board = self.create(admin)
        topic = self.write(member, "b" + board)
        system.move_database(server.path("database"), server.path("moved"))
        for command in (("BOARDS",), ("ENTRIES", "b" + board), ("ENTRIES", "t" + topic), ("WRITE", "b" + board, "x"),
                        ("WRITE", "t" + topic, "x"), ("EDIT", topic, "x"), ("DELETEENTRY", topic), ("SEEN", "b" + board, 1),
                        ("MARKERS",), ("CREATEBOARD", "x"), ("EDITBOARD", board), ("DELETEBOARD", board)):
            self.assertEqual(500, admin.run(*command).code, command)
        self.assertNotIn("boards", self.extended(server).extension)
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.1)
        self.assertEqual("rta", self.can(member, board))
        self.assertIn("boards", self.extended(server).extension)


class HandingOutTest(BoardsTestCase, RightsTestCase):
    """Every way to an account that can do more on a board than the own one (RFC 4, section 5.4), in all kinds of sessions.
    "manager" has the privileges for accounts, but not the board, which is there for "strong"."""

    def start_with_board(self, users="", groups="", attributes=("closed=1",), access=(), **accounts):
        server = self.start_boards(rights_line(user_fields("manager", **MANAGER), WITHOUT_ALL_BOARDS) + users,
                                   "".join(account_line(group_fields(name)) for name in ("strong", "weak")) + groups, strong=dict(password="secret"), target={}, **accounts)
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Board", *attributes, grants(
            ("user", "strong", 1, None, None), ("group", "strong", 1, None, None), *access))
        return server, admin, board

    def assert_everywhere(self, server, *cases, name="manager"):
        """The files don't change because of a command that fails."""
        for session, code in self.sessions(server, name):
            for expected, *command in cases:
                before = server.read("users"), server.read("groups")
                with self.subTest(session, command=command):
                    self.assertEqual(expected, code(*command))
                    if expected:
                        self.assertEqual(before, (server.read("users"), server.read("groups")))

    def test_accounts(self):
        server, admin, board = self.start_with_board(users=account_line(user_fields("grouped", "secret", "strong")))
        self.assert_everywhere(
            server,
            (516, "CREATEUSER", *user_fields("new", "", "strong")),
            (516, "EDITUSER", *user_fields("target", "", "strong")),
            (516, "EDITUSER", *user_fields("strong", "other")),           # takes it over
            (516, "EDITUSER", *user_fields("strong")),
            (516, "EDITUSER", *user_fields("strong", "secret", "weak")),
            (516, "EDITUSER", *user_fields("grouped", "other", "strong")),
            (516, "EDITGROUP", *group_fields("strong")),
            (0, "EDITUSER", *user_fields("target", "", "weak")),
            (0, "EDITUSER", *user_fields("target", "other", "weak")),
            (0, "EDITUSER", *user_fields("target")),
            (0, "EDITGROUP", *group_fields("weak")))
        self.assertEqual(0, self.member(server, "manager").run("EDITUSER", *user_fields("grouped", "other")).code)
        for access in ((("user", "manager", 1, None, None),), (("user", "manager", 1, 0, 0),)):
            self.assertEqual(0, admin.run("EDITBOARD", board, grants(*access)).code)
            self.assert_everywhere(server, (0, "EDITUSER", *user_fields("target", "", "strong")), (0, "EDITUSER", *user_fields("target")),
                                   (0, "EDITUSER", *user_fields("strong", "secret")), (0, "EDITGROUP", *group_fields("strong")))

    def test_each_kind_of_access(self):
        """To read alone is not enough for an account that can write."""
        server, admin, board = self.start_with_board(access=[("user", "manager", 1, 0, 0)])
        for topics, replies in ((1, 0), (0, 1), (1, 1)):
            self.assertEqual(0, admin.run("EDITBOARD", board, grants(("group", "strong", 1, topics, replies))).code)
            self.assert_everywhere(server, (516, "CREATEUSER", *user_fields("new", "", "strong")), (516, "EDITGROUP", *group_fields("strong")))
            self.assertEqual(0, admin.run("EDITBOARD", board, grants(("group", "strong", 0, topics, replies))).code)
            self.assert_everywhere(server, (0, "EDITUSER", *user_fields("target", "", "strong")), (0, "EDITUSER", *user_fields("target")))

    def test_user_who_is_excluded(self):
        """New accounts could read an open board that is forbidden to their creator."""
        server, admin, board = self.start_with_board(attributes=("closed=0",), access=[
            ("user", "manager", 0, None, None), ("group", "weak", 0, None, None)])
        self.assert_everywhere(
            server, (516, "CREATEUSER", *user_fields("new")), (516, "CREATEGROUP", *group_fields("new")), (516, "EDITUSER", *user_fields("target")),
            (0, "EDITUSER", *user_fields("target", "", "weak")), (0, "EDITGROUP", *group_fields("weak")),
            (516, "EDITUSER", *user_fields("target")))                   # leaves the group that keeps it out
        # An account that can read nothing at all gains nothing.
        self.assertEqual(0, self.member(server, "manager").run("CREATEUSER", *user_fields("new"), "rights=read-boards=0").code)

    def test_group_of_the_user(self):
        """What the user has includes the group, and the value for the account comes first."""
        server, admin, board = self.start_with_board(
            users=account_line(user_fields("in", group="strong", **MANAGER)) + account_line(user_fields("out", group="strong", **MANAGER)))
        self.assertEqual(0, admin.run("EDITGROUP", *group_fields("strong", create_accounts=1, edit_accounts=1),
                                      "rights=" + WITHOUT_ALL_BOARDS).code)
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(("user", "out", 0, None, None))).code)
        for name, expected in (("in", 0), ("out", 516)):
            self.assert_everywhere(server, (expected, "EDITUSER", *user_fields("target", "", "strong")), name=name)
            self.assertEqual([], self.login(server, "admin").codes("EDITUSER", *user_fields("target")))

    def test_deletion_of_a_group(self):
        """A member must not get more by it than the user has."""
        server, admin, board = self.start_with_board(
            users="".join(account_line(user_fields("in " + name, "secret", name)) for name in ("weak", "strong", "free")) +
            account_line(user_fields("in same", "secret", "same")),
            groups=account_line(group_fields("free")) + account_line(group_fields("same")),
            attributes=("closed=0",), access=[("user", "manager", 0, None, None), ("group", "weak", 0, None, None), ("group", "same", 1, 0, 0),
                                              ("user", "in same", None, 0, 0)])
        # "in strong", "in free" and "in same" can already read the board.
        self.assert_everywhere(server, (516, "DELETEGROUP", "weak"))
        manager = self.member(server, "manager")
        self.assertEqual((0, 0, 0), tuple(manager.run("DELETEGROUP", name).code for name in ("strong", "free", "same")))
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(("user", "manager", None, None, None))).code)
        self.assertEqual(0, manager.run("DELETEGROUP", "weak").code)

    def test_deletion_of_a_group_that_only_forbids_to_write(self):
        server, admin, board = self.start_with_board(
            users=account_line(user_fields("in", "secret", "weak")), attributes=("closed=0",),
            access=[("user", "manager", 1, 1, 0), ("group", "weak", 1, 1, 0)])
        self.assert_everywhere(server, (516, "DELETEGROUP", "weak"))

    def test_removed_password(self):
        """Sessions of a member stay that, and would get what members can do."""
        server, admin, board = self.start_with_board(attributes=("closed=0",), access=[
            ("user", "manager", 1, 0, 0), ("group", "weak", 1, 0, 0)], sleeper=dict(password="secret", group="weak"))
        for session, code in self.sessions(server):
            with self.subTest(session), self.login(server, "sleeper", "secret") as target:
                self.assertEqual(516, code("EDITUSER", *user_fields("sleeper")))
                target.close()
                wait_until(lambda: code("EDITUSER", *user_fields("sleeper")) == 0)
                self.assertEqual([], self.login(server, "admin").codes("EDITUSER", *user_fields("sleeper", "secret", "weak")))

    def test_linked_board(self):
        """As if it was not linked: the values take effect when the link is removed. Until then, all can read it."""
        server, admin, board = self.start_with_board(access=[("group", "weak", 1, None, 1)])
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, "closed=1", grants(("group", "weak", 1, 1, None))).code)
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(("group", "weak", None, None, None))).code)
        self.assert_everywhere(server, (516, "CREATEUSER", *user_fields("new", "", "weak")), (0, "EDITUSER", *user_fields("target")))
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, grants(("group", "weak", 0, None, 1))).code)
        self.assert_everywhere(server, (516, "CREATEUSER", *user_fields("new", "", "weak")))        # can reply all the same
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, grants(("group", "weak", 0, 1, None))).code)
        self.assert_everywhere(server, (0, "EDITUSER", *user_fields("target", "", "weak")))

    def test_invitations(self):
        """The group for new accounts is compared for a code, and again when somebody uses it."""
        server = self.start_boards(users=rights_line(user_fields("inviter", "secret"), "invite=1"), groups=account_line(group_fields("new")),
                                   config={"new accounts": "invite", "new accounts group": "new"})
        admin, inviter = self.extended(server, "admin", "secret"), self.member(server, "inviter")
        board = self.create(admin, "Board", "closed=1")

        def register(name, code):
            visitor = self.connect(server)
            visitor.hello()
            visitor.negotiate()
            return visitor.run("REGISTER", name, client.password_hash("secret"), "code=" + code).code

        code = inviter.run("CREATECODE").messages[-1].attributes["code"]
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(("group", "new", 1, None, None))).code)
        self.assertEqual((516, 543), (inviter.run("CREATECODE").code, register("one", code)))
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(("user", "inviter", 1, None, None))).code)
        self.assertEqual((0, 0), (inviter.run("CREATECODE").code, register("one", code)))
        self.assertEqual("r", self.can(self.member(server, "one"), board))

    def test_access_to_boards_of_others(self):
        """Only those who can manage boards give access, and they have all of it, also if values forbid it to them."""
        server, admin, board = self.start_with_board(users=rights_line(user_fields("keeper", "secret"), "manage-boards=1") +
                                                     rights_line(user_fields("plain", **MANAGER), WITHOUT_ALL_BOARDS))
        keeper = self.member(server, "keeper")
        self.assertEqual(0, keeper.run("EDITBOARD", board, grants(("user", "keeper", 0, 0, 0), ("user", "member", 1, 1, 1))).code)
        self.assertEqual("rta", self.can(keeper, board))
        self.assertEqual(516, self.member(server, "plain").run("EDITBOARD", board, grants(("user", "plain", 1, 1, 1))).code)
        self.assert_everywhere(server, (516, "EDITUSER", *user_fields("member", "other")), name="plain")

    def test_without_the_database(self):
        """While the server runs. Nothing gets lost, and whoever can elevate goes on."""
        server, admin, board = self.start_with_board()
        sessions = list(self.sessions(server))
        system.move_database(server.path("database"), server.path("moved"))
        for session, code in sessions:
            for command in (("CREATEUSER", *user_fields("new")), ("EDITUSER", *user_fields("target")), ("CREATEGROUP", *group_fields("new")),
                            ("EDITGROUP", *group_fields("weak")), ("DELETEGROUP", "weak")):
                with self.subTest(session, command=command):
                    self.assertEqual(500, code(*command))
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("target", "", "strong")).code)
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.1)
        for session, code in sessions:
            self.assertEqual((516, 0), (code("EDITUSER", *user_fields("target", "", "strong")), code("EDITGROUP", *group_fields("weak"))))

    def test_races(self):
        """Access that is given while an account is assigned to the group: one of both comes first, and nobody gets more by
        an outdated comparison."""
        server, admin, board = self.start_with_board()
        manager = self.member(server, "manager")
        for number in range(20):
            self.assertEqual(0, admin.run("EDITBOARD", board, grants(("group", "strong", None, None, None))).code)
            self.assertEqual(0, admin.run("EDITUSER", *user_fields("target")).code)
            with concurrent.futures.ThreadPoolExecutor() as pool:
                given = pool.submit(admin.run, "EDITBOARD", board, grants(("group", "strong", 1, None, None)))
                assigned = pool.submit(manager.run, "EDITUSER", *user_fields("target", "", "strong"))
                self.assertEqual(0, given.result().code)
                self.assertIn(assigned.result().code, (0, 516))
            self.assertEqual("r" if assigned.result().code == 0 else "", self.can(self.extended(server, "target"), board))


class TopicsTest(BoardsTestCase):
    def test_topics_and_replies(self):
        server = self.start_boards()
        admin, member, guest = self.extended(server, "admin", "secret"), self.member(server), self.extended(server)
        board = self.create(admin)
        first = self.write(member, "b" + board, "one\ntwo", "title=Title", "reply=7")
        message = guest.wait_for(352)
        self.assertEqual({"conversation": "b" + board, "id": first, "type": "post", "nick": "member", "login": "member", "text": "one\ntwo"},
                         {key: value for key, value in message.named(client.ENTRY_FIELDS).items() if key != "time"})
        self.assertRegex(message.fields[3], DATE)
        self.assertEqual({"member": "1", "title": "Title", "replies": "0", "last": first}, message.attributes)
        reply = self.write(admin, "t" + first, "reply", "title=ignored")
        message = guest.wait_for(352)
        self.assertEqual((["t" + first, reply, "post"], {"member": "1", "reply": first, "board": board}), (message.fields[:3], message.attributes))
        second = self.write(member, "b" + board, "second")
        self.assertEqual({"member": "1", "replies": "0", "last": second}, guest.wait_for(352).attributes)
        deeper = self.write(member, "t" + first, "deeper", "reply=" + reply)
        self.assertEqual(reply, guest.wait_for(352).attributes["reply"])
        self.assertEqual([first, second], self.numbers(guest, "b" + board))
        self.assertEqual([second, first], self.numbers(guest, "b" + board, "sort=last"))
        self.assertEqual([first], self.numbers(guest, "b" + board, "sort=last", "after=" + second))
        self.assertEqual([second], self.numbers(guest, "b" + board, "sort=last", "before=" + deeper))
        self.assertEqual([first, reply, deeper], self.numbers(guest, "t" + first))
        self.assertEqual([deeper], self.numbers(guest, "t" + first, "after=" + reply))
        topic, = self.listed(guest, "b" + board, "limit=1", "after=0")
        self.assertRegex(topic.pop("last-time"), DATE)
        self.assertEqual({"replies": "2", "last": deeper, "title": "Title", "last-nick": "member"},
                         {key: topic[key] for key in ("replies", "last", "title", "last-nick")})
        self.assertNotIn("unread", topic)
        self.assertNotIn("last-nick", self.listed(guest, "b" + board)[1])
        self.assertEqual("b" + board, self.listed(guest, "t" + first)[0]["conversation"])
        self.assertEqual(("2", deeper), tuple(self.boards(guest)[board][key] for key in ("topics", "last")))

    def test_edit(self):
        server = self.start_boards()
        admin, member, guest = self.extended(server, "admin", "secret"), self.member(server), self.extended(server)
        old_client = self.member(server, extension=WITHOUT_CHANGE)
        board = self.create(admin, "Board", grants(("user", "guest", 1, 1, 1)))
        topic, reply = self.write(member, "b" + board, "text", "title=Title"), None
        reply = self.write(guest, "t" + topic, "reply")
        self.query(server, "UPDATE posts SET time = time - 100000")      # at any time
        self.assertEqual(0, member.run("EDIT", topic, "a\nb", "style=").code)
        message = guest.wait_for(353)
        self.assertEqual((["b" + board, topic, "a\nb"], "Title"), ([message.fields[0], message.fields[1], message.fields[6]], message.attributes["title"]))
        self.assertRegex(message.attributes["edited"], DATE)
        self.assertEqual(("1", reply), (message.attributes["replies"], message.attributes["last"]))
        self.assertEqual((0, 0), (member.run("EDIT", topic, "c", "title=Other").code, guest.run("EDIT", reply, "changed", "title=x").code))
        self.assertEqual("Other", self.listed(guest, "b" + board)[0]["title"])
        self.assertEqual(0, member.run("EDIT", topic, "c", "title=").code)
        entries = self.listed(guest, "t" + topic)
        self.assertEqual((["c", "changed"], [False, False]), ([entry["text"] for entry in entries], ["title" in entry for entry in entries]))
        # Neither others nor another session of the guest.
        for connection, number in ((admin, topic), (self.extended(server), reply), (guest, topic), (member, reply)):
            self.assertEqual(516, connection.run("EDIT", number, "x").code)
        self.assertEqual(0, self.member(server).run("EDIT", topic, "d").code)
        self.assertEqual([], self.received(old_client, 353, 354))
        # Whoever can no longer write can still edit, but not without reading.
        for access, code in ((grants(("user", "member", 1, 0, 0)), 0), (grants(("user", "member", 0, None, None)), 540)):
            self.assertEqual((0, code), (admin.run("EDITBOARD", board, access).code, member.run("EDIT", topic, "e").code))

    def test_delete(self):
        """Placeholders stay while there are replies, and the new values of the topic come with each message."""
        server = self.start_boards()
        admin, member, guest = self.extended(server, "admin", "secret"), self.member(server), self.extended(server)
        board = self.create(admin)
        topic = self.write(member, "b" + board, "secret text", "title=secret title")
        first, second = self.write(member, "t" + topic, "secret text"), self.write(admin, "t" + topic)
        deeper = self.write(admin, "t" + topic, "text", "reply=" + first)
        guest.sync()
        change = lambda message: (message.code, *message.fields[:2], message.attributes)
        self.assertEqual(516, guest.run("DELETEENTRY", first).code)
        self.assertEqual(0, member.run("DELETEENTRY", first).code)
        message = guest.wait_for(353)
        self.assertEqual(["", "", ""], message.fields[4:])
        self.assertEqual((353, "t" + topic, first, {"reply": topic, "deleted": "1", "replies": "2", "last": deeper}), change(message))
        self.assertEqual(0, admin.run("DELETEENTRY", topic).code)
        self.assertEqual((353, "b" + board, topic, {"deleted": "1", "replies": "2", "last": deeper}), change(guest.wait_for(353)))
        for command in (("EDIT", first, "x"), ("DELETEENTRY", first), ("DELETEENTRY", topic)):
            self.assertEqual(540, admin.run(*command).code)
        answer = self.write(member, "t" + topic, "text", "reply=" + first)
        self.assertEqual(first, guest.wait_for(352).attributes["reply"])
        for number, expected in ((answer, [(354, "t" + topic, answer, {"replies": "2", "last": deeper})]),
                                 (deeper, [(354, "t" + topic, deeper, {"replies": "1", "last": second}),
                                           (354, "t" + topic, first, {"replies": "1", "last": second})]),
                                 (second, [(354, "t" + topic, second, {"replies": "0"}), (354, "b" + board, topic, {})])):
            self.assertEqual(0, admin.run("DELETEENTRY", number).code)
            self.assertEqual(expected, [change(message) for message in self.received(guest, 353, 354)])
        self.assertEqual([], self.numbers(guest, "b" + board))
        self.assertNotIn("last", self.boards(guest)[board])
        server.stop()
        for name in os.listdir(server.root):
            if name.startswith("database"):
                with open(server.path(name), "rb") as file:
                    self.assertNotIn(b"secret text", file.read(), name)

    def test_delete_a_topic(self):
        server = self.start_boards()
        admin, member, guest = self.extended(server, "admin", "secret"), self.member(server), self.extended(server)
        board = self.create(admin)
        for placeholder in (False, True):
            topic = self.write(member, "b" + board)
            replies = [self.write(member, "t" + topic) for _ in range(2)]
            if placeholder:
                self.assertEqual(0, member.run("DELETEENTRY", topic).code)
            guest.sync()
            self.assertEqual((516, 540), (member.run("DELETEENTRY", topic, "tree=1").code, admin.run("DELETEENTRY", replies[0], "tree=1").code))
            self.assertEqual(0, admin.run("DELETEENTRY", topic, "tree=1").code)
            self.assertEqual([(354, ["b" + board, topic], {})],
                             [(message.code, message.fields, message.attributes) for message in self.received(guest, 353, 354)])
            self.assertEqual(540, admin.run("ENTRIES", "t" + topic).code)
        self.assertEqual("0", self.boards(guest)[board]["topics"])

    def test_deleted_account(self):
        """One 357 for each board, for those who can read it, and nothing about single entries."""
        server = self.start_boards(users=account_line(user_fields("author", "secret")))
        admin, author, member, guest = (self.extended(server, "admin", "secret"), self.member(server, "author"), self.member(server),
                                        self.extended(server))
        shared, secret, other = (self.create(admin, "Shared"), self.create(admin, "Secret", "closed=1", grants(("user", "author", 1, 1, 1),
                                                                                                             ("user", "member", 1, 1, 1))),
                                 self.create(admin, "Other"))
        topics = [self.write(author, "b" + board) for board in (shared, secret)]
        answered = self.write(author, "b" + shared)
        kept, untouched = self.write(member, "t" + answered), self.write(member, "b" + other)
        self.say(author, "chat")
        for connection in (member, guest):
            connection.sync()
        self.assertEqual(0, admin.run("DELETEUSER", "author", "entries=1").code)
        for connection, expected in ((member, ["c1", "b" + shared, "b" + secret]), (guest, ["c1", "b" + shared])):
            self.assertEqual(expected, [message.fields[0] for message in self.received(connection, 353, 354, 357)])
        self.assertEqual([[answered], [], [untouched]], [self.numbers(member, "b" + board) for board in (shared, secret, other)])
        self.assertEqual([("", "1"), ("text", None)], [(entry["text"], entry.get("deleted")) for entry in self.listed(member, "t" + answered)])
        self.assertEqual(540, member.run("ENTRIES", "t" + topics[0]).code)
        # Without the attribute, everything stays.
        self.assertEqual(0, admin.run("DELETEUSER", "member").code)
        self.assertEqual([untouched], self.numbers(guest, "b" + other))
        self.assertEqual("member", self.listed(guest, "t" + answered)[1]["login"])

    def test_rate_limit(self):
        server = self.start_boards()
        admin, sessions = self.extended(server, "admin", "secret"), [self.member(server), self.member(server)]
        board = self.create(admin)
        for number in range(10):
            self.write(sessions[number % 2], "b" + board)
        result = sessions[0].run("WRITE", "b" + board, "x")
        self.assertEqual((541, {"retry"}), (result.code, set(result.attributes)))
        self.write(admin, "b" + board)

    def test_long_entries(self):
        """The answer is limited, and still nothing is missing."""
        server = self.start_boards()
        admin, member = self.extended(server, "admin", "secret"), self.member(server)
        board = self.create(admin)
        topic = self.write(admin, "b" + board)
        numbers = [topic] + [self.write((admin, member)[number % 2], "t" + topic, "x" * 65536) for number in range(18)]
        found, more = [], "1"
        while more == "1":
            result = member.run("ENTRIES", "t" + topic, "after=" + (found[-1] if found else "0"))
            part, more = [message.fields[1] for message in result.messages if message.code == 350], result.attributes["more"]
            self.assertTrue(part)
            found += part
        self.assertEqual(numbers, found)


class MarkersTest(BoardsTestCase):
    def markers(self, connection):
        result = connection.run("MARKERS")
        self.assertEqual(0, result.code)
        return {message.fields[0]: tuple(message.fields[1:]) for message in result.messages if message.code == 356}

    def test_markers(self):
        server = self.start_boards()
        admin, member, second = self.extended(server, "admin", "secret"), self.member(server), self.member(server)
        self.say(member, "chat")
        board = self.create(admin)
        self.assertEqual({"c1": ("0", "0"), "b1": ("0", "0"), "b" + board: ("0", "0")}, self.markers(member))
        topic = self.write(admin, "b" + board)
        replies = [self.write(admin, "t" + topic) for _ in range(3)]
        own = self.write(member, "t" + topic)
        other = self.write(admin, "b" + board)
        self.assertEqual(("0", "5"), self.markers(member)["b" + board])
        self.assertEqual(["4", "1"], [entry["unread"] for entry in self.listed(member, "b" + board)])
        self.assertEqual("5", self.boards(member)[board]["unread"])
        self.assertEqual("1", self.boards(admin)[board]["unread"])
        self.assertEqual(0, member.run("SEEN", "t" + topic, replies[0]).code)
        self.assertEqual(["t" + topic, replies[0], "2"], second.wait_for(356).fields)
        self.assertEqual((["2", "1"], ("0", "3")), ([entry["unread"] for entry in self.listed(member, "b" + board)], self.markers(member)["b" + board]))
        self.assertEqual(0, member.run("SEEN", "b" + board, replies[1]).code)
        self.assertEqual(["b" + board, replies[1], "2"], second.wait_for(356).fields)
        self.assertEqual(["1", "1"], [entry["unread"] for entry in self.listed(member, "b" + board)])
        self.assertEqual(0, member.run("SEEN", "b" + board, 1).code)        # only forward
        self.assertEqual(0, member.run("SEEN", "t" + topic, 9999).code)
        self.assertEqual(["t" + topic, own, "0"], second.wait_for(356).fields)
        self.assertEqual(0, member.run("SEEN", "b" + board, 9999).code)
        self.assertEqual((other, "0"), self.markers(member)["b" + board])
        # What the marker of the board includes was read already.
        second.sync()
        third = self.write(admin, "b" + board)
        self.write(admin, "t" + third)
        self.assertEqual((0, 0), (member.run("SEEN", "b" + board, 9999).code, member.run("SEEN", "t" + third, third).code))
        self.assertEqual(["b" + board], [message.fields[0] for message in self.received(second, 356)])
        self.assertEqual([], self.received(admin, 356))
        self.assertEqual((0, "0"), (admin.run("DELETEBOARD", board).code, self.markers(member)["b1"][1]))
        server.restart()
        self.assertEqual([(0, 0)], self.query(server, "SELECT (SELECT COUNT(*) FROM topicmarkers), (SELECT COUNT(*) FROM markers WHERE conversation = 'b2')"))

    def test_guests(self):
        server = self.start_boards()
        admin, guest = self.extended(server, "admin", "secret"), self.extended(server)
        board = self.create(admin)
        topic = self.write(admin, "b" + board)
        self.assertEqual((516, 516, 516, 540), tuple(guest.run(*command).code for command in (
            ("SEEN", "b" + board, 1), ("SEEN", "t" + topic, 1), ("MARKERS",), ("SEEN", "b99", 1))))
        self.assertNotIn("unread", self.boards(guest)[board])

    def test_lists_are_exact_where_they_appear(self):
        """What a client has got before the message about a board is counted there, and what follows is not."""
        server = self.start_boards(**{"writer%d" % number: dict(password="secret") for number in range(4)})
        admin, member = self.extended(server, "admin", "secret"), self.member(server)
        board = self.create(admin)
        writers = [self.member(server, "writer%d" % number) for number in range(4)]

        def write(writer):
            for _ in range(10):
                writer.run("WRITE", "b" + board, "x")

        with concurrent.futures.ThreadPoolExecutor() as pool:
            tasks = [pool.submit(write, writer) for writer in writers]
            topics = lists = 0
            while not all(task.done() for task in tasks) or not lists:
                for message in member.run("BOARDS").messages + member.run("MARKERS").messages:
                    if message.code == 352:
                        topics += 1
                    elif message.code == 360 and message.fields[0] == board:
                        lists += 1
                        self.assertEqual((str(topics), str(topics)), (message.attributes["topics"], message.attributes["unread"]))
                    elif message.code == 356 and message.fields[0] == "b" + board:
                        self.assertEqual(str(topics), message.fields[2])
            for task in tasks:
                task.result()


class RacesTest(BoardsTestCase):
    """Each entry is either accepted, and then gone with all others, or refused. Nobody gets what is not allowed any more."""

    def race(self, server, sessions, conversation, change, rounds=8):
        """The results of all."""
        for session in sessions:
            session.sync()

        def write(session):
            return [session.run("WRITE", conversation, "x") for _ in range(rounds)]

        with concurrent.futures.ThreadPoolExecutor() as pool:
            tasks = [pool.submit(write, session) for session in sessions]
            time.sleep(0.01)
            change()
            return [task.result() for task in tasks]

    def start_race(self):
        server = self.start_boards(**{"writer%d" % number: dict(password="secret") for number in range(4)})
        return server, self.extended(server, "admin", "secret"), [self.member(server, "writer%d" % number) for number in range(4)]

    def test_writing_and_deleting_the_board(self):
        server, admin, sessions = self.start_race()
        board = self.create(admin)
        results = self.race(server, sessions, "b" + board, lambda: self.assertEqual(0, admin.run("DELETEBOARD", board).code))
        for session in results:
            codes = [result.code for result in session]
            self.assertEqual(sorted(codes), codes)
            self.assertLessEqual(set(codes), {0, 540})
            messages = [message.code for result in session for message in result.messages if message.code in (352, 362)]
            if 362 in messages:
                self.assertNotIn(352, messages[messages.index(362):])
        server.restart()
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM posts"))

    def test_writing_and_losing_the_access(self):
        server, admin, sessions = self.start_race()
        for change, code in (
                (lambda board: ("EDITBOARD", board, "closed=1"), 540),
                (lambda board: ("EDITBOARD", board, grants(*(("user", "writer%d" % index, 1, 0, 0) for index in range(4)))), 516)):
            board = self.create(admin)
            results = self.race(server, sessions, "b" + board, lambda: self.assertEqual(0, admin.run(*change(board)).code), 4)
            accepted = set()
            for session in results:
                codes = [result.code for result in session]
                self.assertEqual(sorted(codes), codes)
                self.assertLessEqual(set(codes), {0, code})
                accepted |= {result.attributes["id"] for result in session if result.code == 0}
                messages = [message.code for result in session for message in result.messages if message.code in (352, 362)]
                if 362 in messages:
                    self.assertNotIn(352, messages[messages.index(362):])
            self.assertEqual(accepted, set(self.numbers(admin, "b" + board)))

    def test_writing_and_deleting_the_account(self):
        for _ in range(3):
            server, admin, sessions = self.start_race()
            board = self.create(admin)

            def write(session):
                try:
                    for _ in range(9):
                        session.run("WRITE", "b" + board, "x")
                except client.ProtocolError:
                    pass

            with concurrent.futures.ThreadPoolExecutor() as pool:
                tasks = [pool.submit(write, session) for session in sessions]
                for number in range(4):
                    self.assertEqual(0, admin.run("DELETEUSER", "writer%d" % number, "entries=1").code)
                for task in tasks:
                    task.result()
            self.assertEqual([], self.numbers(admin, "b" + board))
            self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM posts"))
            server.stop()

    def test_replies_and_deleting_the_topic(self):
        """A reply comes first and leaves a placeholder, or fails."""
        server, admin, sessions = self.start_race()
        board = self.create(admin)
        for tree in (False, True):
            topic = self.write(admin, "b" + board)
            results = self.race(server, sessions, "t" + topic, lambda: self.assertEqual(
                0, admin.run("DELETEENTRY", topic, "tree=%d" % tree).code), 4)
            accepted = {result.attributes["id"] for session in results for result in session if result.code == 0}
            if tree:
                self.assertEqual(540, admin.run("ENTRIES", "t" + topic).code)
            elif accepted:
                self.assertEqual({topic} | accepted, set(self.numbers(admin, "t" + topic)))
                self.assertEqual(str(len(accepted)), self.listed(admin, "b" + board)[0]["replies"])
            else:
                self.assertEqual(540, admin.run("ENTRIES", "t" + topic).code)

    def test_crash(self):
        """What the server has confirmed is there after a kill, and numbers are not used again."""
        server = self.start_boards()
        admin = self.extended(server, "admin", "secret")
        numbers = []
        for _ in range(3):
            board = self.create(admin, "Board", "closed=1", grants(("user", "member", 1, None, None)))
            numbers += [int(self.write(admin, "b" + board)) for _ in range(2)]
            server.process.kill()
            server.process.wait()
            server.start()
            admin = self.extended(server, "admin", "secret")
            self.assertEqual("r", self.can(self.member(server), board))
            self.assertEqual(numbers[-2:], [int(number) for number in self.numbers(admin, "b" + board)])
        self.assertEqual(sorted(set(numbers)), numbers)


if __name__ == "__main__":
    unittest.main()
