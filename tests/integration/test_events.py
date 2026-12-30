"""Wired 1.2: what somebody did to the server or to others (RFC 4, section 10.12)."""

import base64
import os
import time

import client
from harness import ALL_PRIVILEGES, account_line, group_fields, user_fields, wait_until
from test_boards import ADMIN
from test_monitor import ADDRESS, seconds
from test_rights import RightsTestCase, rights_line
from test_settings import PNG

EVENTS_ONLY = "x1 draft=1 events=1"
GS = "\x1d"
DAY = 86400
# Who can read events, but nothing else that is special.
READER = rights_line(user_fields("reader", "secret"), "read-events=1")


class EventsTestCase(RightsTestCase):
    def start(self, config=None, users="", **options):
        return self.start_server(config, files={
            "users": account_line(user_fields("admin", **{**ALL_PRIVILEGES, **ADMIN})) + account_line(user_fields("guest")) + READER + users,
            **options.pop("files", {})}, **options)

    def session(self, server, name="reader", **options):
        return self.extended(server, name, "secret", extension=EVENTS_ONLY, **options)

    def full(self, server, name="admin", password="secret", **options):
        return self.extended(server, name, password, extension=client.EXTENSION, **options)

    def result(self, connection, *arguments):
        result = connection.run("EVENTS", *arguments)
        self.assertEqual(0, result.code, arguments)
        return result

    def messages(self, connection, *arguments):
        return [message for message in self.result(connection, *arguments).messages if message.code == 670]

    def count(self, server):
        return self.query(server, "SELECT COUNT(*) FROM events")[0][0]

    def events(self, connection, *arguments):
        """The name of each with the attributes, but without who did it."""
        return [(message.fields[2], {name: value for name, value in message.attributes.items() if name not in ("nick", "login", "member")})
                for message in self.messages(connection, *arguments)]

    def names(self, connection, *arguments):
        return [name for name, _ in self.events(connection, *arguments)]

    def numbers(self, connection, *arguments):
        return [int(message.fields[0]) for message in self.messages(connection, *arguments)]

    def add(self, server, count, event="news-cleared", age=0, **values):
        """Put events into the database that nobody has caused."""
        columns = "".join(", " + name for name in values)
        for number in range(count):
            self.query(server, "INSERT INTO events (time, event%s) VALUES (?, ?%s)" % (columns, ", ?" * len(values)),
                       int(time.time()) - age, event, *(value % number if "%" in str(value) else value for value in values.values()))


class EventsTest(EventsTestCase):
    def test_who_and_when(self):
        started = time.time()
        server = self.start()
        admin = self.full(server, nick="Zoë")
        self.assertEqual(0, admin.run("CREATEGROUP", *user_fields("staff")[:1], *["0"] * 23).code)
        event, = self.messages(admin)
        self.assertEqual("group-created", event.fields[2])
        self.assertEqual({"group": "staff", "nick": "Zoë", "login": "admin", "member": "1"}, event.attributes)
        self.assertTrue(started - 2 <= seconds(event.fields[1]) <= time.time() + 1)

    def test_accounts(self):
        server = self.start()
        admin, plain = self.full(server), self.login(server, "admin", "secret")
        fields = user_fields("zoe", "secret")
        self.assertEqual([], plain.codes("CREATEUSER", *fields))
        self.assertEqual([], plain.codes("EDITUSER", *user_fields("zoe", "other", kick_users=1, download_speed=5, files="x")))
        self.assertEqual(0, admin.run("CREATEGROUP", "staff", *fields[3:]).code)
        self.assertEqual(0, admin.run("EDITGROUP", "staff", *fields[3:], "rights=invite=1").code)
        # Nothing has changed.
        self.assertEqual(0, admin.run("EDITGROUP", "staff", *fields[3:]).code)
        self.assertEqual(0, admin.run("DELETEGROUP", "staff").code)
        self.assertEqual(0, admin.run("DELETEUSER", "zoe").code)
        self.assertEqual(0, admin.run("CREATEUSER", *fields).code)
        self.assertEqual(0, admin.run("DELETEUSER", "zoe", "entries=1").code)
        # Neither does what has failed appear.
        self.assertEqual(513, admin.run("DELETEUSER", "zoe").code)
        self.assertEqual([
            ("user-created", {"user": "zoe"}),
            ("user-changed", {"user": "zoe", "changes": GS.join(("password", "privileges", "limits", "folder"))}),
            ("group-created", {"group": "staff"}), ("group-changed", {"group": "staff", "changes": "rights"}),
            ("group-deleted", {"group": "staff"}), ("user-deleted", {"user": "zoe", "entries": "0"}),
            ("user-created", {"user": "zoe"}), ("user-deleted", {"user": "zoe", "entries": "1"})], self.events(admin, "group=accounts"))

    def test_withheld_rights(self):
        """The server takes them away if somebody without them gives an account a password."""
        server = self.start(users=rights_line(user_fields("limited", "secret", edit_accounts=1), "read-history=0") +
                            rights_line(user_fields("zoe"), "style-text=0 read-history=0") + rights_line(user_fields("max"), "start-topics=0"))
        limited = self.login(server, "limited", "secret")
        for name in ("zoe", "max"):
            self.assertEqual([], limited.codes("EDITUSER", *user_fields(name, "other", edit_accounts=1)))
        self.assertEqual([("user-changed", {"user": "zoe", "changes": GS.join(("password", "privileges"))}),
                          ("user-changed", {"user": "max", "changes": GS.join(("password", "privileges", "rights"))})],
                         self.events(self.full(server), "group=accounts"))

    def test_moderation(self):
        server = self.start(self.BOTH_ADDRESSES)
        admin, plain = self.full(server), self.login(server, "admin", "secret", ends=self.OTHER_ADDRESS)
        victims = [self.login(server, nick="Zoë") for _ in range(2)]
        plain.send("KICK", victims[0].uid, "a\nb")
        victims[0].wait_closed()
        plain.send("BAN", victims[1].uid, "")
        victims[1].wait_closed()
        wait_until(lambda: self.count(server) == 2)
        ban, = [message for message in admin.run("BANS").messages if message.code == 662]
        self.assertEqual(0, admin.run("LIFTBAN", ban.fields[0]).code)
        plain.sync()
        self.assertEqual([], plain.codes("CLEARNEWS"))
        user = {"user": "guest", "user-nick": "Zoë", "ip": ADDRESS}
        self.assertEqual([("user-kicked", {**user, "reason": "a\nb"}), ("user-banned", {**user, "reason": "", "until": ban.fields[2]}),
                          ("ban-lifted", user), ("news-cleared", {})], self.events(admin, "group=moderation"))

    def test_entries(self):
        """Only those of others, but not what they said."""
        server = self.start(users=account_line(user_fields("member", "secret")))
        admin, member = self.full(server), self.full(server, "member")
        board = admin.run("CREATEBOARD", "Plans").attributes["id"]
        for writer in (admin, member):
            writer.run("SAY", 1, "secret text")
            topic = writer.run("WRITE", "b" + board, "secret text", "title=secret").attributes["id"]
            reply = writer.run("WRITE", "t" + topic, "secret text").attributes["id"]
            self.assertEqual(0, admin.run("DELETEENTRY", reply).code)
            self.assertEqual(0, admin.run("DELETEENTRY", topic).code)
        for entry in [message.named(client.ENTRY_FIELDS)["id"] for message in admin.run("ENTRIES", "c1").messages if message.code == 350]:
            self.assertEqual(0, admin.run("DELETEENTRY", entry).code)
        topic = admin.run("WRITE", "b" + board, "secret text", "title=secret").attributes["id"]
        self.assertEqual(0, admin.run("DELETEENTRY", topic, "tree=1").code)
        place = {"board": board, "name": "Plans"}
        self.assertEqual([("entry-deleted", {"user": "member", "user-nick": "member", **place})] * 2 +
                         [("entry-deleted", {"user": "member", "user-nick": "member"}),
                          ("entry-deleted", {"user": "admin", "user-nick": "admin", **place})], self.events(admin, "group=moderation"))
        self.assertNotIn("secret", repr(self.query(server, "SELECT * FROM events")))

    def test_boards(self):
        server = self.start()
        admin, reader = self.full(server), self.session(server)
        board = admin.run("CREATEBOARD", "Plans").attributes["id"]
        self.assertEqual(0, admin.run("EDITBOARD", board, "name=Ideas").code)
        expected = [("board-created", {"board": board, "name": "Plans"}), ("board-changed", {"board": board, "name": "Ideas"})]
        self.assertEqual(expected, self.events(admin))
        self.assertEqual(expected, self.events(reader))
        # Closed for everybody else, and then gone.
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual([(name, {}) for name in ("board-created", "board-changed", "board-changed")], self.events(reader))
        self.assertEqual([], self.events(reader, "search=plans"))
        self.assertEqual(1, len(self.events(admin, "search=plans")))
        self.assertEqual(0, admin.run("DELETEBOARD", board).code)
        self.assertEqual(("board-deleted", {"board": board, "name": "Ideas"}), self.events(admin)[-1])
        self.assertEqual(("board-deleted", {}), self.events(reader)[-1])

    def test_files(self):
        server = self.start({"client downloads": 0}, files={"files/readme.txt": b"x", "files/box/.wired/type": "3", "files/box/x": b"x"},
                            users=account_line(user_fields("home", "secret", files="home", **ALL_PRIVILEGES)) +
                                  rights_line(user_fields("guide", "secret", files="home"), "read-events=1"))
        os.makedirs(server.file("home"))
        admin, plain, home = self.full(server), self.login(server, "admin", "secret"), self.login(server, "home", "secret")
        for command in (("FOLDER", "/new"), ("COMMENT", "/new", "secret"), ("TYPE", "/new", 2), ("MOVE", "/new", "/box/new"),
                        ("DELETE", "/readme.txt"), ("DELETE", "/box/x")):
            self.assertEqual([], plain.codes(*command))
        home.upload("/up.bin", b"12345")
        transfer, _ = home.start_upload("/part.bin", bytes(100000))
        transfer.write(bytes(1000))
        transfer.close()
        wait_until(lambda: self.count(server) == 8)
        paths = [("folder-created", {"path": "/new"}), ("file-changed", {"path": "/new"}), ("file-changed", {"path": "/new"}),
                 ("file-moved", {"path": "/new", "to": "/box/new"}), ("file-deleted", {"path": "/readme.txt"}),
                 ("file-deleted", {"path": "/box/x"}), ("file-uploaded", {"path": "/home/up.bin", "size": "5", "complete": "1"}),
                 ("file-uploaded", {"path": "/home/part.bin", "size": "1000", "complete": "0"})]
        self.assertEqual(paths, self.events(admin, "group=files"))
        self.assertEqual({"home"}, {message.attributes["login"] for message in self.messages(admin, "login=home")})
        self.assertEqual([], home.codes("FOLDER", "/.hidden"))
        self.assertEqual([("folder-created", {})], self.events(admin, "group=files")[8:])
        paths.append(("folder-created", {}))
        # Without the privilege for drop boxes.
        paths[3] = ("file-moved", {"path": "/new"})
        paths[5] = ("file-deleted", {})
        reader = self.session(server)
        self.assertEqual(paths, self.events(reader))
        self.assertEqual([], self.events(reader, "search=box"))
        # In a folder of its own.
        guide = self.session(server, "guide")
        self.assertEqual([{}] * 6 + [{"path": "/up.bin", "size": "5", "complete": "1"}, {"path": "/part.bin", "size": "1000", "complete": "0"}, {}],
                         [attributes for _, attributes in self.events(guide)])
        self.assertEqual([], self.events(guide, "search=/home"))
        # What becomes a drop box, or hidden, later.
        self.assertEqual([], plain.codes("TYPE", "/home", 3))
        self.assertEqual([("file-changed", {"path": "/home"})], self.events(reader, "search=/home"))
        self.reload(server, ignore_expression="/^readme/")
        self.assertEqual([], self.events(admin, "search=/readme"))

    def test_files_that_do_not_exist(self):
        """Setting a comment or the type of one succeeds, but changes nothing."""
        server = self.start(files={"files/readme.txt": b"x"})
        admin = self.full(server)
        for name, code in (("missing", 0), ("x" * 200, 0), ("ä" * 60000, 520)):
            self.assertEqual([code, 0], [admin.run("COMMENT", "/" + name, "text").code, admin.run("TYPE", "/" + name, 1).code])
        self.assertEqual(0, admin.run("COMMENT", "/." * 60000 + "/" * 60000 + "readme.txt", "text").code)
        self.assertEqual([("file-changed", {"path": "/readme.txt"})], self.events(admin))

    def test_link_that_leads_nowhere(self):
        """It is a file with a comment of its own, also while its volume is not there."""
        server = self.start()
        os.symlink("missing", server.file("link"))
        admin = self.full(server)
        self.assertEqual([0, 0], [admin.run("COMMENT", "/link", "text").code, admin.run("COMMENT", "/missing", "text").code])
        self.assertEqual("text", admin.stat("/link")["comment"])
        self.assertEqual([("file-changed", {"path": "/link"})], self.events(admin))

    def test_details_of_what_is_hidden(self):
        """Who can't see the place or the board does not learn what was there either, or whose it was."""
        server = self.start(files={"files/box/.wired/type": "3"}, users=account_line(user_fields("member", "secret", upload=1)))
        admin, reader = self.full(server), self.session(server)
        self.login(server, "member", "secret").upload("/box/x.bin", b"12345")
        wait_until(lambda: self.count(server) == 1)
        board = admin.run("CREATEBOARD", "Plans").attributes["id"]
        topic = self.full(server, "member").run("WRITE", "b" + board, "x", "title=x").attributes["id"]
        self.assertEqual(0, admin.run("DELETEENTRY", topic).code)
        deleted = ("entry-deleted", {"user": "member", "user-nick": "member", "board": board, "name": "Plans"})
        self.assertEqual([("file-uploaded", {}), ("board-created", {"board": board, "name": "Plans"}), deleted], self.events(reader))
        self.assertEqual(["file-uploaded", "entry-deleted"], self.names(reader, "login=member"))
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual([("file-uploaded", {})] + [(name, {}) for name in ("board-created", "entry-deleted", "board-changed")],
                         self.events(reader))
        # Neither does a search tell it. Who has uploaded something is visible.
        self.assertEqual(["file-uploaded"], self.names(reader, "login=member"))
        self.assertEqual(["file-uploaded"], self.names(reader, "search=member"))
        self.assertEqual(["file-uploaded", "entry-deleted"], self.names(admin, "login=member"))
        self.assertEqual(deleted, self.events(admin)[2])

    def test_a_drop_box_that_was_opened(self):
        """What was in there at that time stays hidden."""
        server = self.start(files={"files/box/.wired/type": "3", "files/box/x": b"x", "files/box/y": b"x"})
        plain, reader = self.login(server, "admin", "secret"), self.session(server)
        self.assertEqual([], plain.codes("DELETE", "/box/x"))
        self.assertEqual([], plain.codes("TYPE", "/box", 1))
        self.assertEqual([], plain.codes("DELETE", "/box/y"))
        self.assertEqual([("file-deleted", {}), ("file-changed", {"path": "/box"}), ("file-deleted", {"path": "/box/y"})], self.events(reader))

    def test_settings(self):
        server = self.start({"name": "Old"})
        admin, reader = self.full(server), self.session(server)
        self.assertEqual(0, admin.run("SETSETTINGS", "name=New", "banner=" + base64.b64encode(PNG).decode()).code)
        self.assertEqual([("setting-changed", {"setting": "name", "old": "Old", "new": "New"}), ("setting-changed", {"setting": "banner"})],
                         self.events(admin))
        self.assertEqual([("setting-changed", {"setting": "name"}), ("setting-changed", {"setting": "banner"})], self.events(reader))
        self.assertEqual([], self.events(reader, "search=old"))
        self.assertEqual({"admin"}, {message.attributes["login"] for message in self.messages(admin)})

    def test_settings_changed_in_the_file(self):
        """Also those that no client can change, and without anybody who did it."""
        server = self.start({"ban time": 100})
        admin = self.full(server)
        self.reload(server, ban_time=200, port=server.settings["port"], show_dot_files="yes", description="x" * 3000)
        events = {message.attributes["setting"]: message.attributes for message in self.messages(admin)}
        self.assertEqual({"setting": "ban-time", "old": "100", "new": "200"}, events["ban-time"])
        self.assertEqual({"setting": "show-dot-files", "old": "0", "new": "1"}, events["show-dot-files"])
        self.assertEqual({"new": "x" * 1000, "shortened": "new"}, {name: events["description"][name] for name in ("new", "shortened")})
        self.assertEqual(3, len(events))
        # Whole characters, and a value of exactly this length is complete.
        for value, expected in (("ä" * 501, {"old": "x" * 1000, "new": "ä" * 500, "shortened": "old" + GS + "new"}),
                                ("a" + "ä" * 500, {"old": "ä" * 500, "new": "a" + "ä" * 499, "shortened": "old" + GS + "new"}),
                                ("y" * 1000, {"old": "a" + "ä" * 499, "new": "y" * 1000, "shortened": "old"}),
                                ("z", {"old": "y" * 1000, "new": "z"})):
            self.reload(server, description=value)
            self.assertEqual({"setting": "description", **expected}, self.messages(admin)[-1].attributes)
        self.assertNotIn("shortened", repr(self.messages(self.session(server))))

    def test_failed_logins(self):
        server = self.start()
        admin = self.full(server)
        for user, password in (("nobody", "x"), ("admin", "x"), ("my password", "x")):
            with server.connect() as connection:
                connection.hello()
                connection.send("NICK", "x")
                connection.send("USER", user)
                connection.request("PASS", client.password_hash(password), reply=510)
        (name, attributes), = self.events(admin)
        self.assertEqual("login-failed", name)
        self.assertTrue(time.time() - 60 < seconds(attributes.pop("last")) <= time.time() + 1)
        self.assertEqual({"user": "admin", "ip": ADDRESS, "count": "3"}, attributes)
        self.assertNotIn("my password", repr(self.query(server, "SELECT * FROM events")))
        self.assertEqual({"user", "count", "last"}, set(self.events(self.session(server))[0][1]))
        # After 10 minutes it is another one.
        self.query(server, "UPDATE events SET time = time - 601")
        with server.connect() as connection:
            connection.hello()
            connection.send("NICK", "x")
            connection.send("USER", "nobody")
            connection.request("PASS", client.password_hash("x"), reply=510)
        self.assertEqual(["3", "1"], [attributes["count"] for _, attributes in self.events(admin)])

    def test_registration(self):
        server = self.start({"new accounts": "invite", "new accounts group": "new"}, files={"groups": account_line(group_fields("new"))})
        admin = self.full(server)
        code = [message for message in admin.run("CREATECODE").messages if "code" in message.attributes][0]
        number = code.fields[0]
        with server.connect() as connection:
            connection.hello()
            self.assertTrue(connection.negotiate(client.EXTENSION))
            result = connection.run("REGISTER", "zoe", client.password_hash("x"), "code=" + code.attributes["code"])
            self.assertEqual(0, result.code)
        second = [message for message in admin.run("CREATECODE").messages if "code" in message.attributes][0].fields[0]
        self.assertEqual(0, admin.run("DELETECODE", second).code)
        self.assertEqual([("code-created", {"code": number}), ("user-registered", {"user": "zoe", "ip": ADDRESS, "code": number}),
                          ("code-created", {"code": second}), ("code-deleted", {"code": second})], self.events(admin))
        self.assertNotIn("login", self.messages(admin)[1].attributes)
        self.assertNotIn(code.attributes["code"], repr(self.query(server, "SELECT * FROM events")))

    def test_applications(self):
        server = self.start({"new accounts": "approval", "new accounts group": "new"}, files={"groups": account_line(group_fields("new"))})
        admin = self.full(server)
        for name, approve in (("ann", 1), ("bob", 0)):
            with server.connect() as connection:
                connection.hello()
                self.assertTrue(connection.negotiate(client.EXTENSION))
                self.assertEqual(0, connection.run("REGISTER", name, client.password_hash("x"), "text=secret").code)
            self.assertEqual(0, admin.run("DECIDE", name, approve).code)
        self.assertEqual([("application-approved", {"user": "ann"}), ("application-refused", {"user": "bob"})], self.events(admin))

    def test_nothing_else_is_recorded(self):
        server = self.start(files={"files/x": b"x"})
        admin, member = self.full(server), self.full(server, "reader")
        guest = self.login(server)
        self.login(server, "admin", "secret").download("/x")
        guest.codes("SAY", 1, "x")
        guest.codes("SEARCH", "x")
        guest.codes("LIST", "/")
        guest.close()
        admin.run("BROADCAST", "x")
        admin.run("TOPIC", 1, "x")
        self.assertEqual(0, member.run("PASSWORD", client.password_hash("secret"), client.password_hash("other")).code)
        admin.run("EVENTS")
        server.restart()
        self.assertEqual([], self.events(self.full(server)))

    def test_address_of_guests(self):
        """Whatever they do, as their account says nothing about them."""
        server = self.start(users=account_line(user_fields("visitor", create_folders=1)))
        self.assertEqual([], self.login(server, "visitor").codes("FOLDER", "/x"))
        self.assertEqual([], self.login(server, "admin", "secret").codes("FOLDER", "/y"))
        events = self.messages(self.full(server))
        self.assertEqual([("0", ADDRESS), ("1", None)], [(event.attributes["member"], event.attributes.get("ip")) for event in events])

    def test_right(self):
        users = (rights_line(user_fields("no", **ADMIN), "read-events=0") + account_line(user_fields("member", "secret")) +
                 rights_line(user_fields("visitor"), "read-events=1"))
        server = self.start(users=users)
        for name, password, code in (("no", "secret", 516), ("member", "secret", 516), ("visitor", "", 516), ("guest", "", 516),
                                     ("reader", "secret", 0), ("admin", "secret", 0)):
            with self.subTest(name):
                self.assertEqual(code, self.extended(server, name, password, extension=EVENTS_ONLY).run("EVENTS").code)

    def test_without_the_capability(self):
        server = self.start()
        for connection in (self.login(server, "admin", "secret"), self.extended(server, "admin", "secret", extension=client.TAGS_ONLY)):
            self.assertEqual([501], connection.codes("EVENTS"))

    def test_capability_needs_the_database(self):
        server = self.start({"database": "files"})
        connection = self.connect(server)
        connection.hello()
        connection.negotiate("x1 draft=1 events=1 monitor=1 settings=1")
        self.assertEqual({"monitor", "settings"}, {name for name in ("events", "monitor", "settings") if name in str(connection.extension)})


class ListTest(EventsTestCase):
    def test_pages(self):
        server = self.start()
        reader = self.session(server)
        self.add(server, 120, user="user%d")
        numbers = self.numbers(reader, "limit=200")
        self.assertEqual((120, sorted(numbers)), (len(numbers), numbers))
        for arguments, expected, more in (
                ((), numbers[-50:], "1"), (("limit=3",), numbers[-3:], "1"), (("limit=120",), numbers, "0"),
                (("after=0", "limit=3"), numbers[:3], "1"), (("after=%d" % numbers[116], "limit=3"), numbers[117:], "0"),
                (("after=%d" % numbers[-1],), [], "0"), (("before=%d" % numbers[3], "limit=3"), numbers[:3], "0"),
                (("before=%d" % numbers[3], "limit=2"), numbers[1:3], "1"),
                (("after=%d" % numbers[3], "before=%d" % numbers[7]), numbers[4:7], "0"),
                (("search=USER1", "limit=2"), numbers[118:], "1"), (("search=user1", "after=0", "limit=2"), [numbers[1], numbers[10]], "1"),
                (("search=user119",), numbers[119:], "0"), (("login=user7",), [numbers[7]], "0"), (("login=user",), [], "0")):
            with self.subTest(arguments):
                result = self.result(reader, *arguments)
                self.assertEqual((expected, more), ([int(message.fields[0]) for message in result.messages], result.attributes["more"]))

    def test_search_in_many(self):
        server = self.start()
        reader = self.session(server)
        self.query(server, "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n WHERE x < 3000) "
                           "INSERT INTO events (time, event, user) SELECT ?, 'user-created', 'a' || x FROM n", int(time.time()))
        self.add(server, 1, "user-created", user="Ärger")
        for arguments in (("search=a1500",), ("search=A1500", "after=0")):
            self.assertEqual([("user-created", {"user": "a1500"})], self.events(reader, *arguments))
        self.assertEqual([("user-created", {"user": "Ärger"})], self.events(reader, "search=äRG"))
        self.assertEqual([], self.events(reader, "search=%"))

    def test_malformed(self):
        server = self.start()
        reader = self.session(server)
        for argument in ("limit=0", "limit=201", "limit=x", "after=-1", "before=x", "group=x", "group=", "group='", "search=", "search=" + "x" * 201,
                         "search=a\nb"):
            with self.subTest(argument):
                self.assertEqual(542, reader.run("EVENTS", argument).code)
        self.assertEqual(0, reader.run("EVENTS", "login=' OR 1 --").code)
        self.assert_alive(server)

    def test_time(self):
        server = self.start()
        reader = self.session(server)
        self.add(server, 1, age=29 * DAY)
        self.add(server, 1, age=31 * DAY)
        self.assertEqual(str(30 * DAY), self.result(reader).attributes["kept"])
        self.reload(server, events_time="unlimited")
        self.assertEqual((2, None), (self.names(reader).count("news-cleared"), self.result(reader).attributes.get("kept")))
        self.reload(server, events_time="720")
        self.assertEqual(1, self.names(reader).count("news-cleared"))
        self.reload(server, events_time="0")
        self.assertEqual("0", self.result(reader).attributes["kept"])
        self.assertEqual([], self.events(reader))
        self.assertEqual([], self.login(server, "admin", "secret").codes("FOLDER", "/x"))
        self.assertEqual([], self.query(server, "SELECT * FROM events"))
        self.reload(server, events_time="nonsense")
        server.wait_log("events are not recorded")
        self.assertEqual("0", self.result(reader).attributes["kept"])
        # It is one of the settings that are only in the file.
        settings = {message.fields[0]: message for message in self.full(server).run("SETTINGS").messages}
        self.assertEqual({"default": "720", "fixed": "1"}, settings["events-time"].attributes)
        self.assertEqual("0", settings["events-time"].fields[1])

    def test_update_of_a_database_without_them(self):
        """As the version before has left it, with everything else."""
        server = self.start()
        self.assertEqual(0, self.full(server).run("SAY", 1, "before").code)
        server.stop()
        version, = self.query(server, "PRAGMA user_version")[0]
        for statement in ("DROP TABLE events", "DROP TABLE bans", "PRAGMA user_version = 8"):
            self.query(server, statement)
        server.start()
        admin = self.full(server)
        self.assertEqual([(version,)], self.query(server, "PRAGMA user_version"))
        self.assertEqual([], admin.codes("FOLDER", "/x"))
        self.assertEqual(["folder-created"], self.names(admin))
        self.assertEqual(0, admin.run("BANS").code)
        self.assertIn("before", repr(admin.run("ENTRIES", "c1").messages))
        self.assertEqual({"events_by_time", "events_by_sender", "events_from_outside"},
                         {name for name, in self.query(server, "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'events%'")})

    def test_survives_a_crash(self):
        server = self.start()
        self.assertEqual([], self.login(server, "admin", "secret").codes("FOLDER", "/x"))
        server.stop(9)
        server.start()
        self.assertEqual(["folder-created"], self.names(self.session(server)))

    def test_without_the_database(self):
        """What is done works as before."""
        server = self.start()
        reader, admin = self.session(server), self.login(server, "admin", "secret")
        self.query(server, "ALTER TABLE events RENAME TO moved")
        self.assertEqual([], admin.codes("FOLDER", "/x"))
        self.assertEqual([], admin.codes("FOLDER", "/y"))
        self.assertTrue(os.path.isdir(server.file("x")))
        self.assertEqual(500, reader.run("EVENTS").code)
        self.assert_alive(server)
        # The log says once that they are missing, and how many when it works again.
        self.query(server, "ALTER TABLE moved RENAME TO events")
        time.sleep(5.5)         # until the server opens the database again
        self.assertEqual([], admin.codes("FOLDER", "/z"))
        self.assertEqual([], admin.codes("FOLDER", "/last"))
        self.assertEqual(1, server.log().count("Could not record the event"), server.log_tail())
        self.assertEqual(1, server.log().count("Events are recorded again, 2 could not be"), server.log_tail())
        self.assertEqual(["/z", "/last"], [attributes["path"] for _, attributes in self.events(reader)])


class RoomTest(EventsTestCase):
    MEMBERS, OUTSIDE = 40000, 10000

    def fill(self, server, count, member, sender="'sender ' || x", event="'user-created'"):
        self.query(server, "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n WHERE x < ?) "
                           "INSERT INTO events (time, event, sender, member) SELECT ?, %s, %s, ? FROM n" % (event, sender),
                   count, int(time.time()), member)

    def counts(self, server):
        """Of members, from outside, and without anybody who did it."""
        return self.query(server, "SELECT SUM(member IS 1), SUM(member IS 0), SUM(member IS NULL) FROM events")[0]

    def fail_to_log_in(self, server):
        with server.connect() as connection:
            connection.hello()
            connection.send("NICK", "x")
            connection.send("USER", "nobody")
            connection.request("PASS", client.password_hash("x"), reply=510)

    def test_nobody_outside_can_push_out_what_members_did(self):
        server = self.start(users=account_line(user_fields("visitor", create_folders=1)))
        self.fill(server, self.MEMBERS - 1, 1)
        self.add(server, 1)
        self.fill(server, self.OUTSIDE, 0)
        self.assertEqual((self.MEMBERS - 1, self.OUTSIDE, 1), self.counts(server))
        for cause in (lambda: self.fail_to_log_in(server), lambda: self.login(server, "visitor").codes("FOLDER", "/x")):
            cause()
            self.assertEqual((self.MEMBERS - 1, self.OUTSIDE, 1), self.counts(server))
        self.assertEqual([(self.MEMBERS + 3,)], self.query(server, "SELECT MIN(number) FROM events WHERE member = 0"))
        # The other way round neither.
        self.assertEqual([], self.login(server, "admin", "secret").codes("FOLDER", "/y"))
        self.assertEqual((self.MEMBERS - 1, self.OUTSIDE, 1), self.counts(server))
        self.assertEqual([(2,)], self.query(server, "SELECT MIN(number) FROM events"))

    def test_share_of_a_sender(self):
        """A tenth. What there is most of goes first."""
        for member, name, share in ((1, "admin", self.MEMBERS // 10), (0, "visitor", self.OUTSIDE // 10)):
            with self.subTest(name):
                server = self.start(users=account_line(user_fields("visitor", create_folders=1)))
                sender = "'%s'" % (server.identities()["admin"] if member else ADDRESS)
                self.fill(server, 3, member, sender, "'file-deleted'")
                self.fill(server, share - 3, member, sender, "'folder-created'")
                self.fill(server, 5, member)
                self.assertEqual([], self.login(server, name, "secret" if member else "").codes("FOLDER", "/x"))
                self.assertEqual([("file-deleted", 3), ("folder-created", share - 3), ("user-created", 5)],
                                 self.query(server, "SELECT event, COUNT(*) FROM events GROUP BY event ORDER BY event"))
                self.assertEqual([(5,)], self.query(server, "SELECT MIN(number) FROM events WHERE event = 'folder-created'"))
