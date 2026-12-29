"""Wired 1.2: profiles of members, and who has logged in."""

import base64
import datetime
import os
import time

import client
import system
from harness import account_line, group_fields, user_fields, wait_until
from test_boards import GS, RS, BoardsTestCase
from test_history import DATE
from test_rights import rights_line

IMAGE_SIZE = 49152
PNG, JPEG = b"\x89PNG\r\n\x1a\n", b"\xff\xd8\xff\xe0"
WITHOUT_STYLE = client.EXTENSION.replace(" style=1", "")
HOUR = 3600


def image(data=PNG, size=100):
    return base64.b64encode(data.ljust(size, b"\1")).decode()


def links(*items):
    return "links=" + GS.join(RS.join(item) for item in items)


def seconds(date):
    return datetime.datetime.fromisoformat(date.replace("Z", "+00:00")).timestamp()


class ProfilesTestCase(BoardsTestCase):
    def start_server_with(self, users="", **options):
        return self.start_boards(users=users, anna=dict(password="secret"), **options)

    def profile(self, connection, login, code=0):
        result = connection.run("PROFILE", login)
        self.assertEqual(code, result.code)
        messages = [message for message in result.messages if message.code == 371]
        self.assertEqual([[login]] if code == 0 else [], [message.fields for message in messages])
        return messages[0].attributes if messages else None

    def set(self, connection, *attributes, code=0):
        self.assertEqual(code, connection.run("SETPROFILE", *attributes).code, [attribute[:80] for attribute in attributes])

    def connects(self, connection, *attributes, code=0):
        """The nicks and logins, with the latest first."""
        result = connection.run("CONNECTS", *attributes)
        self.assertEqual(code, result.code)
        messages = [message for message in result.messages if message.code == 370]
        for message in messages:
            self.assertRegex(message.fields[0], DATE)
            self.assertEqual({"member": "0" if message.fields[2] == "guest" else "1"}, message.attributes)
        times = [seconds(message.fields[0]) for message in messages]
        self.assertEqual(sorted(times, reverse=True), times)
        return [tuple(message.fields[1:]) for message in messages]

    def connects_of(self, connection, *attributes):
        """The same with accounts other than "guest" that belong to nobody."""
        return [tuple(message.fields[1:]) for message in connection.run("CONNECTS", *attributes).messages if message.code == 370]

    def leave(self, server, connection):
        """Until the server has noticed it."""
        connection.close()
        with self.login(server) as other:
            wait_until(lambda: connection.uid not in other.users())

    def first_message(self, server, name="guest", password="", extension=client.EXTENSION):
        """The 201 of a new session."""
        connection = self.connect(server)
        connection.hello()
        connection.negotiate(extension)
        connection.send("NICK", name)
        connection.send("USER", name)
        connection.send("PASS", client.password_hash(password))
        return connection.wait_for(201)


class ProfilesTest(ProfilesTestCase):
    def test_change(self):
        server = self.start_server_with()
        member, anna, guest = self.member(server), self.member(server, "anna"), self.extended(server)
        self.assertEqual({"hidden": "0"}, self.profile(member, "member"))
        self.assertEqual({}, self.profile(anna, "member"))
        address = links(("Home", "https://example.org/a"), ("Server", "wired://example.org"))
        self.set(member, "text=Hello\nyou", "style=bold:0,5", "image=" + image(), address)
        expected = {"text": "Hello\nyou", "style": "bold:0,5", "image": image(), "links": address[6:]}
        for connection in (anna, guest):
            self.assertEqual(expected, self.profile(connection, "member"))
        self.assertEqual({**expected, "hidden": "0"}, self.profile(member, "member"))
        del expected["style"]
        self.assertEqual(expected, self.profile(self.extended(server, extension=WITHOUT_STYLE), "member"))
        self.set(member)
        self.set(member, "later=1", "image=" + image(JPEG))
        self.assertEqual({**expected, "style": "bold:0,5", "image": image(JPEG)}, self.profile(guest, "member"), "what is missing stays")
        self.set(member, "text=new", "image=")
        self.assertEqual({"text": "new", "links": address[6:]}, self.profile(guest, "member"))
        self.set(member, "text=", "style=", "links=")
        self.assertEqual({}, self.profile(guest, "member"))
        self.set(member, "text=kept")
        server.restart()
        self.assertEqual("kept", self.profile(self.extended(server), "member")["text"])

    def test_values(self):
        server = self.start_server_with()
        member = self.member(server)
        self.set(member, "text=before", "image=" + image())
        before = self.profile(member, "member")
        link = ("Name", "https://example.org")
        for value in ("style=bold:0,1", "style=", "text=" + "x" * 8193, "text=a\x07", "text=a\rb", ("text=ab", "style=bold:0,3"), ("text=", "style=bold:0,1"),
                      "image=x", "image=" + image(b"GIF89a"), "image=" + image()[:-1], "image=" + image() + "\n", "image= " + image()[1:],
                      "image=" + image(size=IMAGE_SIZE + 1), "image=" + base64.b64encode(PNG).decode(), "image=" + image().replace("A", "=", 1),
                      links(*[link] * 6), links(("Name",)), links(("", link[1])), links(("x" * 201, link[1])), links(("Name", "ftp://example.org")),
                      links(("Name", "https://user@example.org")), links(("Name", "")), links(link + ("x",)), links(link) + GS, links(("a\nb", link[1])),
                      "hidden=2", "hidden="):
            values = (value,) if isinstance(value, str) else value
            self.set(member, *values, *([] if values[0].startswith("links") else [links(link)]), code=542)
        self.assertEqual(before, self.profile(self.member(server), "member"), "none of it was changed")

    def test_largest_values(self):
        server = self.start_server_with()
        member = self.member(server)
        self.assertEqual(str(IMAGE_SIZE), member.parameters["image-size"])
        for data in (image(JPEG, IMAGE_SIZE), image(PNG, IMAGE_SIZE - 1), image(PNG, IMAGE_SIZE - 2), image(PNG, 12)):
            values = {"text": "x" * 8192, "image": data, "links": GS.join([RS.join(("x" * 200, "https://example.org/" + "a" * 2028))] * 5)}
            self.set(member, *("%s=%s" % item for item in values.items()))
            self.assertEqual({**values, "hidden": "0"}, self.profile(member, "member"))

    def test_who_can(self):
        server = self.start_server_with(users=rights_line(user_fields("mute", "secret"), "edit-profile=0") +
                                        rights_line(user_fields("simple", "secret"), "style-text=0") + account_line(user_fields("open")))
        mute, simple, guest, nobody = (self.member(server, "mute"), self.member(server, "simple"), self.extended(server),
                                       self.extended(server, "open"))
        for attribute in ("text=a", "text=", "style=bold:0,1", "image=" + image(), "links="):
            self.set(mute, attribute, "hidden=1", code=516)
            self.assertEqual({"hidden": "0"}, self.profile(mute, "mute"))
        self.set(mute, "hidden=1")
        self.assertEqual({"hidden": "1"}, self.profile(mute, "mute"))
        self.assertEqual({}, self.profile(guest, "mute"), "nobody else is told")
        self.set(simple, "text=ab", "style=bold:0,1", code=516)
        self.set(simple, "text=ab")
        for connection in (guest, nobody):
            self.set(connection, "hidden=1", code=516)
            for login in ("guest", "open", "unknown", ""):
                self.profile(connection, login, code=540)
        other = self.extended(server, "simple", "secret", extension=client.TAGS_ONLY)
        self.assertEqual([501] * 3, [other.run(*command).code for command in (("PROFILE", "simple"), ("SETPROFILE",), ("CONNECTS",))])
        self.assertEqual(503, guest.run("PROFILE").code)

    def test_since(self):
        """Only of accounts that are created while the server knows about them."""
        server = self.start_server_with()
        admin = self.extended(server, "admin", "secret")
        self.assertEqual([], self.login(server, "admin", "secret").codes("CREATEUSER", *user_fields("new", "secret")))
        self.assertAlmostEqual(time.time(), seconds(self.profile(admin, "new")["since"]), delta=60)
        self.assertNotIn("since", self.profile(admin, "member"))
        server.restart()
        admin = self.extended(server, "admin", "secret")
        self.assertIn("since", self.profile(admin, "new"))
        self.assertNotIn("since", self.profile(admin, "member"))

    def test_seen(self):
        server = self.start_server_with(users=rights_line(user_fields("curious", "secret"), "read-connects=0"))
        anna, curious, guest = self.member(server, "anna"), self.member(server, "curious"), self.extended(server)
        self.assertNotIn("seen", self.profile(anna, "member"), "never there")
        first, second = self.member(server), self.plain(server, "member", "secret")
        self.leave(server, first)
        self.assertNotIn("seen", self.profile(anna, "member"), "still connected")
        self.leave(server, second)
        self.assertAlmostEqual(time.time(), seconds(self.profile(anna, "member")["seen"]), delta=60)
        for connection in (curious, guest):
            self.assertNotIn("seen", self.profile(connection, "member"))
        member = self.member(server)
        self.set(member, "hidden=1")
        self.leave(server, member)
        self.assertNotIn("seen", self.profile(anna, "member"), "hidden")
        server.stop()
        server.start()
        self.assertIn("seen", self.profile(self.member(server), "anna"), "the end of the server is that of all sessions")

    def test_deleted_account(self):
        server = self.start_server_with()
        admin, member = self.extended(server, "admin", "secret"), self.member(server)
        self.set(member, "text=text")
        self.assertEqual(0, admin.run("DELETEUSER", "member").code)
        self.profile(admin, "member", code=540)
        self.assertNotIn("member", [login for _, login in self.connects(admin)])
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("member", "secret")).code)
        self.assertEqual({"since"}, set(self.profile(admin, "member")))
        self.assertNotIn("last", self.first_message(server, "member", "secret").attributes)

    def test_last(self):
        server = self.start_server_with()
        self.assertEqual({}, self.first_message(server, "member", "secret").attributes)
        self.query(server, "UPDATE accounts SET login = 86400 WHERE name = 'member'")
        self.assertEqual({}, self.first_message(server, "member", "secret", extension=client.TAGS_ONLY).attributes)
        self.query(server, "UPDATE accounts SET login = 86400")
        self.assertEqual({"last": 86400}, {key: seconds(value) for key, value in
                                          self.first_message(server, "member", "secret").attributes.items()})
        last = self.first_message(server, "member", "secret").attributes["last"]
        self.assertAlmostEqual(time.time(), seconds(last), delta=60)
        self.assertEqual({}, self.first_message(server).attributes, "guests")

    def test_without_the_store(self):
        server = self.start_server_with()
        member = self.member(server)
        system.move_database(server.path("database"), server.path("moved"))
        self.set(member, "text=text", code=500)
        self.profile(member, "member", code=500)
        self.connects(member, code=500)
        self.assertNotIn("image-size", self.member(server).parameters)


class ConnectsTest(ProfilesTestCase):
    def test_list(self):
        server = self.start_server_with()
        guest = self.extended(server, nick="Visitor")
        self.plain(server, nick="Old")
        self.member(server, nick="First").close()
        member = self.member(server, nick="Second")
        self.assertEqual([("Second", "member"), ("Old", "guest"), ("Visitor", "guest")], self.connects(member))
        self.assertEqual([("Second", "member")], self.connects(member, "limit=1"))
        for limit in (0, 201, "", "x"):
            self.connects(member, "limit=%s" % limit, code=542)
        self.assertEqual(3, len(self.connects(member, "limit=200")))
        self.connects(guest, code=516)
        server.restart()
        self.assertEqual(3, len(self.connects(self.member(server, nick="Second"))))

    def test_no_addresses(self):
        server = self.start_server_with(config={"show addresses": "yes"})
        admin = self.extended(server, "admin", "secret")
        raw = admin.run("CONNECTS").messages
        self.assertNotIn("127.0.0.1", str(raw))
        self.assertNotIn("127.0.0.1", str(self.query(server, "SELECT * FROM connects")))

    def test_hidden(self):
        server = self.start_server_with()
        member, anna = self.member(server), self.member(server, "anna")
        self.assertIn(("member", "member"), self.connects(anna))
        self.set(member, "hidden=1")
        self.plain(server, "member", "secret")
        for connection in (anna, member, self.extended(server, "admin", "secret")):
            self.assertNotIn("member", [login for _, login in self.connects(connection)])
        self.set(member, "hidden=0")
        self.assertNotIn("member", [login for _, login in self.connects(anna)], "what was hidden stays so")
        self.member(server)
        self.assertIn(("member", "member"), self.connects(anna))

    def test_right_to_hide(self):
        """Nobody sees when somebody with "hide-activity" was here, also from before, and nobody is told that it is so."""
        hide = "hide-activity=1"
        server = self.start_server_with(
            users=account_line(user_fields("grouped", "secret", "quiet")) + rights_line(user_fields("shown", "secret", "open"), hide) +
            account_line(user_fields("visitors")),
            groups=rights_line(group_fields("quiet"), hide) + account_line(group_fields("open")))
        admin, anna = self.extended(server, "admin", "secret"), self.member(server, "anna")
        with self.member(server, nick="Before"), self.plain(server, "visitors", nick="Before"):
            self.assertEqual({"Before"}, {nick for nick, login in self.connects_of(admin) if login in ("member", "visitors")})
        names = ("member", "visitors", "grouped", "shown")
        for name in names[:2]:
            fields = user_fields(name, "secret" if name == "member" else "")
            self.assertEqual(0, admin.run("EDITUSER", *fields, "rights=" + hide).code)
        sessions = [self.extended(server, name, "" if name == "visitors" else "secret") for name in names]
        for connection in (admin, anna, sessions[0]):
            self.assertEqual({"shown"}, {login for _, login in self.connects_of(connection)} & set(names))
        # They take no place of others.
        self.assertEqual(["shown", "anna"], [login for _, login in self.connects_of(admin, "limit=2")])
        self.assertEqual({"shown", "admin", "anna"}, {login for login, in self.query(server, "SELECT login FROM connects")} - {"member", "visitors"})
        # All see them while they are online.
        self.assertLessEqual(set(names), {user["login"] for user in anna.users().values()})
        # The own switch is another thing, and only tells about itself.
        profile = self.profile(sessions[0], "member")
        self.assertEqual("0", profile["hidden"])
        self.set(sessions[0], "hidden=0")
        self.assertIn("hide-activity", sessions[0].run("PRIVILEGES").messages[-1].attributes["effective"].split())
        for session in sessions:
            self.leave(server, session)
        for name, seen in (("member", False), ("grouped", False), ("shown", True)):
            for connection in (admin, anna):
                self.assertEqual(seen, "seen" in self.profile(connection, name), name)
        self.assertNotIn("hidden", self.profile(admin, "member"))
        self.assertIn("last", self.first_message(server, "member", "secret").attributes, "only for oneself")
        # What was not recorded stays unknown.
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("member", "secret"), "rights=hide-activity=").code)
        self.assertEqual(["Before"], [nick for nick, login in self.connects_of(admin) if login == "member"])
        with self.member(server, nick="After") as member:
            self.assertEqual("After", next(nick for nick, login in self.connects_of(admin) if login == "member"))
            # Either of the two hides.
            self.set(member, "hidden=1")
        self.assertNotIn("member", [login for _, login in self.connects_of(admin)])

    def test_right_to_hide_is_taken_away(self):
        server = self.start_server_with(users=rights_line(user_fields("shy", "secret"), "hide-activity=1"))
        admin = self.extended(server, "admin", "secret")
        self.leave(server, self.member(server, "shy"))
        for changes, seen in (("", False), ("hide-activity=0", True), ("hide-activity=1", False), ("hide-activity=", True)):
            self.assertEqual(0, admin.run("EDITUSER", *user_fields("shy", "secret"), "rights=" + changes).code)
            self.assertEqual(seen, "seen" in self.profile(admin, "shy"), changes)
        self.assertNotIn("shy", [login for _, login in self.connects(admin)])

    def test_accounts_can_not_be_read(self):
        """Then it is not known who is hidden."""
        server = self.start_server_with(users=account_line(user_fields("grouped", "secret", "quiet")),
                                        groups=rights_line(group_fields("quiet"), "hide-activity=1"))
        member = self.member(server)
        for name in ("anna", "grouped"):
            self.leave(server, self.member(server, name))
        self.assertEqual([True, False], ["seen" in self.profile(member, name) for name in ("anna", "grouped")])
        os.rename(server.path("groups"), server.path("saved"))
        os.mkdir(server.path("groups"))
        self.connects(member, code=500)
        self.assertEqual([False, False], ["seen" in self.profile(member, name) for name in ("anna", "grouped")])

    def test_setting(self):
        """In hours. What is older is deleted, also when the setting changes."""
        for value, expected in ((None, {1, 700}), ("720", {1, 700}), ("24", {1}), ("0", set()), ("unlimited", {1, 700, 800, 100000}),
                                ("many", set()), ("-1", set())):
            with self.subTest(value):
                server = self.start_server_with()
                anna = self.member(server, "anna")
                self.query(server, "DELETE FROM connects")
                now = int(time.time())
                for hours in (1, 700, 800, 100000):
                    self.query(server, "INSERT INTO connects (time, nick, login, member) VALUES (?, ?, 'member', 1)", now - hours * HOUR, str(hours))
                self.reload(server, **({} if value is None else {"connects_time": value}))
                self.assertEqual(expected, {int(nick) for nick, _ in self.connects(anna)})
                self.assertEqual(len(expected), self.query(server, "SELECT COUNT(*) FROM connects")[0][0])
                self.member(server)
                self.assertEqual(bool(expected), ("member", "member") in self.connects(anna))
                self.assertEqual(value in ("many", "-1"), "connects time" in server.log())

    def test_nothing_is_seen_if_it_is_off(self):
        server = self.start_server_with(config={"connects time": 0})
        anna, member = self.member(server, "anna"), self.member(server)
        self.leave(server, member)
        self.assertNotIn("seen", self.profile(anna, "member"))

    def test_rate(self):
        server = self.start_server_with()
        member = self.member(server)
        entry = self.say(member, "text")
        commands = ("CONNECTS",), ("PROFILE", "member"), ("REACTIONS", entry)
        codes = [member.run(*commands[number % 3]).code for number in range(63)]
        self.assertEqual([0] * 60 + [541] * 3, codes)
