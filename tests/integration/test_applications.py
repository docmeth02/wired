"""Wired 1.2: applications for an account (RFC 4, section 10.3)."""

import os
import signal
import sys
import time
import unittest

import system
from harness import STOP_TIMEOUT, account_line, user_fields, wait_until
from test_joining import DAY, OTHER, SECRET, JoiningTestCase
from test_profiles import seconds
from test_rights import rights_line

ACCOUNT = "x1 draft=1 account=2 rights=1"
FIRST_VERSION = "x1 draft=1 account=1 rights=1"
TEXT = "I'm Zoe,\nwe have met \N{WAVING HAND SIGN}"


class ApplicationsTestCase(JoiningTestCase):
    def start(self, mode="approval", **options):
        """With "approver", who has no other right or privilege."""
        users = rights_line(user_fields("approver", "secret"), "approve-accounts=1") + options.pop("users", "")
        return super().start(mode, users=users, **options)

    def visitor(self, server, extension=ACCOUNT, source=None):
        return super().visitor(server, extension, source)

    def member(self, server, name="member", password="secret", extension=ACCOUNT):
        return super().member(server, name, password, extension)

    def apply(self, server, login, text=None, connection=None):
        connection = connection or self.visitor(server)
        return connection.run("REGISTER", login, SECRET, *([] if text is None else ["text=" + text]))

    def applications(self, connection):
        result = connection.run("APPLICATIONS")
        self.assertEqual(0, result.code)
        return [message for message in result.messages if message.code == 640]

    def fill(self, server):
        """Stores as many applications as the server accepts."""
        self.query(server, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100) INSERT INTO applications "
                           "(login, password, text, ip, client, time) SELECT 'u' || i, '', '', '10.0.0.' || i, i, strftime('%s') - i FROM n")

    def log_in(self, server, login, password=SECRET, extension=ACCOUNT):
        """Returns the number of the answer."""
        visitor = self.visitor(server, extension)
        visitor.send("USER", login)
        return visitor.run("PASS", password).code


class ApplicationsTest(ApplicationsTestCase):
    def test_approval(self):
        server = self.start()
        approver, visitor = self.member(server, "approver"), self.visitor(server)
        self.assertEqual("approval", visitor.parameters["register"])
        self.assertEqual((0, {"waiting": "1"}), self.apply(server, "Zoe", TEXT, visitor)[:2])
        new = approver.wait_for(641)
        self.assertEqual(["Zoe", TEXT], [new.fields[0], new.fields[2]])
        self.assertAlmostEqual(time.time(), seconds(new.fields[1]), delta=60)
        self.assertEqual({}, new.attributes, "no address without the privilege")
        self.assertEqual([(new.fields, {})], [(message.fields, message.attributes) for message in self.applications(approver)])
        self.assertNotIn("Zoe", server.identities())
        # the same connection is told that it has to wait
        visitor.send("USER", "Zoe")
        self.assertEqual(545, visitor.run("PASS", SECRET).code)
        self.assertEqual(510, visitor.run("PASS", OTHER).code)
        self.assertEqual(0, approver.run("DECIDE", "Zoe", 1).code)
        self.assertEqual([], self.applications(approver))
        self.assertRegex(self.line(server, "Zoe"), r"^Zoe:\$pbkdf2-sha256\$i=600000\$[^:]*:new:(0:){22}0::id=[0-9a-f]{32}$")
        self.assertEqual(server.identities(), self.known(server))
        self.assertEqual(0, visitor.run("PASS", SECRET).code)
        self.assertEqual(540, approver.run("DECIDE", "Zoe", 1).code)

    def test_refusal(self):
        server = self.start()
        approver = self.member(server, "approver")
        self.assertEqual(0, self.apply(server, "zoe").code)
        self.assertEqual("", self.applications(approver)[0].fields[2])
        self.assertEqual(540, approver.run("DECIDE", "ZOE", 0).code)
        self.assertEqual(0, approver.run("DECIDE", "zoe", 0).code)
        self.assertEqual([], self.applications(approver))
        self.assertEqual(510, self.log_in(server, "zoe"))
        self.assertEqual(540, approver.run("DECIDE", "zoe", 0).code)
        self.assertEqual(0, self.apply(server, "zoe").code, "the login is free again")

    def test_who_can(self):
        server = self.start(users=rights_line(user_fields("both", "secret", get_user_info=1), "approve-accounts=1"))
        both, old = self.member(server, "both"), self.member(server, "both", extension=FIRST_VERSION)
        member, plain = self.member(server), self.login(server, "both", "secret")
        self.assertEqual(0, self.apply(server, "zoe").code)
        self.assertEqual({"ip": "127.0.0.1"}, both.wait_for(641).attributes)
        self.assertEqual({"ip": "127.0.0.1"}, self.applications(both)[0].attributes)
        for command in (("APPLICATIONS",), ("DECIDE", "zoe", 1), ("DECIDE", "nobody", 1)):
            self.assertEqual(516, member.run(*command).code)
            self.assertEqual(501, old.run(*command).code)
            self.assertEqual([501], plain.codes(*command))
        for connection in (member, old, plain):
            self.assertEqual([], [message for message in connection.sync() if message.code == 641])
        self.assertEqual(503, both.run("DECIDE", "zoe", 2).code)
        self.assertEqual(503, both.run("DECIDE", "zoe").code)

    def test_waiting(self):
        """Nobody without the password learns of an application, and no old client."""
        server = self.start()
        self.apply(server, "zoe")
        self.assertEqual(545, self.log_in(server, "zoe"))
        self.assertEqual(510, self.log_in(server, "Zoe"))
        visitor = self.visitor(server)
        visitor.send("USER", "zoe")
        self.assertEqual([545], visitor.codes("PASS", SECRET), "without a tag")
        self.assertEqual(510, self.log_in(server, "zoe", OTHER))
        self.assertEqual(510, self.log_in(server, "zoe", extension=FIRST_VERSION))
        plain = self.connect(server)
        plain.hello()
        plain.send("USER", "zoe")
        self.assertEqual([510], plain.codes("PASS", SECRET))
        self.assertNotIn("zoe", server.identities())

    def test_login_is_taken(self):
        server = self.start("approval")
        inviter, manager = self.member(server, "inviter"), self.member(server, "manager")
        self.assertEqual(0, self.apply(server, "zoe").code)
        code, _ = self.code(inviter)
        self.assertEqual(514, self.register(server, "ZOE", code).code)
        self.assertEqual((0, {"waiting": "0"}), self.register(server, "ben", code)[:2], "a code still works at once")
        self.assertEqual(0, manager.run("CREATEUSER", *user_fields("Zoe", "other")).code)
        self.assertEqual([], self.query(server, "SELECT login FROM applications"))
        self.assertEqual(510, self.log_in(server, "zoe"))

    def test_other_modes(self):
        server = self.start("open")
        self.assertEqual((0, {"waiting": "0"}), self.apply(server, "zoe", "text")[:2])
        self.assertEqual((0, {}), self.apply(server, "ben", "text", self.visitor(server, FIRST_VERSION))[:2])
        self.reload(server, new_accounts="approval")
        visitor = self.visitor(server, FIRST_VERSION)
        self.assertEqual("invite", visitor.parameters["register"])
        self.assertEqual(543, self.apply(server, "ann", connection=visitor).code)
        self.assertEqual(0, self.apply(server, "ann").code)
        # those who wait still get an answer, but no account without a group
        approver = self.member(server, "approver")
        self.reload(server, new_accounts="off")
        self.assertEqual(544, self.apply(server, "eve").code)
        self.assertEqual(545, self.log_in(server, "ann"))
        self.assertEqual(544, approver.run("DECIDE", "ann", 1).code)
        self.assertEqual(1, len(self.applications(approver)))
        self.reload(server, new_accounts="invite")
        self.assertEqual(0, approver.run("DECIDE", "ann", 1).code)
        self.assertEqual(0, self.log_in(server, "ann"))

    def test_refused(self):
        server = self.start()
        for text, code in (("x" * 1001, 542), ("a\x07", 542), ("x" * 1000, 0)):
            self.assertEqual(code, self.apply(server, "zoe", text).code)
        self.assertEqual(542, self.apply(server, "not valid").code)

    def test_limit_of_an_address(self):
        server = self.start()
        approver = self.member(server, "approver")
        self.assertEqual(0, self.apply(server, "zoe").code)
        self.assertEqual((541, {}), self.apply(server, "ben")[:2])
        self.assertIn("Too many are waiting for a decision", server.log())
        self.assertEqual(0, approver.run("DECIDE", "zoe", 0).code)
        self.assertEqual(0, self.apply(server, "ben").code)

    def test_limit_of_the_server(self):
        server = self.start()
        self.fill(server)
        self.assertEqual((541, {}), self.apply(server, "zoe")[:2])
        self.assertEqual(["u%d" % number for number in range(100, 0, -1)],
                         [message.fields[0] for message in self.applications(self.member(server, "approver"))])
        self.member(server)

    @unittest.skipUnless(hasattr(os, "wait4"), "only wait4() tells how much memory a program needed")
    def test_memory_with_many_accounts(self):
        """The accounts are read once for all applications, and not again for each of them."""
        server = self.start(users="".join(account_line(user_fields("user%d" % number, "secret")) for number in range(300)))

        def peak():
            ended = []

            def has_ended():
                ended[:] = os.wait4(server.process.pid, os.WNOHANG)
                return ended[0] != 0

            server.send_signal(signal.SIGTERM)
            wait_until(has_ended, STOP_TIMEOUT, "wired did not stop")
            server.process.returncode = os.waitstatus_to_exitcode(ended[1])
            self.assertEqual(0, server.process.returncode)
            return ended[2].ru_maxrss * (1 if sys.platform == "darwin" else 1024)

        server.restart()
        before = peak()
        self.fill(server)
        server.start()
        # some 50 MB with a sanitizer, and 800 MB if they are read for each
        self.assertLess(peak() - before, 300 << 20)

    def test_expiry(self):
        server = self.start()
        self.assertEqual(0, self.apply(server, "zoe").code)
        self.query(server, "UPDATE applications SET time = time - ?", 30 * DAY)
        self.assertEqual(510, self.log_in(server, "zoe"))
        approver = self.member(server, "approver")
        self.assertEqual([], self.applications(approver))
        self.assertEqual(540, approver.run("DECIDE", "zoe", 1).code)
        self.assertEqual(0, self.apply(server, "ZOE").code)
        self.query(server, "UPDATE applications SET time = time - ?", 30 * DAY)
        server.restart()
        self.assertEqual([], self.query(server, "SELECT login FROM applications"))

    def test_account_from_another_program(self):
        """It has the login first, as after a crash between the account and the end of the application."""
        server = self.start()
        self.assertEqual(0, self.apply(server, "zoe").code)
        approver = self.member(server, "approver")
        with open(server.path("users"), "a", encoding="utf-8") as file:
            file.write(account_line(user_fields("Zoe", "other")))
        self.assertEqual(514, approver.run("DECIDE", "zoe", 1).code)
        server.restart()
        self.assertEqual([], self.query(server, "SELECT login FROM applications"))
        self.assertEqual(1, server.read_accounts("users").lower().count("\nzoe:"))

    def test_survives_a_restart(self):
        server = self.start()
        self.assertEqual(0, self.apply(server, "zoe", TEXT).code)
        server.restart()
        self.assertEqual(545, self.log_in(server, "zoe"))
        approver = self.member(server, "approver")
        self.assertEqual(TEXT, self.applications(approver)[0].fields[2])
        self.assertEqual(0, approver.run("DECIDE", "zoe", 1).code)
        self.member(server, "zoe")

    def test_right_is_withdrawn(self):
        server = self.start()
        self.assertEqual(0, self.apply(server, "zoe").code)
        approver = self.member(server, "approver")
        contents = server.read("users").replace("approve-accounts=1", "approve-accounts=0")
        with open(server.path("users"), "w", encoding="utf-8") as file:
            file.write(contents)
        self.reload(server)
        self.assertEqual(516, approver.run("DECIDE", "zoe", 1).code)
        self.assertEqual(516, approver.run("APPLICATIONS").code)

    def test_two_decide_at_the_same_time(self):
        server = self.start()
        for number in range(5):
            login = "zoe%d" % number
            self.assertEqual(0, self.apply(server, login).code)
            approvers = [self.member(server, "approver") for _ in range(2)]
            tags = [approver.send_tagged("DECIDE", login, choice) for choice, approver in enumerate(approvers)]
            codes = [approver.result(tag).code for approver, tag in zip(approvers, tags)]
            self.assertEqual([0, 540], sorted(codes))
            self.assertEqual(codes[1] == 0, login in server.identities())
            server.restart()

    def test_without_the_database(self):
        server = self.start()
        approver, visitor = self.member(server, "approver"), self.visitor(server)
        self.assertEqual(0, self.apply(server, "zoe").code)
        waiting = self.visitor(server)
        waiting.send("USER", "zoe")
        system.move_database(server.path("database"), server.path("moved"))
        self.assertEqual(500, approver.run("APPLICATIONS").code)
        self.assertEqual(500, approver.run("DECIDE", "zoe", 1).code)
        self.assertEqual(500, self.apply(server, "ben", connection=visitor).code)
        self.assertEqual(510, waiting.run("PASS", SECRET).code)
        self.assertNotIn("zoe", server.identities())
