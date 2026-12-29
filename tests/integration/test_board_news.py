"""Wired 1.2: the board that is linked to the news of Wired 1.1 (RFC 4, section 8.4)."""

import concurrent.futures
import itertools
import os
import random
import re
import time
import unittest

import client
import system
from harness import slowness, user_fields, wait_until
from test_boards import NEWS, WITHOUT_BOARDS, BoardsTestCase, grants

FS, GS = "\x1c", "\x1d"
EDITOR = dict(password="secret", post_news=1, clear_news=1)
DATES = ["2008-01-02T03:04:05+01:00", "2011-06-07T08:09:10Z", "2012-02-30T00:00:00+00:00", "yesterday", "", "1904-01-01T00:00:00-05:00"]


def old_post(text="old", nick="Old", date=DATES[0]):
    return FS.join((nick, date, text))


class NewsTestCase(BoardsTestCase):
    def start_news(self, *posts, config=None, contents=None, start=True, **accounts):
        """With posts in the file, the latest first, and "editor", who can post and clear the news."""
        lines = {"admin": dict(password="secret", edit_accounts=1, clear_news=1, post_news=1, delete_accounts=1, create_accounts=1,
                               elevate_privileges=1), "editor": EDITOR, "member": dict(password="secret"), "guest": {}, **accounts}
        return self.start_server(config, start=start, files={"news": GS.join(posts) if contents is None else contents}, **lines)

    def news(self, connection):
        """All posts as the raw text of the 320s."""
        items, _ = connection.request_list("NEWS", item=320, end=321)
        return [FS.join(item.fields) for item in items]

    def texts(self, connection):
        return [post.split(FS)[-1] for post in self.news(connection)]

    def in_file(self, server):
        return [post for post in self.read(server).split(GS) if post]

    def read(self, server, name="news"):
        with open(server.path(name), "rb") as file:
            return file.read().decode("utf-8", "surrogateescape")

    def change_file(self, server, change, *arguments):
        """As an old server or an editor does. Two changes in a row are not mistaken for one."""
        data = GS.join(change(self.in_file(server), *arguments))
        with open(server.path("news.new"), "wb") as file:
            file.write(data.encode("utf-8", "surrogateescape"))
        system.patiently(os.replace, server.path("news.new"), server.path("news"))

    def topics(self, connection, *attributes):
        return self.listed(connection, "b" + NEWS, *attributes)

    def topic_texts(self, connection):
        return [topic["text"] for topic in self.topics(connection)]

    def stop_store(self, server):
        system.move_database(server.path("database"), server.path("moved"))

    def start_store(self, server):
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.1)


class OldClientsTest(NewsTestCase):
    """What sessions of Wired 1.1 get, and what is in the file, is the same as with a server without boards."""

    def contents(self):
        yield ""
        yield GS
        yield GS.join(["a", "", "b" + FS, FS, FS + FS, FS + FS + FS, FS.join("abcdef"), "", ""])
        yield GS.join(old_post(date=date) for date in DATES)
        yield GS.join([old_post(), old_post(), "same", "same", "same"]) + GS
        yield GS.join([old_post("a\rb\r\nc\n\r"), old_post("\t \n\n"), old_post("\0zero\0"), old_post("", "", ""), "\n"])
        yield GS.join([old_post("Gr\udc9f\udca7e aus M\udc9fnchen", "J\udc9arg"), old_post("\udcc3("), "\udcff" * 10, old_post("Gr\u00fc\u00dfe \U0001f600")])
        yield GS.join([old_post("x" * 70000, "n" * 5000), old_post("\x01\x02\x07\x1b\x7f\x1e"), old_post("e\u0301\u2028\ufeff")])
        generator = random.Random(7)
        for _ in range(12):
            yield "".join(generator.choice(["a", "b", "\n", "\r", FS, FS, GS, GS, " ", "\0", "\udc8a", "\u00e4", DATES[0], "\x1e"])
                          for _ in range(generator.randrange(200)))

    def sent(self, posts):
        """Only the file keeps invalid UTF-8, which servers have passed on until 2.0."""
        return [re.sub("[\udc80-\udcff\ufffd]+", "\ufffd", post) for post in posts]

    def test_all_kinds_of_files(self):
        for contents, limit in itertools.product(self.contents(), (0, 3)):
            with self.subTest(ascii(contents[:60]), limit=limit):
                server = self.start_news(contents=contents, config={"news limit": limit})
                posts = [post for post in contents.split(GS) if post]
                editor = self.login(server, "editor", "secret", nick="Editor")
                # The limit applies when something is written.
                self.assertEqual(self.sent(posts[:limit or None]), self.sent(self.news(editor)[:limit or None]))
                if limit == 0:
                    self.assertEqual(contents, self.read(server))
                for text in ("new", "two\nlines"):
                    message = editor.request("POST", text, reply=322)
                    self.assertEqual(["Editor", text], message.fields[::2])
                    posts = ([FS.join(message.fields)] + posts)[:limit or None]
                    self.assertEqual(self.sent(posts), self.sent(self.news(editor)))
                self.assertEqual(GS.join(posts), self.read(server))
                server.restart()
                editor = self.login(server, "editor", "secret")
                self.assertEqual(self.sent(posts), self.sent(self.news(editor)))
                self.assertEqual([], editor.exchange("CLEARNEWS"))
                self.assertEqual(([], ""), (self.news(editor), self.read(server)))
                self.assert_alive(server)
                server.stop()

    def test_all_that_can_be_posted(self):
        self.require_plain_sessions("extended ones can't send most of it")
        server = self.start_news()
        editor, reader = self.login(server, "editor", "secret", nick="Ed\u00e4"), self.login(server)
        posts = []
        for text in ("a\rb\r\nc", "\x01\x07", "tab\t\n\n", "x" * 70000, " ", "", "\u2028\ufeff"):
            message = editor.request("POST", text, reply=322)
            self.assertEqual(["Ed\u00e4", text], message.fields[::2])
            self.assertEqual(message, reader.wait_for(322))
            posts.insert(0, FS.join(message.fields))
        self.assertEqual(posts, self.news(reader))
        self.assertEqual(GS.join(posts), self.read(server))


class ImportTest(NewsTestCase):
    def test_posts_become_topics(self):
        posts = [old_post("third", "C", "2010-01-01T00:00:00+00:00"), "without fields", old_post("two\rlines", "A"), old_post("a" + FS + "b")]
        server = self.start_news(*posts)
        before = self.read(server)
        editor, guest = self.member(server, "editor"), self.extended(server)
        topics = self.topics(guest)
        self.assertEqual([("Old", "a b"), ("A", "two\nlines"), ("", "without fields"), ("C", "third")],
                         [(topic["nick"], topic["text"]) for topic in topics])
        self.assertEqual([1199239445, 1199239445, 1262304000], [int(time) for time, in self.query(
            server, "SELECT time FROM posts WHERE text != 'without fields' ORDER BY number")])
        for topic in topics:
            self.assertEqual(("", False, "0"), (topic["login"], "member" in topic, topic["replies"]))
        self.assertEqual({"0"}, {topic["unread"] for topic in self.topics(editor)})
        board = next(message for message in editor.run("BOARDS").messages if message.code == 360)
        self.assertEqual(([NEWS, "News"], {"news": "1", "position": "1", "topics": "4", "last": topics[-1]["id"], "unread": "0", "write": "1",
                                           "answer": "1"}), (board.fields, board.attributes))
        self.assertEqual((before, before), (self.read(server), self.read(server, "news.original")))
        self.assertTrue(system.is_private(server.path("news.original")))
        self.assertEqual(posts, self.news(self.login(server)))
        # They belong to nobody.
        self.assertEqual((516, 516), (guest.run("EDIT", topics[0]["id"], "x").code, guest.run("DELETEENTRY", topics[0]["id"]).code))

    def test_only_once(self):
        """Neither a restart, nor an empty list, nor the removal of the link brings the board back."""
        server = self.start_news(old_post())
        admin = self.extended(server, "admin", "secret")
        self.assertEqual((0, 0), (admin.run("EDITBOARD", NEWS, "news=0").code, admin.run("DELETEBOARD", NEWS).code))
        server.restart()
        admin = self.extended(server, "admin", "secret")
        self.assertEqual([], [message for message in admin.run("BOARDS").messages if message.code == 360])
        self.assertEqual(([old_post()], [old_post()]), (self.news(admin), self.in_file(server)))

    def test_mac_encoding(self):
        server = self.start_news(contents=FS.join(("J\udc9arg", DATES[0], "Gr\udc9f\udca7e")))
        topic, = self.topics(self.extended(server))
        self.assertEqual(("J\u00f6rg", "Gr\u00fc\u00dfe"), (topic["nick"], topic["text"]))

    def test_long_post(self):
        """Boards can't have all of it, but the news still do."""
        server = self.start_news(old_post("\u00e4" * 40000))
        guest = self.extended(server)
        self.assertEqual("\u00e4" * 32768, self.topics(guest)[0]["text"])
        self.assertEqual(["\u00e4" * 40000], self.texts(guest))

    def test_unreadable_file(self):
        """The board waits until the file can be read. Nothing gets lost."""
        server = self.start_news(old_post(), start=False)
        os.rename(server.path("news"), server.path("saved"))
        os.mkdir(server.path("news"))
        server.start()
        guest = self.extended(server)
        os.rmdir(server.path("news"))
        os.rename(server.path("saved"), server.path("news"))
        self.assertEqual([old_post()], self.news(self.login(server)))
        self.assertEqual("1", guest.wait_for(361).attributes["topics"])
        self.assertEqual(["old"], self.topic_texts(guest))

    def test_large_file(self):
        """Neither the start nor the next post takes long."""
        posts = [old_post("%d " % number + "text " * 200, "Nick%d" % (number % 50)) for number in range(8000)]
        server = self.start_news(*posts, start=False)
        start = time.monotonic()
        server.start()
        editor = self.login(server, "editor", "secret")
        started = time.monotonic() - start
        self.assertEqual(posts, self.news(editor))
        start = time.monotonic()
        editor.exchange("POST", "new")
        posted = time.monotonic() - start
        self.assertEqual(8001, len(self.in_file(server)))
        print("PRINT large file: start %.2f s, post %.2f s" % (started, posted), flush=True)
        self.assertLess(started, 15 * slowness())
        self.assertLess(posted, 5 * slowness())


class BoardTest(NewsTestCase):
    def test_both_directions(self):
        """Sessions without boards get a 322 with the fallback text, those with them a 352, and nobody gets both."""
        server = self.start_news()
        editor, guest = self.member(server, "editor"), self.extended(server)
        others = [self.login(server), self.extended(server, extension=WITHOUT_BOARDS), self.extended(server, extension=client.TAGS_ONLY)]
        for command, text in ((("POST", "posted"), "posted"), (("WRITE", "b" + NEWS, "text", "title=Title"), "Title\ntext"),
                              (("WRITE", "b" + NEWS, "bold text", "style=bold:0,4"), None)):
            result = editor.run(*command)
            self.assertEqual(0, result.code)
            self.assertEqual([352], [message.code for message in result.messages if message.code in (322, 352)])
            message = guest.wait_for(352)
            self.assertEqual(("b" + NEWS, "editor", "1"), (message.fields[0], message.fields[5], message.attributes["member"]))
            posts = [other.wait_for(322).fields for other in others]
            self.assertEqual([posts[0]] * 3, posts)
            if text:
                self.assertEqual(text, posts[0][2])
            for connection in others:
                self.assert_nothing(connection, 322, 352, 361)
            self.assert_nothing(guest, 322, 352)
            self.assertEqual(FS.join(posts[0]), self.news(others[0])[0])
        self.assertEqual(self.news(guest), self.in_file(server))

    def test_edited_and_deleted(self):
        server = self.start_news(old_post())
        editor, plain = self.member(server, "editor"), self.login(server)
        first, second, third = (self.write(editor, "b" + NEWS, text) for text in ("first", "second", "third"))
        reply = self.write(editor, "t" + first, "reply")
        plain.sync()
        for command, texts in ((("EDIT", first, "changed", "title=Title"), ["third", "second", "Title\nchanged", "old"]),
                               (("EDIT", reply, "x"), ["third", "second", "Title\nchanged", "old"]),
                               (("DELETEENTRY", second), ["third", "Title\nchanged", "old"]),
                               (("DELETEENTRY", first), ["third", "old"]),           # leaves a placeholder
                               (("DELETEENTRY", reply), ["third", "old"]),
                               (("DELETEENTRY", third, "tree=1"), ["old"])):
            with self.subTest(command):
                self.assertEqual(0, editor.run(*command).code)
                self.assertEqual((texts, texts), (self.texts(plain), [post.split(FS)[2] for post in self.in_file(server)]))
        self.assert_nothing(plain, 322)
        imported, = self.topics(editor)
        admin = self.extended(server, "admin", "secret")
        self.assertEqual(0, admin.run("DELETEENTRY", imported["id"]).code)
        self.assertEqual(([], ""), (self.news(plain), self.read(server)))

    def test_deleted_account(self):
        server = self.start_news(old_post())
        admin, editor = self.extended(server, "admin", "secret"), self.member(server, "editor")
        self.write(editor, "b" + NEWS)
        self.assertEqual(0, admin.run("DELETEUSER", "editor", "entries=1").code)
        self.assertEqual((["old"], [old_post()]), (self.texts(admin), self.in_file(server)))

    def test_clear(self):
        """The topics stay on the board, but nothing lists them again."""
        server = self.start_news(old_post())
        editor, guest, plain = self.member(server, "editor"), self.extended(server), self.login(server)
        topic = self.write(editor, "b" + NEWS, "topic")
        self.assertEqual(0, editor.run("CLEARNEWS").code)
        self.assertEqual(([], "", ["old", "topic"]), (self.news(plain), self.read(server), self.topic_texts(guest)))
        self.assert_nothing(guest, 353, 354, 357, 361)
        self.assertEqual(0, editor.run("EDIT", topic, "edited").code)
        self.assertEqual(0, editor.run("POST", "new").code)
        server.restart()
        guest = self.extended(server)
        self.assertEqual((["new"], ["old", "edited", "new"]), (self.texts(guest), self.topic_texts(guest)))
        self.assertEqual(516, guest.run("CLEARNEWS").code)

    def test_limit(self):
        """It is one of the list, and not of the board."""
        server = self.start_news(old_post("2"), old_post("1"), config={"news limit": 3})
        editor = self.member(server, "editor")
        numbers = [self.write(editor, "b" + NEWS, text) for text in "345"]
        self.assertEqual((["5", "4", "3"], list("12345")), (self.texts(editor), self.topic_texts(editor)))
        self.assertEqual(0, editor.run("DELETEENTRY", numbers[-1]).code)
        self.assertEqual((["4", "3", "2"], 3), (self.texts(editor), len(self.in_file(server))))
        self.assertEqual(0, editor.run("CLEARNEWS").code)
        self.assertEqual(([], ""), (self.news(editor), self.read(server)))

    def test_rights(self):
        """All can read, and "post-news" alone decides about new topics."""
        server = self.start_news(poster=dict(password="secret", post_news=1), keeper=dict(password="secret", edit_accounts=1))
        admin, poster, keeper, guest = (self.extended(server, "admin", "secret"), self.member(server, "poster"), self.member(server, "keeper"),
                                        self.extended(server))
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("guest"), "rights=read-boards=0").code)
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("poster", "secret", post_news=1), "rights=start-topics=0 write-replies=0").code)
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, "closed=1", grants(("user", "guest", 0, 1, None), ("user", "keeper", 1, 1, 1),
                                                                             ("user", "poster", 1, 0, None))).code)
        for connection, write, answer in ((admin, True, True), (poster, True, False), (keeper, False, True), (guest, False, False)):
            board = next(message for message in connection.run("BOARDS").messages if message.code == 360 and message.fields[0] == NEWS)
            self.assertEqual((write, answer), ("write" in board.attributes, "answer" in board.attributes))
            self.assertEqual(0 if write else 516, connection.run("WRITE", "b" + NEWS, "x").code)
            topic = self.topics(connection)[0]["id"]
            self.assertEqual(0 if answer else 516, connection.run("WRITE", "t" + topic, "x").code)
        self.assertEqual(516, keeper.run("POST", "x").code)


class LinkTest(NewsTestCase):
    def events(self, connection):
        return [(message.code, message.fields[0]) for message in connection.sync() if message.code in (322, 352, 353, 354, 357, 361, 362)]

    def test_remove_and_make(self):
        server = self.start_news(old_post("one"))
        admin, guest, plain = self.extended(server, "admin", "secret"), self.extended(server), self.login(server)
        self.write(admin, "b" + NEWS, "two")
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, "news=0").code)
        for connection in (admin, guest, plain):
            connection.sync()
        # From now on, they are independent.
        self.assertEqual(0, admin.run("POST", "three").code)
        for connection in (guest, plain):
            self.assertEqual("three", connection.wait_for(322).fields[2])
        self.write(admin, "b" + NEWS, "topic")
        self.assertEqual(([(352, "b" + NEWS)], []), (self.events(guest), self.events(plain)))
        self.assertEqual((["three", "two", "one"], ["one", "two", "topic"]), (self.texts(plain), self.topic_texts(guest)))
        # A board that has topics can not have the news in addition, but a new one can.
        self.assertEqual(516, admin.run("EDITBOARD", NEWS, "news=1").code)
        board = self.create(admin, "Other", "closed=1")
        admin.sync()
        self.assertEqual(0, admin.run("EDITBOARD", board, "news=1").code)
        self.assertEqual([(361, board)], self.events(guest))
        self.assertEqual([], self.events(plain))
        self.assertEqual(["one", "two", "three"], [entry["text"] for entry in self.listed(guest, "b" + board)])
        self.assertEqual({"0"}, {entry["unread"] for entry in self.listed(self.member(server), "b" + board)})
        self.assertEqual(["three", "two", "one"], self.texts(plain))
        for command, code in ((("DELETEBOARD", board), 516), (("EDITBOARD", NEWS, "news=1"), 516), (("EDITBOARD", NEWS, "news=0"), 0),
                              (("EDITBOARD", board, "news=1"), 0), (("DELETEBOARD", NEWS), 0), (("EDITBOARD", board, "news=0"), 0)):
            self.assertEqual(code, admin.run(*command).code, command)
        # It is closed, which counts again.
        self.assertEqual([(362, NEWS), (362, board)], self.events(guest)[-2:])
        self.assertEqual((0, ["three", "two", "one"]), (admin.run("DELETEBOARD", board).code, self.texts(plain)))

    def test_board_with_topics(self):
        """Only without news, and if all could read them before."""
        server = self.start_news(old_post("old"), silent=dict(password="secret"))
        admin, guest, plain = self.extended(server, "admin", "secret"), self.extended(server), self.login(server)
        board = self.create(admin, "Board")
        topics = [self.write(admin, "b" + board, text, "title=Title") for text in "ab"]
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, "news=0").code)
        self.assertEqual(516, admin.run("EDITBOARD", board, "news=1").code)
        self.assertEqual(0, admin.run("CLEARNEWS").code)
        for attributes, code in ((("closed=1",), 516), ((grants(("user", "silent", 0, None, None)),), 516),
                                 (("closed=1", grants(*(("user", name, 1, None, None) for name in ("guest", "member", "silent", "editor")))), 0),
                                 (("news=0",), 0), (("closed=0", grants(("user", "guest", 0, None, None))), 516),
                                 (("closed=0", grants(("user", "guest", None, None, None))), 0)):
            attributes = attributes if "news=0" in attributes else (*attributes, "news=1")
            with self.subTest(attributes):
                before = self.boards(admin)[board]
                self.assertEqual(code, admin.run("EDITBOARD", board, *attributes).code)
                if "news=0" in attributes:
                    self.assertEqual(0, admin.run("CLEARNEWS").code)      # they have stayed the news
                if code:
                    self.assertEqual(before, self.boards(admin)[board])
        self.assertEqual(["Title\nb", "Title\na"], self.texts(plain))
        self.assertEqual([], [event for event in self.events(plain) if event[0] == 322])
        self.assertNotIn(352, [code for code, _ in self.events(guest)][3:])
        self.assertEqual(self.news(plain), self.in_file(server))
        self.assertEqual(topics, [entry["id"] for entry in self.listed(guest, "b" + board)])

    def test_create_with_link(self):
        """"CREATEBOARD" has no such attribute, and the new board is an ordinary one."""
        server = self.start_news()
        admin = self.extended(server, "admin", "secret")
        board = self.create(admin, "Board", "news=1")
        self.assertNotIn("news", self.boards(admin)[board])

    def test_many_topics(self):
        """More than anybody wants to get one by one: a 361 and a 357 instead."""
        server = self.start_news()
        guest, plain = self.extended(server), self.login(server)
        self.change_file(server, lambda _: [old_post(str(number)) for number in range(150)])
        self.assertEqual(150, len(self.news(plain)))
        self.assertEqual([(361, NEWS), (357, "b" + NEWS)], self.events(guest))
        self.assertEqual([], self.events(plain))


class OtherProgramsTest(NewsTestCase):
    def test_changes(self):
        """By hand or by an older server, while it runs and while it does not."""
        for stopped in (False, True):
            with self.subTest(stopped=stopped):
                server = self.start_news(*(old_post(text) for text in "cba"))
                member, plain = self.member(server), self.login(server)
                expected_topics = list("abc")
                for change, texts, new in (
                        (lambda posts: [old_post("d")] + posts, "dcba", "d"),
                        (lambda posts: posts[1:], "cba", ""),
                        (lambda posts: posts[:1] + posts[2:], "ca", ""),
                        (lambda posts: [posts[0], old_post("changed")], ["changed", "c"], ["changed"]),
                        (lambda posts: posts + [old_post("end"), old_post("last")], ["end", "last", "changed", "c"], ["last", "end"]),
                        (lambda posts: posts, ["end", "last", "changed", "c"], []),
                        (lambda posts: [], [], []),
                        (lambda posts: [old_post("a"), old_post("a")], "aa", "aa")):
                    if stopped:
                        server.stop()
                    self.change_file(server, change)
                    if stopped:
                        server.start()
                        member, plain = self.member(server), self.login(server)
                    self.assertEqual(list(texts), self.texts(plain))
                    expected_topics += list(new)
                    self.assertEqual(expected_topics, self.topic_texts(member))
                    if not stopped:
                        for text in new:
                            message = member.wait_for(352)
                            self.assertEqual((text, "", False), (message.fields[6], message.fields[5], "member" in message.attributes))
                    self.assert_nothing(member, 352, 353, 354)
                    self.assert_nothing(plain, 322)
                new = [topic["unread"] for topic in self.topics(member)]
                self.assertEqual(["0"] * 3 + ["1"] * (len(new) - 3), new)
                server.stop()

    def test_missing_file(self):
        """Is no order to clear the news."""
        server = self.start_news(old_post("one"))
        editor = self.member(server, "editor")
        os.unlink(server.path("news"))
        self.assertEqual(["one"], self.texts(editor))
        self.assertEqual(0, editor.run("POST", "two").code)
        self.assertEqual(["two", "one"], [post.split(FS)[2] for post in self.in_file(server)])
        os.unlink(server.path("news"))
        server.restart()
        self.assertEqual((2, ["two", "one"]), (len(self.in_file(server)), self.texts(self.login(server))))

    def test_changed_while_not_listed(self):
        """What the file did not have because of the limit is not missing."""
        server = self.start_news(config={"news limit": 2})
        editor = self.member(server, "editor")
        for text in "abcd":
            self.write(editor, "b" + NEWS, text)
        self.change_file(server, lambda posts: posts[1:])
        self.assertEqual(["c", "b"], self.texts(editor))
        self.change_file(server, lambda posts: [])
        self.assertEqual([], self.texts(editor))
        self.assertEqual(list("abcd"), self.topic_texts(editor))

    def test_change_with_a_post(self):
        """Both are kept."""
        server = self.start_news(old_post("one"))
        editor = self.member(server, "editor")
        self.change_file(server, lambda posts: [old_post("by hand")] + posts)
        self.assertEqual(0, editor.run("POST", "posted").code)
        self.assertEqual((["posted", "by hand", "one"],) * 2, (self.texts(editor), [post.split(FS)[2] for post in self.in_file(server)]))

    def test_found_by_the_timer_or_a_reload(self):
        server = self.start_news(old_post("one"))
        guest = self.extended(server)
        self.change_file(server, lambda posts: [old_post("two")] + posts)
        self.reload(server)
        self.assertEqual("two", guest.wait_for(352).fields[6])


class FailureTest(NewsTestCase):
    def test_store_fails(self):
        """The news go on with the file alone. Later, the posts have their authors, and all who know boards get to know them."""
        server = self.start_news(old_post("one"), extra=dict(post_news=1))
        editor, other, guest, plain = (self.member(server, "editor"), self.extended(server, "extra"), self.extended(server),
                                       self.login(server, "editor", "secret"))
        self.write(editor, "b" + NEWS, "two")
        plain.sync()
        guest.sync()
        self.stop_store(server)
        self.assertEqual((0, 0), (editor.run("POST", "three").code, other.run("POST", "four").code))
        plain.send("POST", "five")
        self.assertEqual(["three", "four", "five"], [plain.wait_for(322).fields[2] for _ in range(3)])
        self.assertEqual(["five", "four", "three", "two", "one"], self.texts(plain))
        self.assertEqual(500, editor.run("WRITE", "b" + NEWS, "x").code)
        self.assert_nothing(guest, 322, 352)
        self.assertTrue(system.is_private(server.path("news.authors")))
        self.start_store(server)
        self.assertEqual(["five", "four", "three", "two", "one"], self.texts(plain))
        messages = [guest.wait_for(352) for _ in range(3)]
        self.assertEqual([("three", "editor", "1"), ("four", "extra", "0"), ("five", "editor", "1")],
                         [(message.fields[6], message.fields[5], message.attributes["member"]) for message in messages])
        self.assertFalse(os.path.exists(server.path("news.authors")))
        self.assert_nothing(plain, 322)
        self.assertEqual(0, self.member(server, "editor").run("EDIT", messages[0].fields[1], "edited").code)
        self.assertEqual(516, self.extended(server, "extra").run("EDIT", messages[1].fields[1], "edited").code)
        self.assertEqual(["five", "four", "edited", "two", "one"], self.texts(plain))

    def test_same_posts_while_the_store_fails(self):
        """Each has the author who wrote it. Without all of them, nobody gets one that may be somebody else's."""
        for lost in (False, True):
            with self.subTest(lost=lost):
                server = self.start_news(old_post("one"), extra=dict(post_news=1, password="secret"))
                editor, extra = self.member(server, "editor"), self.member(server, "extra")
                for connection in (editor, extra):
                    connection.run("NICK", "Same")
                self.stop_store(server)
                # All need the same second, which time() of Linux reaches some milliseconds late.
                time.sleep(1.05 - time.time() % 1)
                self.assertEqual([0, 0, 0], [connection.run("POST", "text").code for connection in (editor, extra, editor)])
                self.assertEqual(1, len({post.split(FS)[1] for post in self.in_file(server)[:3]}))
                if lost:
                    self.change_file(server, lambda posts: posts[1:])
                self.start_store(server)
                self.assertEqual(["text"] * (2 if lost else 3) + ["one"], self.texts(extra))
                topics = self.topics(extra)[1:]
                self.assertEqual(["", ""] if lost else ["editor", "extra", "editor"], [topic["login"] for topic in topics])
                self.assertEqual([516, 516] if lost else [516, 0, 516], [extra.run("EDIT", topic["id"], "edited").code for topic in topics])

    def test_clear_while_the_store_fails(self):
        server = self.start_news(old_post("one"))
        editor = self.member(server, "editor")
        self.stop_store(server)
        self.assertEqual((0, []), (editor.run("CLEARNEWS").code, self.news(editor)))
        self.assertEqual(0, editor.run("POST", "two").code)
        self.start_store(server)
        self.assertEqual((["two"], ["one", "two"]), (self.texts(editor), self.topic_texts(editor)))

    def test_limit_while_the_store_fails(self):
        """What the limit leaves out was not removed by anybody."""
        server = self.start_news(config={"news limit": 2})
        editor = self.member(server, "editor")
        numbers = [self.write(editor, "b" + NEWS, text) for text in "abc"]
        self.stop_store(server)
        self.assertEqual((0, ["d", "c"]), (editor.run("POST", "d").code, self.texts(editor)))
        self.start_store(server)
        self.assertEqual((["d", "c"], 2), (self.texts(editor), len(self.in_file(server))))
        self.assertEqual(0, editor.run("DELETEENTRY", numbers[2]).code)
        self.assertEqual(["d", "b"], self.texts(editor))
        self.reload(server, news_limit=9)
        wait_until(lambda: self.texts(editor) == ["d", "b", "a"])

    def test_limit_and_clear_while_the_store_fails(self):
        server = self.start_news(config={"news limit": 2})
        editor = self.member(server, "editor")
        for text in "abcd":
            self.write(editor, "b" + NEWS, text)
        self.stop_store(server)
        self.assertEqual((0, 0), (editor.run("CLEARNEWS").code, editor.run("POST", "e").code))
        self.start_store(server)
        self.assertEqual((["e"], list("abcde")), (self.texts(editor), self.topic_texts(editor)))
        # This is over then.
        self.write(editor, "b" + NEWS, "f")
        self.change_file(server, lambda posts: posts[:1])
        self.assertEqual(["f"], self.texts(editor))
        self.assertFalse(os.path.exists(server.path("news.authors")))

    def test_clear_and_missing_file_while_the_store_fails(self):
        for posts in [], ["two"]:
            with self.subTest(posts=posts):
                server = self.start_news(old_post("one"))
                editor = self.member(server, "editor")
                self.stop_store(server)
                self.assertEqual(0, editor.run("CLEARNEWS").code)
                os.unlink(server.path("news"))
                for text in posts:
                    self.assertEqual(0, editor.run("POST", text).code)
                self.start_store(server)
                self.assertEqual((posts, ["one"] + posts), (self.texts(editor), self.topic_texts(editor)))

    def test_missing_file_while_the_store_fails(self):
        server = self.start_news(old_post("one"))
        editor = self.member(server, "editor")
        self.stop_store(server)
        os.unlink(server.path("news"))
        self.assertEqual((0, 0, ["three", "two"]), (editor.run("POST", "two").code, editor.run("POST", "three").code, self.texts(editor)))
        self.start_store(server)
        self.assertEqual(["three", "two", "one"], self.texts(editor))
        self.assertEqual([("one", ""), ("two", "editor"), ("three", "editor")], [(topic["text"], topic["login"]) for topic in self.topics(editor)])
        self.assertEqual(3, len(self.in_file(server)))

    def test_file_that_was_unreadable(self):
        """It is the same as before, and is written again."""
        server = self.start_news(old_post("one"))
        editor = self.member(server, "editor")
        os.rename(server.path("news"), server.path("saved"))
        os.mkdir(server.path("news"))
        self.assertEqual(["one"], self.texts(editor))
        os.rmdir(server.path("news"))
        os.rename(server.path("saved"), server.path("news"))
        self.assertEqual(0, editor.run("POST", "two").code)
        self.assertEqual(2, len(self.in_file(server)))

    def test_link_stays_if_a_change_can_not_be_taken_over(self):
        server = self.start_news(old_post("one"))
        server.stop()
        self.query(server, "CREATE TRIGGER full BEFORE INSERT ON posts WHEN length(NEW.text) > 1000 BEGIN SELECT RAISE(ABORT, 'full'); END")
        server.start()
        admin = self.extended(server, "admin", "secret")
        self.change_file(server, lambda posts: [old_post("x" * 2000)] + posts)
        self.assertEqual(500, admin.run("EDITBOARD", NEWS, "news=0").code)
        self.query(server, "DROP TRIGGER full")
        time.sleep(5.1)
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, "news=0").code)
        self.assertEqual(["one", "x" * 2000], self.topic_texts(admin))

    def test_store_fails_at_the_first_start(self):
        """The board is made later, and those who posted in the meantime are known."""
        server = self.start_news(old_post("one"), start=False)
        os.mkdir(server.path("database"))
        server.start()
        editor = self.login(server, "editor", "secret")
        editor.request("POST", "two", reply=322)
        self.assertEqual(["two", "one"], self.texts(editor))
        os.rmdir(server.path("database"))
        server.restart()
        guest = self.extended(server)
        self.assertEqual([("one", ""), ("two", "editor")], [(topic["text"], topic["login"]) for topic in self.topics(guest)])
        self.assertFalse(os.path.exists(server.path("news.authors")))

    def test_file_can_not_be_written(self):
        """The board is the original. The file gets it later."""
        if system.user_id() == 0:
            self.skipTest("root can write everywhere")
        server = self.start_news(config={"news": "folder/news"}, start=False)
        os.mkdir(server.path("folder"))
        server.write("folder/news", old_post("one"))
        server.start()
        editor, plain = self.member(server, "editor"), self.login(server)
        self.addCleanup(system.chmod, server.path("folder"), 0o700)
        system.chmod(server.path("folder"), 0o500)
        self.assertEqual(0, editor.run("POST", "two").code)
        self.assertEqual((["two", "one"], ["two"]), (self.texts(plain), [plain.wait_for(322).fields[2]]))
        self.assertEqual(old_post("one"), self.read(server, "folder/news"))
        # Without the file, the news could not go on alone.
        admin = self.extended(server, "admin", "secret")
        self.assertEqual(500, admin.run("EDITBOARD", NEWS, "news=0").code)
        system.chmod(server.path("folder"), 0o700)
        self.assertEqual(0, editor.run("POST", "three").code)
        self.assertEqual(self.news(plain), self.read(server, "folder/news").split(GS))
        self.assertEqual(0, admin.run("EDITBOARD", NEWS, "news=0").code)
        self.assertEqual(["three", "two", "one"], self.texts(plain))

    def test_full(self):
        """A step that fails stands for a full disk: the post goes to the file."""
        server = self.start_news(old_post("one"))
        server.stop()
        self.query(server, "CREATE TRIGGER full BEFORE INSERT ON posts WHEN length(NEW.text) > 1000 BEGIN SELECT RAISE(ABORT, 'full'); END")
        server.start()
        editor, plain = self.member(server, "editor"), self.login(server)
        self.assertEqual(0, editor.run("POST", "x" * 2000).code)
        self.assertEqual("x" * 2000, plain.wait_for(322).fields[2])
        self.assertEqual(["x" * 2000, "one"], self.texts(plain))
        server.stop()
        self.query(server, "DROP TRIGGER full")
        server.start()
        self.assertEqual([("one", ""), ("x" * 2000, "editor")],
                         [(topic["text"], topic["login"]) for topic in self.topics(self.extended(server))])


class CrashTest(NewsTestCase):
    def crash(self, server):
        server.process.kill()
        server.process.wait()

    def assert_consistent(self, server, connection):
        """The board, the list and the file say the same, and each post is there once."""
        posts = self.news(connection)
        self.assertEqual(posts, self.in_file(server))
        texts = [post.split(FS)[-1] for post in posts]
        self.assertEqual(sorted(set(texts)), sorted(texts))
        return texts

    def test_import(self):
        """Killed at any time during the first start: the posts are imported once and completely."""
        posts = [old_post(str(number)) for number in range(3000)]
        for number in range(12):
            server = self.start_news(*posts, start=False)
            self.start_and_kill(server, number * 0.03)
            server.start()
            guest = self.extended(server)
            self.assertEqual("3000", next(message for message in guest.run("BOARDS").messages if message.code == 360).attributes["topics"])
            self.assertEqual(posts, self.in_file(server))
            self.assertEqual(posts, self.read(server, "news.original").split(GS))
            self.assertEqual(posts, self.news(guest))
            server.stop()

    def start_and_kill(self, server, delay):
        def kill():
            wait_until(lambda: server.process is not None)
            time.sleep(delay)
            self.crash(server)
        with concurrent.futures.ThreadPoolExecutor() as pool:
            killed = pool.submit(kill)
            try:
                server.start()
            except Exception:
                pass
            killed.result()

    def test_between_the_steps(self):
        """All states that a crash can leave between the store and the file."""
        for file_is_written, command, expected in (
                (False, ("POST", "two"), ["two", "one"]), (True, ("POST", "two"), ["two", "one"]),
                (False, ("CLEARNEWS",), []), (True, ("CLEARNEWS",), [])):
            with self.subTest(command, file_is_written=file_is_written):
                server = self.start_news(old_post("one"))
                editor = self.member(server, "editor")
                before = self.read(server)
                keys = {key: values for key, *values in self.query(server, "SELECT key, written, noted FROM newsfile")}
                self.assertEqual(0, editor.run(*command).code)
                server.stop()
                now = {key: values for key, *values in self.query(server, "SELECT key, written, noted FROM newsfile")}
                self.query(server, "DELETE FROM newsfile")
                for key in keys.keys() | now.keys():
                    # The store knows what is about to be written, but not that it was.
                    self.query(server, "INSERT INTO newsfile VALUES (?, ?, ?)", key, keys.get(key, [0, 0])[0], now.get(key, [0, 0])[1])
                if not file_is_written:
                    self.change_file(server, lambda _: [before])
                server.start()
                plain = self.login(server)
                self.assertEqual(expected, self.texts(plain))
                self.assertEqual(expected, self.assert_consistent(server, plain))
                self.assertEqual(len(keys) + (command[0] == "POST"), len(self.topics(self.extended(server))))
                server.stop()

    def test_at_any_time(self):
        """What was confirmed is there afterwards, what was cleared is not, and nothing is there twice."""
        server = self.start_news(old_post("old"), writer=dict(password="secret", post_news=1))
        counter, topics = itertools.count(), set()
        for number in range(12):
            confirmed, tried = [], []

            def post(connection, command):
                try:
                    for _ in range(9):
                        text = str(next(counter))
                        tried.append(text)
                        if connection.run(*command, text).code == 0:
                            confirmed.append(text)
                        time.sleep(random.random() * 0.01)
                except (client.ProtocolError, OSError):
                    pass

            sessions = self.member(server, "editor"), self.member(server, "writer")
            before = self.texts(self.login(server))
            with concurrent.futures.ThreadPoolExecutor() as pool:
                tasks = pool.submit(post, sessions[0], ("POST",)), pool.submit(post, sessions[1], ("WRITE", "b" + NEWS))
                time.sleep(random.random() * 0.15)
                self.crash(server)
                for task in tasks:
                    task.result()
            server.start()
            plain = self.login(server)
            texts = self.assert_consistent(server, plain)
            self.assertLessEqual(set(before) | set(confirmed), set(texts))
            self.assertLessEqual(set(texts), set(before) | set(tried))
            topics |= set(texts)
            if number % 4 == 3:
                editor = self.member(server, "editor")
                task = editor.send_tagged("CLEARNEWS")
                time.sleep(random.random() * 0.02)
                self.crash(server)
                server.start()
                self.assertIn(self.assert_consistent(server, self.login(server)), ([], texts))
            self.assertEqual(sorted(topics), sorted(text for text, in self.query(server, "SELECT text FROM posts")))

    def test_link(self):
        """Killed while the link is removed and made again: it exists or not, and the news are complete."""
        posts = [str(number) for number in range(300)]
        server = self.start_news(*map(old_post, posts))
        for _ in range(8):
            admin = self.extended(server, "admin", "secret")
            admin.send_tagged("EDITBOARD", NEWS, "news=0")
            time.sleep(random.random() * 0.05)
            self.crash(server)
            server.start()
            admin = self.extended(server, "admin", "secret")
            self.assertEqual(posts, self.texts(admin))
            self.assertEqual(posts, [post.split(FS)[2] for post in self.in_file(server)])
            linked = self.query(server, "SELECT number FROM boards WHERE news")
            for board, in linked:
                self.assertEqual(0, admin.run("EDITBOARD", board, "news=0").code)
            board = self.create(admin, "Another")
            admin.send_tagged("EDITBOARD", board, "news=1")
            time.sleep(random.random() * 0.05)
            self.crash(server)
            server.start()
            admin = self.extended(server, "admin", "secret")
            self.assertEqual(posts, self.texts(admin))
            linked = self.query(server, "SELECT number FROM boards WHERE news")
            topics = self.boards(admin)[board]["topics"]
            self.assertEqual("300" if linked else "0", topics)
            if linked:
                self.assertEqual(0, admin.run("EDITBOARD", board, "news=0").code)
            self.assertEqual(0, admin.run("DELETEBOARD", NEWS).code if self.query(
                server, "SELECT 1 FROM boards WHERE number = 1 AND NOT deleted") else 0)
            next_board = self.create(admin, "Next")
            self.assertEqual(0, admin.run("EDITBOARD", next_board, "news=1").code)
            self.assertEqual(posts, self.texts(admin))
            self.assertEqual(0, admin.run("EDITBOARD", next_board, "news=0").code)
            admin.run("EDITBOARD", NEWS, "news=1")


class RacesTest(NewsTestCase):
    def test_reading_while_the_link_changes(self):
        """The news are complete, wherever they come from."""
        server = self.start_news(*(old_post(str(number)) for number in range(300)))
        admin, plain = self.extended(server, "admin", "secret"), self.login(server)

        def link(board=NEWS):
            for _ in range(12):
                self.assertEqual(0, admin.run("EDITBOARD", board, "news=0").code)
                self.assertEqual(0, admin.run("DELETEBOARD", board).code)
                board = self.create(admin)
                self.assertEqual(0, admin.run("EDITBOARD", board, "news=1").code)

        with concurrent.futures.ThreadPoolExecutor() as pool:
            task = pool.submit(link)
            while not task.done():
                self.assertEqual([str(number) for number in range(300)], self.texts(plain))
            task.result()

    def test_everything_at_once(self):
        """Posts from both sides, changes of the file and of the link. All that was confirmed is in the list and in the file."""
        accounts = {"writer%d" % number: dict(password="secret", post_news=1) for number in range(3)}
        server = self.start_news(old_post("old"), **accounts)
        admin, watcher, plain = self.extended(server, "admin", "secret"), self.extended(server), self.login(server)
        confirmed = ["old"]

        def write(name, command):
            connection = self.member(server, name)
            for number in range(9):
                text = "%s %d" % (name, number)
                if connection.run(*command, text).code == 0:
                    confirmed.append(text)

        def link():
            for _ in range(5):
                self.assertEqual(0, admin.run("EDITBOARD", NEWS, "news=0").code)
                board = self.create(admin, "Board")
                self.assertEqual(0, admin.run("EDITBOARD", board, "news=1").code)
                self.assertEqual(0, admin.run("EDITBOARD", board, "news=0").code)
                self.assertEqual(0, admin.run("DELETEBOARD", board).code)
                time.sleep(0.01)

        with concurrent.futures.ThreadPoolExecutor() as pool:
            tasks = [pool.submit(write, name, ("POST",)) for name in accounts] + [pool.submit(link)]
            for task in tasks:
                task.result()
        self.assertEqual(sorted(confirmed), sorted(self.texts(plain)))
        self.assertEqual(self.news(plain), self.in_file(server))
        posted = [message.fields[2] for message in plain.sync() if message.code == 322]
        self.assertEqual(sorted(confirmed[1:]), sorted(posted))


if __name__ == "__main__":
    unittest.main()
