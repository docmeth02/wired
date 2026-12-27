"""Wired 1.2: registration, invitation codes, the own password and pages for the sysop (RFC 4, section 10)."""

import datetime
import fcntl
import itertools
import os
import random
import re
import signal
import sqlite3
import threading
import time
import unittest

import client
from harness import PRIVILEGES, account_line, group_fields, user_fields, wait_until
from test_extensions import ExtensionsTestCase
from test_identities import IdentityTestCase
from test_rights import MANAGER, rights_line

ACCOUNT = "x1 draft=1 account=1 rights=1 page=1"
NEWS = {"password": "secret", "post_news": 1}
CODE = re.compile(r"[A-Z2-7]{16}$")
SECRET, OTHER = client.password_hash("secret"), client.password_hash("other")
DAY = 86400


def slow_trigger(table, condition="1"):
    """SQL that lets the server take its time for deleting a row."""
    return ("CREATE TRIGGER slow BEFORE DELETE ON %s WHEN %s BEGIN SELECT (WITH RECURSIVE n (value) AS "
            "(SELECT 1 UNION ALL SELECT value + 1 FROM n WHERE value < 3000000) SELECT MAX(value) FROM n); END" % (table, condition))


class JoiningTestCase(ExtensionsTestCase, IdentityTestCase):
    def start(self, mode="invite", group="new", users="", groups="", config=None, **options):
        """With the group "new", an account "inviter" that has all that it gives, and "manager"."""
        config = dict(config or {})
        config.update({name: value for name, value in (("new accounts", mode), ("new accounts group", group)) if value is not None})
        return self.start_server(config, files={
            "users": self._default_users() + account_line(user_fields("manager", **MANAGER)) +
            rights_line(user_fields("inviter", **NEWS), "invite=1") + account_line(user_fields("member", "secret")) + users,
            "groups": account_line(group_fields("new", post_news=1)) + groups}, **options)

    def start_with_folder(self):
        server = self.start(start=False)
        os.mkdir(server.path("accounts"))
        os.rename(server.path("users"), server.path("accounts/users"))
        server.settings["users"] = "accounts/users"
        server.write_config()
        server.start()
        return server

    def member(self, server, name="member", password="secret", extension=ACCOUNT):
        return self.extended(server, name, password, extension=extension)

    def visitor(self, server, extension=ACCOUNT, source=None):
        """Has said hello, but not logged in."""
        connection = self.connect(server, **({"source": source} if source else {}))
        connection.hello()
        self.assertTrue(connection.negotiate(extension))
        return connection

    def register(self, server, login, code=None, password=SECRET, connection=None):
        connection = connection or self.visitor(server)
        return connection.run("REGISTER", login, password, *([] if code is None else ["code=" + code]))

    def code(self, connection, *attributes):
        """Creates one; returns the code and its number."""
        result = connection.run("CREATECODE", *attributes)
        self.assertEqual(0, result.code)
        message = result.messages[-1]
        self.assertEqual(630, message.code)
        return message.attributes["code"], message.fields[0]

    def codes(self, connection):
        result = connection.run("CODES")
        self.assertEqual(0, result.code)
        return {message.fields[0]: message for message in result.messages if message.code == 630}

    def forget_limits(self, server):
        """They are only kept in memory."""
        server.restart()

    def group(self, server, name):
        return self.line(server, name).split(":")[2]


class RegistrationTest(JoiningTestCase):
    def test_parameter(self):
        for mode, group, expected in ((None, None, "off"), ("open", None, "off"), ("open", "", "off"), ("open", "missing", "off"),
                                      (None, "new", "invite"), ("invite", "new", "invite"), ("open", "new", "open"),
                                      ("off", "new", "off"), ("Open", "new", "off"), ("approval", "new", "invite")):
            with self.subTest(mode=mode, group=group):
                server = self.start(mode, group)
                visitor = self.visitor(server)
                self.assertEqual(expected, visitor.parameters["register"])
                expected_code = {"off": 544, "invite": 543, "open": 0}[expected]
                self.assertEqual(expected_code, self.register(server, "zoe", connection=visitor).code)
                self.assertNotIn("register", self.visitor(server, "x1 draft=1 rights=1").parameters)
                self.assertEqual(expected == "open", "zoe" in server.identities())
                server.stop()

    def test_parameter_changes(self):
        server = self.start("open")
        visitor, admin = self.visitor(server), self.login(server, "admin")
        plain = self.login(server, "member", "secret")
        for change, expected in (
                (lambda: admin.exchange("DELETEGROUP", "new"), "off"),
                (lambda: admin.exchange("CREATEGROUP", *group_fields("new")), "open"),
                (lambda: self.reload(server, new_accounts="invite"), "invite"),
                (lambda: self.reload(server, new_accounts_group="other"), "off")):
            change()
            self.assertIn("register=" + expected, visitor.wait_for(210).fields[1])
        self.assertEqual([], [message for message in plain.sync() if message.code == 210])

    def test_open(self):
        server = self.start("open")
        visitor = self.visitor(server)
        self.assertEqual((0, {}), self.register(server, "Zoe", connection=visitor)[:2])
        # The new account is like one that an administrator creates.
        line = self.line(server, "Zoe")
        self.assertRegex(line, r"^Zoe:\$pbkdf2-sha256\$i=600000\$[^:]*:new:(0:){22}0::id=[0-9a-f]{32}$")
        self.assertEqual(server.identities(), self.known(server))
        visitor.send("NICK", "Zoe")
        visitor.send("USER", "Zoe")
        visitor.send("PASS", SECRET)
        visitor.wait_for(201)
        self.assertEqual([322], [code for code in visitor.codes("POST", "text") if code < 500])
        self.assertEqual({}, {key: value for key, value in self.member(server, "manager").run("READUSER", "Zoe").messages[-1]
                              .attributes.items() if key == "inviter"})

    def test_with_a_code(self):
        for mode in ("invite", "open"):
            with self.subTest(mode):
                server = self.start(mode)
                inviter = self.member(server, "inviter")
                code, number = self.code(inviter)
                self.assertRegex(code, CODE)
                self.assertEqual({number}, set(self.codes(inviter)))
                self.assertEqual(0, self.register(server, "zoe", code.lower()).code)
                self.assertEqual({}, self.codes(inviter))
                self.assertEqual(543, self.register(server, "ben", code).code)
                message = self.member(server, "manager").run("READUSER", "zoe").messages[-1]
                self.assertEqual("inviter", message.attributes["inviter"])
                self.assertNotIn("inviter", self.member(server, "manager").run("READUSER", "member").messages[-1].attributes)
                self.member(server, "zoe")
                # Nobody finds the codes anywhere on the server.
                for name in ("wired.log", "database", "database-wal", "users"):
                    path = server.log_path if name == "wired.log" else server.path(name)
                    if os.path.exists(path):
                        with open(path, "rb") as file:
                            content = file.read()
                        self.assertNotIn(code.encode(), content.upper())
                server.stop()

    def test_wrong_codes(self):
        """They count like wrong passwords. The connection stays, and learns how long it has to wait."""
        server = self.start()
        code, _ = self.code(self.member(server, "inviter"))
        visitor = self.visitor(server)
        for wrong in ("", "x", "A" * 16, code[:-1], code + "A"):
            self.assertEqual((543, {}), self.register(server, "zoe", wrong, connection=visitor)[:2])
        for _ in range(2):
            result = self.register(server, "zoe", code, connection=visitor)
            self.assertEqual(541, result.code)
            self.assertIn(int(result.attributes["retry"]), range(1, 6))
        with self.assertRaises(client.ProtocolError):
            self.login(server, "member", "secret")
        time.sleep(int(result.attributes["retry"]))
        self.assertEqual(0, self.register(server, "zoe", code, connection=visitor).code)

    def test_missing_code_is_no_failure(self):
        server = self.start()
        visitor = self.visitor(server)
        code, _ = self.code(self.member(server, "inviter"))
        self.assertEqual({543}, {self.register(server, "zoe", connection=visitor).code for _ in range(6)})
        self.login(server, "member", "secret")
        self.assertEqual(0, self.register(server, "zoe", code, connection=visitor).code)

    def test_logins(self):
        server = self.start("open", users=account_line(user_fields("Émile")) + account_line(user_fields("Ada")))
        cases = [(542, login) for login in ("", "a b", "a:b", "a\tb", "é", "a/b", "#a", "a" * 33, "a\\", "a@b")]
        cases += [(514, login) for login in ("ada", "ADA", "guest", "Guest", "ADMIN", "member", "MEMBER")]
        cases += [(0, login) for login in ("a.b_c-9", "a" * 32, ".")]
        for code, login in cases:
            with self.subTest(login):
                self.assertEqual(code, self.register(server, login).code)
                self.forget_limits(server)
        for password in ("", "da39a3ee5e6b4b0d3255bfef95601890afd80709", "DA39A3EE5E6B4B0D3255BFEF95601890AFD80709", "secret", "*" * 40,
                         SECRET[:-1], SECRET + "0", "g" * 40):
            with self.subTest(password):
                self.assertEqual(542, self.register(server, "zoe", password=password).code)
        self.assertNotIn("zoe", server.identities())

    def test_login_of_a_deleted_account(self):
        """While something is left that was written with it."""
        server = self.start("open")
        member = self.extended(server, "member", "secret")
        member.run("SAY", 1, "text")
        admin = self.extended(server, "admin", "secret")
        self.assertEqual(0, admin.run("DELETEUSER", "member").code)
        self.assertEqual(514, self.register(server, "Member").code)
        self.query(server, "DELETE FROM entries")
        self.assertEqual(0, self.register(server, "Member").code)

    def test_only_before_the_login(self):
        server = self.start("open")
        self.assertEqual(516, self.member(server).run("REGISTER", "zoe", SECRET).code)
        visitor = self.visitor(server)
        visitor.send("USER", "guest")
        self.assertEqual(516, self.register(server, "zoe", connection=visitor).code)
        for connection in (self.visitor(server, client.TAGS_ONLY), self.member(server, extension=client.TAGS_ONLY)):
            for command in (("REGISTER", "zoe", SECRET), ("CODES",), ("CREATECODE",), ("DELETECODE", 1), ("PASSWORD", SECRET, OTHER),
                            ("PAGE", "text"), ("PAGES",), ("DELETEPAGE", 1)):
                self.assertEqual(501, connection.run(*command).code)
        visitor = self.visitor(server)
        visitor.send("REGISTER", "zoe", SECRET)
        self.assertEqual(503, visitor.wait_for(503).code)
        for command in (("CODES",), ("CREATECODE",), ("PASSWORD", SECRET, OTHER), ("PAGE", "text"), ("PAGES",)):
            self.assertEqual(516, visitor.run(*command).code)
        self.assertNotIn("zoe", server.identities())

    def test_limit_of_an_address(self):
        server = self.start("open")
        visitor = self.visitor(server)
        for number in range(3):
            self.assertEqual(0, self.register(server, "zoe%d" % number, connection=visitor).code)
        result = self.register(server, "zoe3", connection=visitor)
        self.assertEqual(541, result.code)
        self.assertIn(int(result.attributes["retry"]), range(3000, 3601))
        self.assertNotIn("zoe3", server.identities())

    def test_time_for_the_login_starts_again(self):
        server = self.start("open", config={"login timeout": "4"})
        visitor = self.visitor(server)
        time.sleep(2.5)
        self.assertEqual(0, self.register(server, "zoe", connection=visitor).code)
        time.sleep(2.5)
        visitor.send("USER", "zoe")
        visitor.send("PASS", SECRET)
        visitor.wait_for(201)

    def test_same_login_at_the_same_time(self):
        server = self.start("open")
        for number in range(5):
            visitors = [self.visitor(server) for _ in range(3)]
            tags = [visitor.send_tagged("REGISTER", "%s%d" % (login, number), SECRET) for visitor, login in zip(visitors, ("zoe", "Zoe", "ZOE"))]
            self.assertEqual([0, 514, 514], sorted(visitor.result(tag).code for visitor, tag in zip(visitors, tags)))
            self.forget_limits(server)

    def test_same_code_at_the_same_time(self):
        server = self.start()
        for number in range(5):
            code, _ = self.code(self.member(server, "inviter"))
            visitors = [self.visitor(server) for _ in range(3)]
            tags = [visitor.send_tagged("REGISTER", "zoe%d-%d" % (number, index), SECRET, "code=" + code)
                    for index, visitor in enumerate(visitors)]
            self.assertEqual([0, 543, 543], sorted(visitor.result(tag).code for visitor, tag in zip(visitors, tags)))
            self.assertEqual(number + 1, len([name for name in server.identities() if name.startswith("zoe")]))
            self.forget_limits(server)

    def test_logins_go_on(self):
        """Registrations never occupy both places in which passwords are checked."""
        server = self.start("open")
        member = self.member(server)
        visitors = [self.visitor(server) for _ in range(3)]
        tags = [visitor.send_tagged("REGISTER", "zoe%d" % number, SECRET) for number, visitor in enumerate(visitors)]
        password = member.send_tagged("PASSWORD", SECRET, OTHER)
        self.login(server, "inviter", "secret")
        self.assertEqual([0] * 4, [member.result(password).code] + [visitor.result(tag).code for visitor, tag in zip(visitors, tags)])

    def test_without_the_database(self):
        server = self.start("open")
        visitor, member, admin = self.visitor(server), self.member(server), self.member(server, "admin")
        os.rename(server.path("database"), server.path("moved"))
        self.assertEqual(500, self.register(server, "zoe", connection=visitor).code)
        for command in (("CODES",), ("CREATECODE",), ("DELETECODE", 1)):
            self.assertEqual(500, admin.run(*command).code)
        self.assertEqual(0, member.run("PASSWORD", SECRET, OTHER).code)
        self.login(server, "member", "other")
        new = self.connect(server)
        new.hello()
        new.negotiate(ACCOUNT)
        self.assertEqual("x1 draft=1 rights=1", new.extension)


class CrashTest(JoiningTestCase):
    """The account exists and the code is used, or neither is the case, wherever the server ends."""

    def kill(self, server):
        server.process.kill()
        server.process.wait()

    def reservations(self, server):
        return self.query(server, "SELECT account FROM codes WHERE account IS NOT NULL")

    def assert_settled(self, server, login, code, path="accounts/users"):
        """Returns whether the account exists."""
        exists = login in server.identities(path)
        with self.member(server, "inviter") as inviter:
            self.assertEqual(not exists, bool(self.codes(inviter)))
        self.assertEqual([], self.reservations(server))
        if exists:
            with self.member(server, "manager") as manager:
                self.assertEqual("inviter", manager.run("READUSER", login).messages[-1].attributes["inviter"])
        self.assertEqual(543 if exists else 0, self.register(server, login + "x", code).code)
        return exists

    def test_after_the_reservation(self):
        server = self.start_with_folder()
        code, _ = self.code(self.member(server, "inviter"))
        with open(server.path("other"), "w"):
            pass
        folder = os.open(server.path("accounts"), os.O_RDONLY)
        try:
            fcntl.flock(folder, fcntl.LOCK_EX)
            self.visitor(server).send_tagged("REGISTER", "zoe", SECRET, "code=" + code)
            wait_until(lambda: self.reservations(server))
            self.kill(server)
        finally:
            os.close(folder)
        self.assertEqual(1, len(self.reservations(server)))
        server.start()
        self.assertFalse(self.assert_settled(server, "zoe", code))

    def test_after_the_account(self):
        """Another program locks the database, so the code can't be marked as used."""
        server = self.start_with_folder()
        code, _ = self.code(self.member(server, "inviter"))
        folder = os.open(server.path("accounts"), os.O_RDONLY)
        other_program = sqlite3.connect(server.path("database"), isolation_level=None)
        self.addCleanup(other_program.close)
        try:
            fcntl.flock(folder, fcntl.LOCK_EX)
            visitor = self.visitor(server)
            tag = visitor.send_tagged("REGISTER", "zoe", SECRET, "code=" + code)
            wait_until(lambda: self.reservations(server))
            other_program.execute("BEGIN IMMEDIATE")
        finally:
            os.close(folder)
        self.assertEqual(0, visitor.result(tag).code)
        self.assertIn("zoe", server.identities("accounts/users"))
        self.kill(server)
        other_program.execute("ROLLBACK")
        self.assertEqual(1, len(self.reservations(server)))
        server.start()
        self.assertTrue(self.assert_settled(server, "zoe", code))

    def test_folder_can_not_be_locked(self):
        """Without a crash, the code is valid again at once."""
        server = self.start_with_folder()
        code, _ = self.code(self.member(server, "inviter"))
        folder = os.open(server.path("accounts"), os.O_RDONLY)
        try:
            fcntl.flock(folder, fcntl.LOCK_EX)
            self.assertEqual(500, self.register(server, "zoe", code).code)
        finally:
            os.close(folder)
        self.assertFalse(self.assert_settled(server, "zoe", code))

    def test_account_is_gone_before_the_code_is_settled(self):
        """The account existed, so the code is used."""
        server = self.start()
        code, number = self.code(self.member(server, "inviter"))
        self.assertEqual(0, self.register(server, "zoe", code).code)
        identity = server.identities()["zoe"]
        server.stop()
        self.query(server, "INSERT INTO codes (number, hash, creator, created, expires, note, account) SELECT ?, 'x', inviter, 1, 1 << 40, "
                           "'', identity FROM accounts WHERE identity = ?", number, identity)
        self.edit(server, "users", lambda text: text.replace(self.line(server, "zoe") + "\n", ""))
        server.start()
        self.assertEqual([], self.query(server, "SELECT * FROM codes"))

    def test_at_any_time(self):
        server = self.start_with_folder()
        existing = []
        for number in range(12):
            code, _ = self.code(self.member(server, "inviter"))
            self.visitor(server).send_tagged("REGISTER", "zoe%d" % number, SECRET, "code=" + code)
            time.sleep(random.random() * 0.4)
            self.kill(server)
            server.start()
            existing.append(self.assert_settled(server, "zoe%d" % number, code))
            self.forget_limits(server)
        server.check()


class RaceTest(JoiningTestCase):
    def test_everything_changes(self):
        """Reloads, a group that comes and goes, and inviters that are deleted, while others register. An address can only
        create a few accounts, so there are several servers."""
        for number in range(6):
            with self.subTest(number):
                self.race()

    def race(self):
        server = self.start(users="".join(rights_line(user_fields("inviter%d" % number, **NEWS), "invite=1") for number in range(2)),
                            groups=account_line(group_fields("strong", post_news=1, kick_users=1)))
        groups = itertools.cycle(("new", "new", "strong"))
        end = time.monotonic() + 1.5
        problems, created, used = [], [], set()
        admin, editor = self.login(server, "admin"), self.login(server, "admin")

        def run(action):
            try:
                while time.monotonic() < end:
                    action()
            except Exception as error:
                problems.append(repr(error))

        def reload():
            server.settings["new accounts group"] = next(groups)
            server.write_config()
            server.send_signal(signal.SIGHUP)
            time.sleep(0.05)

        def change_group():
            for command in (("DELETEGROUP", "new"), ("CREATEGROUP", *group_fields("new", post_news=1))):
                problems.extend(code for code in admin.codes(*command) if 500 <= code < 600)
                time.sleep(0.05)

        def change_inviter():
            for command in (("DELETEUSER", "inviter1"), ("CREATEUSER", *user_fields("inviter1", **NEWS))):
                problems.extend(code for code in editor.codes(*command) if 500 <= code < 600)
                time.sleep(0.1)

        def register(source):
            number = len(created)
            created.append(number)
            with self.visitor(server, source=source) as visitor, self.member(server, "inviter0") as inviter:
                result = inviter.run("CREATECODE")
                if result.code in (516, 544):
                    return
                code = next(message for message in result.messages if message.code == 630).attributes["code"]      # others can come between
                login = "zoe%d" % number
                answer = visitor.run("REGISTER", login, SECRET, "code=" + code).code
                if answer == 0:
                    used.add(login)
                elif answer not in (541, 543, 544):
                    problems.append(answer)

        actions = [reload, change_group, change_inviter, lambda: register("127.0.0.1"), lambda: register("127.0.0.1")]
        threads = [threading.Thread(target=run, args=[action]) for action in actions]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual([], problems)
        self.assertNotRegex(server.read("users"), "zoe[0-9]+:[^:]*:strong")
        self.assertEqual(used, {name for name in server.identities() if name.startswith("zoe")})
        self.assertEqual(used, {name for name, in self.query(server, "SELECT name FROM accounts WHERE inviter IS NOT NULL")})
        self.assertEqual([], self.query(server, "SELECT * FROM codes WHERE account IS NOT NULL"))
        self.assertEqual(server.identities(), self.known(server))
        self.assert_alive(server)
        server.stop()

    def test_with_old_clients(self):
        """An administrator with an old client manages those who have joined, and never receives anything new."""
        server = self.start()
        old, admin = self.plain(server, "admin", "secret"), self.member(server, "admin")
        self.assertEqual(0, self.register(server, "zoe", self.code(admin)[0]).code)
        zoe = self.member(server, "zoe")
        received = []

        def manage(*command):
            received.extend(old.exchange(*command))
            self.assertLess(max((message.code for message in received), default=0), 500)

        self.assertEqual(0, zoe.run("PAGE", "Help").code)
        self.assertEqual("new", old.request("READUSER", "zoe", reply=600).fields[2])
        manage("EDITUSER", *user_fields("zoe", "secret", kick_users=1))
        rights = zoe.wait_for(602)
        self.assertIn("answer-pages", rights.attributes["effective"].split())
        self.assertEqual("1", rights.fields[PRIVILEGES.index("kick_users")])
        self.assertEqual(0, zoe.run("PASSWORD", SECRET, OTHER).code)
        manage("CREATEGROUP", *group_fields("quiet"))
        manage("EDITUSER", *user_fields("zoe", "other", "quiet"))
        self.assertNotIn("answer-pages", zoe.wait_for(602).attributes["effective"].split())
        self.assertEqual("admin", next(
            message for message in admin.run("READUSER", "zoe").messages if message.code == 600).attributes["inviter"])
        received.extend(old.sync())
        self.assertLessEqual({message.code for message in received}, {200, 302, 303, 304, 305})
        self.assertEqual([2], [len(message.fields) for message in received if message.code == 305])
        manage("DELETEUSER", "zoe")
        self.assertEqual(513, admin.run("READUSER", "zoe").code)



class CodesTest(JoiningTestCase):
    def test_list_and_delete(self):
        server = self.start(users=rights_line(user_fields("other", **NEWS), "invite=1"))
        inviter, other, manager = (self.member(server, name) for name in ("inviter", "other", "manager"))
        (code, first), (_, second) = self.code(inviter, "note=For Zoé"), self.code(other)
        self.assertEqual([{first}, {second}, {first, second}], [set(self.codes(connection)) for connection in (inviter, other, manager)])
        message = self.codes(manager)[first]
        self.assertEqual(("inviter", {"note": "For Zoé"}), (message.fields[1], message.attributes))
        created, expires = (datetime.datetime.fromisoformat(field) for field in message.fields[2:4])
        self.assertEqual(7 * DAY, (expires - created).total_seconds())
        self.assertLess(abs(created.timestamp() - time.time()), 60)
        for connection, number, result in ((inviter, second, 540), (inviter, 99, 540), (inviter, "x", 503), (inviter, first, 0),
                                           (inviter, first, 540), (manager, second, 0)):
            self.assertEqual(result, connection.run("DELETECODE", number).code)
        self.assertEqual({}, self.codes(manager))
        self.assertEqual(543, self.register(server, "zoe", code).code)
        member = self.member(server)
        for command in (("CODES",), ("CREATECODE",), ("DELETECODE", 1)):
            self.assertEqual(516, member.run(*command).code)

    def test_expiry(self):
        server = self.start()
        inviter = self.member(server, "inviter")
        now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
        for seconds, code in ((-1, 542), (366 * DAY, 542), (364 * DAY, 0), (3, 0)):
            with self.subTest(seconds):
                self.assertEqual(code, inviter.run("CREATECODE", "expires=" + (now + datetime.timedelta(seconds=seconds)).isoformat()).code)
        for expires in ("", "x", "2099-01-01", "2099-01-01T00:00:00", "9" * 30):
            self.assertEqual(542, inviter.run("CREATECODE", "expires=" + expires).code)
        self.assertEqual(2, len(self.codes(inviter)))
        code, _ = self.code(inviter, "expires=" + (datetime.datetime.now().astimezone() + datetime.timedelta(seconds=2.9)).isoformat(
            timespec="seconds"))
        time.sleep(4)
        self.assertEqual(1, len(self.codes(inviter)))
        self.assertEqual(543, self.register(server, "zoe", code).code)
        server.restart()
        self.assertEqual([(1,)], self.query(server, "SELECT COUNT(*) FROM codes"))

    def test_note(self):
        server = self.start()
        inviter = self.member(server, "inviter")
        for note, code in (("a" * 200, 0), ("a" * 201, 542), ("a\nb", 542), ("a\x1db", 542)):
            self.assertEqual(code, inviter.run("CREATECODE", "note=" + note).code)

    def test_many(self):
        """An administrator can invite a whole club at once."""
        server = self.start()
        manager = self.member(server, "manager")
        admin = self.member(server, "admin")
        codes = [self.code(admin)[0] for _ in range(100)]
        self.assertEqual(100, len(set(codes)))
        result = admin.run("CREATECODE")
        self.assertEqual(541, result.code)
        self.assertGreater(int(result.attributes["retry"]), 80000)
        self.forget_limits(server)
        admin, manager = self.member(server, "admin"), self.member(server, "manager")
        self.assertEqual((541, {}), admin.run("CREATECODE")[:2])
        admin.run("DELETECODE", next(iter(self.codes(admin))))
        self.assertEqual(0, admin.run("CREATECODE").code)
        self.assertEqual(516, manager.run("CREATECODE").code)       # without "post news", which the group gives

    def test_off(self):
        server = self.start("off")
        self.assertEqual(544, self.member(server, "inviter").run("CREATECODE").code)
        self.reload(server, new_accounts="invite")
        inviter = self.member(server, "inviter")
        code, number = self.code(inviter)
        self.reload(server, new_accounts="off")
        self.assertIn("register=off", inviter.wait_for(210).fields[1])
        self.assertEqual(544, self.register(server, "zoe", code).code)
        self.assertEqual({number}, set(self.codes(inviter)))
        self.assertEqual(0, inviter.run("DELETECODE", number).code)

    def test_group_that_gives_more(self):
        """Nobody can invite others to what the own account does not have, not even later."""
        server = self.start(groups=rights_line(group_fields("moderators"), "moderate=1") +
                            account_line(group_fields("kickers", kick_users=1)) +
                            rights_line(group_fields("folder", post_news=1), files="/folder"),
                            users=rights_line(user_fields("limited", **NEWS), "invite=1", files="/folder"))
        inviter, limited, admin = self.member(server, "inviter"), self.member(server, "limited"), self.member(server, "admin")
        code, number = self.code(inviter)
        self.assertEqual(516, limited.run("CREATECODE").code)       # the new account would have all files
        for group in ("moderators", "kickers"):
            self.reload(server, new_accounts_group=group)
            admin.wait_for(602)
            self.assertEqual(516, inviter.run("CREATECODE").code)
            self.assertEqual(543, self.register(server, "zoe", code).code)
            self.assertNotIn(number, self.codes(admin))
            self.assertEqual(0, admin.run("CREATECODE").code)
        self.reload(server, new_accounts_group="folder")
        admin.wait_for(602)
        self.assertEqual((0, 0), (inviter.run("CREATECODE").code, limited.run("CREATECODE").code))
        self.assertIn(number, self.codes(admin))
        self.assertEqual(0, self.register(server, "zoe", code).code)

    def test_creator_loses_the_right(self):
        server = self.start()
        inviter, admin = self.member(server, "inviter"), self.member(server, "admin")
        code, _ = self.code(inviter)
        fields = user_fields("inviter", **NEWS)
        for change, valid in (("rights=invite=0", False), ("rights=invite=1", True)):
            self.assertEqual(0, admin.run("EDITUSER", *fields, change).code)
            self.assertEqual(valid, bool(self.codes(admin)))
            if not valid:
                self.assertEqual(543, self.register(server, "zoe", code).code)
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("inviter", "secret")).code)
        self.assertEqual(543, self.register(server, "zoe", code).code)
        self.assertEqual(0, admin.run("EDITUSER", *fields).code)
        self.assertEqual(0, admin.run("DELETEUSER", "inviter").code)
        self.assertEqual([], self.query(server, "SELECT * FROM codes"))
        self.assertEqual(543, self.register(server, "zoe", code).code)

    def test_creator_is_deleted_during_the_registration(self):
        server = self.start_server({"new accounts group": "new", "users": "accounts/users"}, start=False, files={
            "users": self._default_users() + rights_line(user_fields("inviter", **NEWS), "invite=1"),
            "groups": account_line(group_fields("new"))})
        os.mkdir(server.path("accounts"))
        os.rename(server.path("users"), server.path("accounts/users"))
        server.start()
        code, _ = self.code(self.member(server, "inviter"))
        watcher = self.login(server, "admin")
        folder = os.open(server.path("accounts"), os.O_RDONLY)
        try:
            fcntl.flock(folder, fcntl.LOCK_EX)
            self.edit(server, "accounts/users", lambda text: text.replace("invite=1", "invite=0"))
            visitor = self.visitor(server)
            self.reload(server)
            time.sleep(2.5)
            os.rename(server.path("accounts/users"), server.path("accounts/new"))
            server.write("accounts/users", server.read("accounts/new").replace("invite=0", "invite=1"))
            tag = visitor.send_tagged("REGISTER", "zoe", SECRET, "code=" + code)
            time.sleep(1)
            os.rename(server.path("accounts/new"), server.path("accounts/users"))
            watcher.wait_for(602)
        finally:
            os.close(folder)
        self.assertEqual(543, visitor.result(tag).code)
        self.assertNotIn("zoe", server.identities("accounts/users"))

    def test_wrong_codes_while_another_registration_waits(self):
        """What is sent at the same time does not get around the limit for wrong ones."""
        server = self.start_with_folder()
        inviter = self.member(server, "inviter")
        codes = [self.code(inviter)[0] for _ in range(2)]
        visitors = [self.visitor(server) for _ in codes]
        folder = os.open(server.path("accounts"), os.O_RDONLY)
        try:
            fcntl.flock(folder, fcntl.LOCK_EX)
            tags = []
            for visitor, name, code in zip(visitors, ("zoe", "yves"), codes):
                tags.append(visitor.send_tagged("REGISTER", name, SECRET, "code=" + code))
                time.sleep(0.5)
            guesser = self.visitor(server)
            self.assertEqual([543] * 5, [self.register(server, "xaver", "wrong%d" % number, connection=guesser).code for number in range(5)])
        finally:
            os.close(folder)
        self.assertEqual([0, 541], [visitor.result(tag).code for visitor, tag in zip(visitors, tags)])
        self.assertEqual(1, len(self.codes(inviter)))
        self.assertNotIn("yves", server.identities("accounts/users"))

    def test_account_is_deleted_meanwhile(self):
        """A session that has ended deletes no codes of others."""
        server = self.start(users=rights_line(user_fields("helper", **NEWS), "approve-accounts=1 invite=1"))
        admin, helper = self.member(server, "admin"), self.member(server, "helper")
        self.code(self.member(server, "inviter"))
        (number, creator), = self.query(server, "SELECT number, creator FROM codes")
        self.code(helper)
        self.query(server, slow_trigger("codes", "OLD.creator != '%s'" % creator))
        tag = admin.send_tagged("DELETEUSER", "helper")
        time.sleep(0.3)
        helper.send_tagged("DELETECODE", number)
        self.assertEqual(0, admin.result(tag).code)
        helper.wait_closed()
        self.assertEqual([(number,)], self.query(server, "SELECT number FROM codes"))

    def test_guests_share_their_codes(self):
        server = self.start(groups=account_line(group_fields("guests")), group="guests",
                            users=rights_line(user_fields("shared"), "invite=1 read-history=1 start-topics=1 write-replies=1 read-connects=1 send-pictures=1"))
        first, second = self.member(server, "shared", ""), self.member(server, "shared", "")
        _, number = self.code(first)
        self.assertEqual({number}, set(self.codes(second)))
        self.assertEqual(0, second.run("DELETECODE", number).code)


class PasswordTest(JoiningTestCase):
    def test_change(self):
        server = self.start(users=rights_line(user_fields("full", "secret", files="/x", post_news=1), "invite=1 later=1", "/x"))
        connection, other = self.member(server, "full"), self.login(server, "full", "secret")
        before = self.line(server, "full")
        self.assertEqual((0, {}), connection.run("PASSWORD", SECRET, OTHER)[:2])
        after = self.line(server, "full")
        self.assertEqual(before.split(":")[2:], after.split(":")[2:])
        self.assertRegex(after, r"^full:\$pbkdf2-sha256\$")
        connection.sync()
        other.sync()
        self.login(server, "full", "other")
        with self.assertRaises(client.ProtocolError):
            self.login(server, "full", "secret")
        self.assertNotIn(OTHER, server.log())

    def test_wrong_old_password(self):
        server = self.start()
        member = self.member(server)
        before = self.line(server, "member")
        for _ in range(5):
            self.assertEqual(510, member.run("PASSWORD", OTHER, OTHER).code)
        result = member.run("PASSWORD", SECRET, OTHER)
        self.assertEqual(541, result.code)
        self.assertIn(int(result.attributes["retry"]), range(1, 6))
        self.assertEqual(before, self.line(server, "member"))
        member.sync()
        time.sleep(int(result.attributes["retry"]))
        self.assertEqual(0, member.run("PASSWORD", SECRET, OTHER).code)

    def test_who_can(self):
        server = self.start(users=rights_line(user_fields("denied", "secret"), "change-password=0") +
                            rights_line(user_fields("shared"), "change-password=1"))
        for name, password in (("denied", "secret"), ("shared", "")):
            self.assertEqual(516, self.member(server, name, password).run("PASSWORD", client.password_hash(password), OTHER).code)
        member = self.member(server)
        for new in ("", "other", client.password_hash(""), "da39a3ee5e6b4b0d3255bfef95601890afd80709", "*" * 40):
            self.assertEqual(542, member.run("PASSWORD", SECRET, new).code)

    def test_limit(self):
        server = self.start()
        first, second = self.member(server), self.member(server)
        for old, new in ((SECRET, OTHER), (OTHER, SECRET), (SECRET, OTHER)):
            self.assertEqual(0, first.run("PASSWORD", old, new).code)
        result = second.run("PASSWORD", OTHER, SECRET)
        self.assertEqual(541, result.code)
        self.assertIn(int(result.attributes["retry"]), range(3000, 3601))
        self.assertEqual(0, self.member(server, "manager").run("PASSWORD", SECRET, OTHER).code)

    def test_changes_at_the_same_time(self):
        """An administrator sets another password while the old one is checked: that one wins, or both follow each other."""
        server = self.start()
        admin = self.member(server, "admin")
        for number in range(8):
            admin.run("EDITUSER", *user_fields("member", "secret"))
            member = self.member(server)
            tag = member.send_tagged("PASSWORD", SECRET, OTHER)
            time.sleep(random.random() * 0.3)
            self.assertEqual(0, admin.run("EDITUSER", *user_fields("member", "third")).code)
            self.assertIn(member.result(tag).code, (0, 510))
            member.close()
            self.member(server, password="third").close()
            self.forget_limits(server)
            admin = self.member(server, "admin")

    def test_deleted_at_the_same_time(self):
        server = self.start()
        admin = self.login(server, "admin")
        for number in range(8):
            member = self.member(server)
            member.send_tagged("PASSWORD", SECRET, OTHER)
            time.sleep(random.random() * 0.3)
            self.assertEqual([], admin.codes("DELETEUSER", "member"))
            self.assertEqual([], admin.codes("CREATEUSER", *user_fields("member", "secret")))
            member.wait_closed()
            self.member(server).close()     # the new account has its own password


class PagesTest(JoiningTestCase):
    def start(self, **options):
        return super().start(users=account_line(user_fields("sysop", "secret", kick_users=1)) +
                             account_line(user_fields("second", "secret", ban_users=1)) +
                             rights_line(user_fields("denied", "secret"), "page-sysop=0"), **options)

    def pages(self, connection):
        result = connection.run("PAGES")
        self.assertEqual(0, result.code)
        return {message.fields[0]: message for message in result.messages if message.code == 380}

    def test_delivery(self):
        server = self.start()
        member, sysop = self.member(server), self.member(server, "sysop", extension=client.EXTENSION)
        plain, manager = self.plain(server, "second", "secret"), self.member(server, "manager")
        self.assertEqual((0, {"stored": "1", "active": "1"}), member.run("PAGE", "Help\nme")[:2])
        message = sysop.wait_for(305)
        self.assertEqual(([str(member.uid), "Help\nme"], {"time", "page", "id"}), (message.fields, set(message.attributes)))
        self.assertEqual("1", message.attributes["page"])
        self.assertEqual([str(member.uid), "Help\nme"], plain.wait_for(305).fields)
        self.assertEqual([], [message for message in member.sync() + manager.sync() if message.code == 305])
        # The same page, also for somebody who comes later.
        for connection in (sysop, self.member(server, "second")):
            (number, page), = self.pages(connection).items()
            self.assertEqual((message.attributes["id"], message.attributes["time"], ["member", "member", "Help\nme"]),
                             (number, page.fields[1], page.fields[2:]))
        self.assertEqual(0, sysop.run("DELETEPAGE", number).code)
        self.assertEqual({}, self.pages(sysop))
        # A private message is none.
        member.run("MSG", sysop.uid, "text")
        self.assertFalse({"page", "id"} & set(sysop.wait_for(305).attributes))

    def test_stored(self):
        server = self.start()
        member, guest = self.member(server), self.extended(server, extension=ACCOUNT)
        self.assertEqual((0, {"stored": "1", "active": "0"}), member.run("PAGE", "one")[:2])
        self.assertEqual({"stored": "1", "active": "0"}, guest.run("PAGE", "two").attributes)
        server.restart()
        sysop, second = self.member(server, "sysop"), self.member(server, "second")
        pages = self.pages(sysop)
        self.assertEqual([(["member", "member", "one"], {"member": "1"}), (["guest", "guest", "two"], {"member": "0"})],
                         [(page.fields[2:], page.attributes) for page in pages.values()])
        self.assertLess(abs(datetime.datetime.fromisoformat(next(iter(pages.values())).fields[1]).timestamp() - time.time()), 60)
        first = next(iter(pages))
        self.assertEqual([0, 540, 540, 503], [connection.run("DELETEPAGE", number).code for connection, number in (
            (sysop, first), (second, first), (sysop, 99), (sysop, "x"))])
        self.assertEqual(1, len(self.pages(second)))
        for command in (("PAGES",), ("DELETEPAGE", 1)):
            self.assertEqual(516, self.member(server).run(*command).code)

    def test_sender_who_answers_pages(self):
        """Nobody else is there."""
        server = self.start()
        sysop = self.member(server, "sysop")
        self.assertEqual({"stored": "1", "active": "0"}, sysop.run("PAGE", "text").attributes)
        self.assertEqual([], [message for message in sysop.sync() if message.code == 305])
        self.assertEqual(1, len(self.pages(sysop)))

    def test_idle(self):
        server = self.start(config={"idle time": "1"})
        sysop = self.member(server, "sysop")
        member = self.member(server)
        sysop_is_idle = lambda: member.users()[sysop.uid]["idle"] == "1"
        wait_until(sysop_is_idle, timeout=75)        # the server looks once a minute
        self.assertEqual({"stored": "1", "active": "0"}, member.run("PAGE", "text").attributes)
        first = sysop.wait_for(305).attributes["id"]
        second = self.member(server, "second")
        self.assertEqual({"stored": "1", "active": "1"}, member.run("PAGE", "text").attributes)
        self.assertEqual({first, second.wait_for(305).attributes["id"]}, set(self.pages(second)))

    def test_session_ends_meanwhile(self):
        """Nothing is deleted any more by a session after its end, although its command has begun before."""
        server = self.start()
        admin, sysop, second = (self.member(server, name) for name in ("admin", "sysop", "second"))
        self.fill(server, "'x'", 2)
        first, last = self.pages(sysop)
        self.query(server, slow_trigger("pages"))
        slow = second.send_tagged("DELETEPAGE", first)
        time.sleep(0.2)
        sysop.send_tagged("DELETEPAGE", last)
        time.sleep(0.2)
        self.assertEqual(0, admin.run("KICK", sysop.uid, "").code)
        pages = self.query(server, "SELECT number FROM pages WHERE number = ?", last)
        self.assertEqual(0, second.result(slow).code)
        sysop.wait_closed()
        time.sleep(1)
        self.assertEqual(pages, self.query(server, "SELECT number FROM pages WHERE number = ?", last))

    def test_withdrawn_right(self):
        server = self.start()
        admin, sysop = self.member(server, "admin"), self.member(server, "sysop")
        self.fill(server, "'x'", 1)
        number, = self.pages(sysop)
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("sysop", "secret")).code)
        self.assertEqual((516, 516), (sysop.run("PAGES").code, sysop.run("DELETEPAGE", number).code))

    def test_expiration(self):
        """After 90 days, which the server looks for at the start and once a minute."""
        server = self.start()
        for text in ("old", "new"):
            self.assertEqual(0, self.member(server).run("PAGE", text).code)
        self.query(server, "UPDATE pages SET time = time - 90 * 86400 WHERE text = 'old'")
        self.query(server, "UPDATE pages SET time = time - 90 * 86400 + 600 WHERE text = 'new'")
        server.restart()
        self.assertEqual(["new"], [page.fields[4] for page in self.pages(self.member(server, "sysop")).values()])

    def test_refused(self):
        server = self.start()
        self.assertEqual(516, self.member(server, "denied").run("PAGE", "text").code)
        member = self.member(server)
        for text in ("", "\n\n", "a" * 1001, "a\x01b"):
            self.assertEqual(542, member.run("PAGE", text).code)
        self.assertEqual(0, member.run("PAGE", "a" * 1000).code)

    def fill(self, server, sender, count):
        self.query(server, "INSERT INTO pages (time, sender, nick, login, text, member) SELECT %d, %s, 'x', 'x', 'x', 1 "
                           "FROM (WITH RECURSIVE n (value) AS (SELECT 1 UNION ALL SELECT value + 1 FROM n WHERE value < %d) SELECT value FROM n)"
                   % (time.time(), sender, count))

    def test_limits(self):
        server = self.start()
        member = self.member(server)
        self.assertEqual(0, member.run("PAGE", "text").code)
        self.fill(server, "(SELECT sender FROM pages WHERE number = 1)", 8)
        self.assertEqual(0, member.run("PAGE", "text").code)
        self.assertEqual((541, {}), member.run("PAGE", "text")[:2])         # ten are stored
        result = member.run("PAGE", "text")
        self.assertEqual(541, result.code)
        self.assertIn(int(result.attributes["retry"]), range(3000, 3601))
        # Somebody gets it at least.
        self.forget_limits(server)
        member, sysop = self.member(server), self.member(server, "sysop")
        self.assertEqual((0, {"stored": "0", "active": "1"}), member.run("PAGE", "text")[:2])
        self.assertNotIn("id", sysop.wait_for(305).attributes)
        self.fill(server, "'x' || value", 189)
        self.assertEqual({"stored": "1", "active": "1"}, self.member(server, "manager").run("PAGE", "text").attributes)
        sysop.close()
        self.assertEqual(541, self.member(server, "manager").run("PAGE", "text").code)
        self.assertEqual(200, len(self.pages(self.member(server, "sysop"))))
        self.assertIn("Could not store a page from manager/manager/", server.log())

    def test_without_the_database(self):
        server = self.start()
        member, sysop = self.member(server), self.member(server, "sysop")
        os.rename(server.path("database"), server.path("moved"))
        self.assertEqual({"stored": "0", "active": "1"}, member.run("PAGE", "text").attributes)
        self.assertNotIn("id", sysop.wait_for(305).attributes)
        self.assertEqual((500, 500), (sysop.run("PAGES").code, sysop.run("DELETEPAGE", 1).code))
        self.assertEqual(500, sysop.run("PAGE", "text").code)


if __name__ == "__main__":
    unittest.main()
