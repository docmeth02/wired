"""The commands of the server that copy and restore its database, and give accounts back what an older version drops."""

import os
import re
import sqlite3
import subprocess
import threading
import time
import unittest

import client
import system
from harness import ALL_PRIVILEGES, account_line, group_fields, user_fields
from test_boards import grants
from test_history import HistoryTestCase, MEMBER, MODERATOR

if not system.WINDOWS:
    import pty


class MaintenanceTestCase(HistoryTestCase):
    def command(self, server, *arguments, code=0):
        """Its output without empty lines."""
        options = server.command()[1:]
        options.remove("-D")
        result = subprocess.run([server.command()[0], *options, *arguments], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                env=server.environment(), cwd=server.root, timeout=60)
        self.assertEqual(code, result.returncode, result.stdout + result.stderr)
        self.assertNotRegex(result.stderr, "Sanitizer|runtime error")
        return "\n".join(line for line in (result.stdout + result.stderr).splitlines() if line)

    def query_file(self, path, sql):
        connection = sqlite3.connect(path)
        try:
            return connection.execute(sql).fetchall()
        finally:
            connection.close()

    def files(self, server):
        return sorted(name for name in os.listdir(server.root) if name.startswith(("database", "copy")))


class DatabaseTest(MaintenanceTestCase):
    def store(self, connection):
        return connection.parameters["store"]

    def test_back_up_while_running(self):
        """What was said before is in the copy, also if it is only in the log, and what was deleted isn't."""
        server = self.start()
        member = self.member(server)
        self.say(member, "one", "two")
        number = self.say(member, "secret text")
        self.assertEqual(0, member.run("DELETEENTRY", number).code)
        self.assertIn(server.path("copy"), self.command(server, "backup-database", "copy"))
        self.assertTrue(system.is_private(server.path("copy")))
        self.say(member, "three")
        self.assertEqual([("one",), ("two",)], self.query_file(server.path("copy"), "SELECT text FROM entries"))
        with open(server.path("copy"), "rb") as file:
            self.assertNotIn(b"secret text", file.read())
        self.assertIn("copy", self.command(server, "backup-database", "copy", code=1))
        self.assertEqual(["one", "two", "three"], self.texts(member))
        server.stop()
        self.command(server, "backup-database", server.path("copy2"))
        self.assertEqual([(3,)], self.query_file(server.path("copy2"), "SELECT COUNT(*) FROM entries"))
        self.assertEqual(["copy", "copy2", "database"], self.files(server))

    def test_back_up_under_load(self):
        """Nobody has to wait for it, and the numbers of the copy have no gap at its end."""
        server = self.start()
        server.stop()
        self.query(server, "WITH RECURSIVE numbers (number) AS (SELECT 1 UNION ALL SELECT number + 1 FROM numbers WHERE number < 20000) "
                           "INSERT INTO entries (number, type, time, size, member, session, nick, login, text) "
                           "SELECT number, 1, strftime('%s', 'now'), 1200, 1, 's', 'n', 'l', hex(randomblob(500)) FROM numbers")
        self.query(server, "UPDATE store SET reserved = 20000")
        server.start()
        member = self.member(server)
        process = subprocess.Popen([server.command()[0], "-d", server.root, "-f", server.config_path, "backup-database", "copy"],
                                   stdout=subprocess.DEVNULL, env=server.environment(), cwd=server.root)
        self.addCleanup(process.wait)
        while process.poll() is None:
            self.say(member, "text")
        self.assertEqual(0, process.returncode)
        last, count = self.query_file(server.path("copy"), "SELECT MAX(number), COUNT(*) FROM entries")[0]
        self.assertEqual(last, count)
        self.assertGreaterEqual(last, 20000)
        self.assertNotIn("Could not use", server.log())

    def test_back_up_while_it_is_locked(self):
        """A server that starts, ends or checks its log on a busy computer locks it for a moment."""
        server = self.start()
        self.say(self.member(server), "one")
        server.stop()
        connection = sqlite3.connect(server.path("database"), isolation_level=None, check_same_thread=False)
        self.addCleanup(connection.close)
        connection.execute("PRAGMA locking_mode = EXCLUSIVE")
        connection.execute("BEGIN EXCLUSIVE")
        timer = threading.Timer(2, connection.close)
        timer.start()
        self.addCleanup(timer.join)
        started = time.monotonic()
        self.command(server, "backup-database", "copy")
        self.assertGreater(time.monotonic() - started, 1)
        self.assertEqual([("one",)], self.query_file(server.path("copy"), "SELECT text FROM entries"))

    def test_restore(self):
        server = self.start()
        member = self.member(server)
        self.say(member, "one")
        self.command(server, "backup-database", "copy")
        self.say(member, "two")
        before = self.store(member)
        for arguments in (("copy",), ()):
            self.assertIn("in use", self.command(server, "restore-database", *arguments, code=1))
        self.assertEqual(["one", "two"], self.texts(member))
        server.stop()
        self.command(server, "restore-database", "copy")
        self.assertEqual(["copy", "database", "database.old"], self.files(server))
        self.assertTrue(system.is_private(server.path("database")))
        self.assertEqual([(2,)], self.query_file(server.path("database.old"), "SELECT COUNT(*) FROM entries"))
        server.start()
        member = self.member(server)
        self.assertNotEqual(before, self.store(member))
        self.assertEqual(["one"], self.texts(member))
        # Still the same account.
        number, = [int(entry["id"]) for entry in self.entries(member)[0]]
        self.assertEqual(0, member.run("EDIT", number, "changed").code)
        server.stop()
        # The database that was kept is not lost by a second attempt.
        self.assertIn("database.old", self.command(server, "restore-database", "copy", code=1))
        self.assertEqual([("changed",)], self.query(server, "SELECT text FROM entries"))

    def test_failed_replacement(self):
        """There is a database in any case, and the copy is not left beside it."""
        server = self.start()
        self.say(self.member(server), "one")
        self.command(server, "backup-database", "copy")
        server.stop()
        os.mkdir(server.path("database.old"))
        self.assertIn("database.old", self.command(server, "restore-database", "copy", code=1))
        self.assertEqual(["copy", "database", "database.old"], self.files(server))
        self.assertEqual([("one",)], self.query(server, "SELECT text FROM entries"))

    def test_new_value_only(self):
        server = self.start()
        member = self.member(server)
        self.say(member, "one")
        before = self.store(member)
        server.stop()
        self.command(server, "restore-database")
        self.assertEqual(["database"], self.files(server))
        server.start()
        member = self.member(server)
        self.assertNotEqual(before, self.store(member))
        self.assertEqual(["one"], self.texts(member))

    def test_restore_a_damaged_one(self):
        """With a log that would change the new database."""
        server = self.start()
        member = self.member(server)
        self.say(member, "one")
        self.command(server, "backup-database", "copy")
        self.say(member, *["two"] * 5)
        server.process.kill()
        server.process.wait()
        self.assertIn("database-wal", self.files(server))
        with open(server.path("database"), "r+b") as file:
            file.write(b"damaged" * 1000)
        self.command(server, "restore-database", "copy")
        self.assertFalse({"database-wal", "database-shm"} & set(self.files(server)))
        server.start()
        self.assertEqual(["one"], self.texts(self.member(server)))

    def test_without_a_database(self):
        """In a new folder with the other files of a backup."""
        server = self.start()
        self.say(self.member(server), "one")
        self.command(server, "backup-database", "copy")
        server.stop()
        for name in self.files(server):
            if name != "copy":
                os.unlink(server.path(name))
        self.assertIn("no file", self.command(server, "restore-database", code=1))
        self.assertIn("no file", self.command(server, "backup-database", "copy2", code=1))
        self.assertIn("no database", self.command(server, "restore-accounts", code=1))
        self.assertEqual(["copy"], self.files(server))
        self.command(server, "restore-database", "copy")
        server.start()
        self.assertEqual(["one"], self.texts(self.member(server)))

    def test_refused_files(self):
        """The database stays as it is."""
        server = self.start()
        self.say(self.member(server), "one")
        self.command(server, "backup-database", "copy")
        server.stop()
        with open(server.path("database"), "rb") as file:
            before = file.read()

        def newer(path):
            self.query_file(path, "PRAGMA user_version = 99")

        def damaged(path):
            with open(path, "r+b") as file:
                file.seek(8192)
                file.write(b"\xff" * 4096)

        def text(path):
            with open(path, "w") as file:
                file.write("no database" * 100)

        def of_another_program(path):
            os.unlink(path)
            self.query_file(path, "CREATE TABLE store (x)")

        def missing(path):
            os.unlink(path)

        for change in (newer, damaged, text, of_another_program, missing):
            with self.subTest(change.__name__):
                with open(server.path("copy"), "rb") as source, open(server.path("changed"), "wb") as target:
                    target.write(source.read())
                change(server.path("changed"))
                self.command(server, "restore-database", "changed", code=1)
                with open(server.path("database"), "rb") as file:
                    self.assertEqual(before, file.read())
                self.assertEqual(["copy", "database"], self.files(server))

    @unittest.skipIf(system.WINDOWS, "wiredctl is a script for other systems")
    def test_wiredctl(self):
        """It passes the arguments as they are, and the flags of the installation."""
        server = self.start(config={"database": "data base"})
        with open(os.path.join(os.path.dirname(server.command()[0]), "wiredctl")) as file:
            script = file.read()
        root = re.search(r'^CONFIGFILE="(.*)/etc/wired.conf"$', script, re.MULTILINE)[1]
        server.write("wiredctl", re.sub(r'(?m)^WIRED=.*$', 'WIRED="%s"' % server.command()[0], script).replace(root, server.root))
        os.makedirs(server.path("etc"), exist_ok=True)
        server.write("etc/wired.flags", "-f %s" % server.config_path)
        for arguments in (("backup-database", "a copy"), ("restore-accounts", "-y")):
            subprocess.run(["/bin/sh", server.path("wiredctl"), *arguments], check=True, stdout=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                           env=server.environment(), cwd=server.root, timeout=60)
        self.assertEqual([(3,)], self.query_file(server.path("a copy"), "SELECT COUNT(*) FROM accounts"))

    def test_usage(self):
        server = self.start_server(start=False)
        for arguments in (("unknown",), ("backup-database",), ("backup-database", "a", "b"), ("restore-database", "a", "b")):
            self.assertIn("restore-accounts", self.command(server, *arguments, code=2))
        self.assertEqual([], self.files(server))


class AccountsTest(MaintenanceTestCase):
    RIGHTS = {"member": "invite=1 page-sysop=0", "moderator": "react=0"}

    def start_and_go_back(self, **options):
        """The server is stopped, and an older version has changed all accounts and the group."""
        accounts = {"member": dict(MEMBER, group="Crew"), "other": MEMBER, "untouched": MEMBER}
        lines = [account_line(user_fields(name, **fields)) for name, fields in
                 {"guest": {}, "moderator": MODERATOR, "admin": dict(ALL_PRIVILEGES, password="secret"), **accounts}.items()]
        lines = [line[:-1] + "::rights=" + self.RIGHTS[line.split(":")[0]] + "\n" if line.split(":")[0] in self.RIGHTS else line for line in lines]
        server = self.start_server(files={
            "users": "".join(lines), "groups": account_line(group_fields("Crew"))[:-1] + "::rights=invite=0\n"}, **options)
        connections = [self.member(server, name) for name in ("member", "other", "moderator", "admin")]
        self.number = self.say(connections[0], "by the member")
        server.stop()
        self.before = server.read("users"), server.read("groups")
        for name in ("users", "groups"):
            self.edit(server, name, lambda text: "".join(self.older(line) if not line.startswith("untouched:") else line
                                                         for line in text.splitlines(True)))
        return server

    @staticmethod
    def older(line):
        """What an older version makes of a line: it drops all fields that it doesn't know."""
        return re.sub(r":id=.*", "", line)

    def test_before_the_start(self):
        server = self.start_and_go_back()
        dropped = server.read("users"), server.read("groups")
        output = self.command(server, "restore-accounts")
        self.assertRegex(output, r"(?m)^    member, last login on \d{4}-\d\d-\d\d, :?rights=invite=1 page-sysop=0$")
        self.assertRegex(output, r"(?m)^    other, last login on ")
        self.assertRegex(output, r"(?m)^    guest, never logged in$")
        self.assertRegex(output, r"(?m)^    group:Crew, :?rights=invite=0$")
        self.assertNotIn("untouched", output)
        self.assertNotIn("another password", output)
        self.assertTrue(output.endswith("Add -y to put them back.\nNothing was changed."), output)
        self.assertEqual(dropped, (server.read("users"), server.read("groups")))
        self.command(server, "restore-accounts", "-y")
        self.assertEqual(self.identities_and_rights(self.before), self.identities_and_rights((server.read("users"), server.read("groups"))))
        self.assertEqual("No account has lost anything.", self.command(server, "restore-accounts"))
        server.start()
        self.assertEqual(self.identities_and_rights(self.before), self.identities_and_rights((server.read("users"), server.read("groups"))))
        self.assertEqual(0, self.member(server).run("EDIT", self.number, "changed").code)

    def identities_and_rights(self, contents):
        return [[(line.split(":")[0], sorted(re.findall(r":((?:id|rights)=[^:\n]*)", line))) for line in text.splitlines()] for text in contents]

    def test_after_the_start(self):
        """The accounts have got new identities. Nobody else is in the way, also while the server runs."""
        server = self.start_and_go_back()
        server.start()
        admin, member = self.member(server, "admin"), self.member(server)
        self.assertEqual(516, member.run("EDIT", self.number, "changed").code)
        later = self.say(member, "later")
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("moderator", "secret", **{key: value for key, value in MODERATOR.items()
                                                                                        if key != "password"}), "rights=page-sysop=0 invite=0").code)
        output = self.command(server, "restore-accounts", "-y", "member", "moderator", "nobody", "group:Crew")
        self.assertIn("nothing to put back for:\n    nobody", output)
        lines = dict(zip((line.split(":")[0] for line in server.read("users").splitlines()), server.read("users").splitlines()))
        self.assertIn("rights=invite=1 page-sysop=0", lines["member"])
        # What was set since then counts.
        self.assertIn("rights=page-sysop=0 invite=0", lines["moderator"])
        self.assertNotIn("react=0", lines["moderator"])
        self.reload(server)
        member.wait_closed()
        member = self.member(server)
        self.assertEqual((0, 516), (member.run("EDIT", self.number, "changed").code, member.run("EDIT", later, "changed").code))
        # Never back to what they were in between.
        output = self.command(server, "restore-accounts")
        self.assertNotRegex(output, "(?m)^    (member|moderator|group:Crew)")
        self.assertRegex(output, "(?m)^    other,")

    def test_what_was_denied(self):
        """An account that was locked out of a board gets back in with a new identity, so the log tells what to do."""
        server = self.start(admin=dict(MODERATOR, edit_accounts=1, create_accounts=1, elevate_privileges=1))
        admin = self.member(server, "admin")
        board = admin.run("CREATEBOARD", "Secret", grants(("user", "member", 0, 0, 0))).attributes["id"]
        self.assertEqual(540, self.member(server).run("ENTRIES", "b" + board).code)
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("moderator", "secret", **{key: value for key, value in MODERATOR.items()
                                                                                        if key != "password"}), "rights=page-sysop=0").code)
        server.stop()
        self.assertNotIn("has a new identity", server.log())
        server.write("users", "".join(self.older(line) for line in server.read("users").splitlines(True)))
        server.start()
        self.assertEqual(4, server.log().count("has a new identity"))
        self.assertIn('The user "member" has a new identity: If it is still the same one, run "wired restore-accounts member"', server.log())
        self.assertEqual(0, self.member(server).run("ENTRIES", "b" + board).code)
        self.command(server, "restore-accounts", "-y")
        self.reload(server)
        self.assertEqual(540, self.member(server).run("ENTRIES", "b" + board).code)
        self.assertIn("rights=page-sysop=0", server.read("users"))
        server.restart()
        self.assertEqual(4, server.log().count("has a new identity"))
        # The server may only notice it when it writes the file.
        admin = self.member(server, "admin")
        self.assertEqual(0, admin.run("CREATEGROUP", *group_fields("Crew")).code)
        server.write("users", "".join(self.older(line) if line.startswith("member:") else line for line in server.read("users").splitlines(True)))
        self.assertEqual(0, admin.run("DELETEGROUP", "Crew").code)
        self.assertEqual(5, server.log().count("has a new identity"))

    def test_other_person(self):
        """An account with another password can be a new one."""
        server = self.start_and_go_back()
        self.edit(server, "users", lambda text: re.sub(r"^(member|other):[^:]*", lambda match: match[1] + ":" + client.password_hash("new"),
                                                       text, flags=re.MULTILINE))
        output = self.command(server, "restore-accounts", "-y")
        doubtful = output[output.index("another password"):]
        self.assertRegex(doubtful, "(?s)member,.*other,")
        self.assertNotIn("moderator", doubtful)
        self.assertNotIn(":id=", self.line(server, "member"))
        self.assertIn(":id=", self.line(server, "moderator"))
        self.command(server, "restore-accounts", "-y", "member")
        self.assertIn("rights=invite=1 page-sysop=0", self.line(server, "member"))
        self.assertNotIn(":id=", self.line(server, "other"))
        self.assertIn("nothing", self.command(server, "restore-accounts", "-y", "member", code=1))

    def test_nothing_is_changed_before_the_answer(self):
        """Also not in the database, if a line was copied with its identity: the original keeps it."""
        server = self.start_and_go_back()
        server.write("users", self.before[0] + self.before[0].splitlines()[-2].replace("other:", "copy:") + "\n")
        self.assertIn("\ncopy:", server.read("users"))
        rows = self.query(server, "SELECT * FROM accounts")
        self.assertNotIn("copy", self.command(server, "restore-accounts"))
        self.assertEqual(rows, self.query(server, "SELECT * FROM accounts"))
        before = self.identities_and_rights(self.before)[0]
        server.start()
        self.assertEqual(before, self.identities_and_rights([server.read("users")])[0][:-1])

    def test_deleted_account(self):
        """One that was deleted here never comes back, whoever gets its name."""
        server = self.start_and_go_back()
        server.write("users", self.before[0])
        server.start()
        admin = self.member(server, "admin")
        self.assertEqual(0, admin.run("DELETEUSER", "member").code)
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("member", "secret")).code)
        self.assertNotIn("member", self.command(server, "restore-accounts"))
        self.assertEqual([("", "", None, None)], self.query(server, "SELECT name, fields, login, password FROM accounts WHERE deleted IS NOT NULL"))

    def test_old_password_format(self):
        """Nobody can tell whether it is the same, as the database doesn't have it."""
        server = self.start_server(files={"users": account_line(user_fields("member", "secret")) + account_line(user_fields("nobody"))})
        self.assertEqual([("member", None), ("nobody", "")], self.query(server, "SELECT name, password FROM accounts ORDER BY name"))
        server.stop()
        self.edit(server, "users", lambda text: "".join(map(self.older, text.splitlines(True))))
        output = self.command(server, "restore-accounts")
        self.assertRegex(output, "(?s)nobody,.*another password.*member,")

    @unittest.skipIf(system.WINDOWS, "Python has no terminals there")
    def test_answer(self):
        for answer, restored in ((b"n\n", False), (b"\n", False), (b"y\n", True)):
            with self.subTest(answer):
                server = self.start_and_go_back()
                master, slave = pty.openpty()
                self.addCleanup(os.close, master)
                process = subprocess.Popen([server.command()[0], "-d", server.root, "-f", server.config_path, "restore-accounts"],
                                           stdin=slave, stdout=subprocess.PIPE, env=server.environment())
                os.close(slave)
                os.write(master, answer)
                output = process.communicate(timeout=60)[0]
                self.assertEqual((0, True), (process.returncode, b"Put them back?" in output))
                self.assertEqual(restored, ":id=" in self.line(server, "member"))

    @unittest.skipIf(system.WINDOWS, "Python has no terminals there")
    def test_changed_while_asking(self):
        server = self.start_and_go_back()
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        process = subprocess.Popen([server.command()[0], "-d", server.root, "-f", server.config_path, "restore-accounts"],
                                   stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=server.environment())
        os.close(slave)
        output = b""
        while b"Put them back?" not in output:
            output += os.read(process.stdout.fileno(), 4096)
        self.edit(server, "users", lambda text: re.sub(r"^other:.*\n", "", text, flags=re.MULTILINE))
        os.write(master, b"y\n")
        self.assertIn(b"changed meanwhile", process.communicate(timeout=60)[0])
        self.assertEqual(1, process.returncode)
        self.assertNotIn(":id=", self.line(server, "member"))


if __name__ == "__main__":
    unittest.main()


class BansTest(MaintenanceTestCase):
    """For somebody who has no other way in."""

    def is_banned(self, server):
        with server.connect() as connection:
            return connection.request("HELLO", reply=(200, 511)).code == 511

    def test_lift_all(self):
        server = self.start_server(self.BOTH_ADDRESSES)
        for running in (True, False):
            with self.subTest(running=running):
                admin, victim = self.login(server, "admin", ends=self.OTHER_ADDRESS), self.login(server)
                admin.send("BAN", victim.uid, "")
                victim.wait_closed()
                if not running:
                    server.stop()
                self.assertIn("were lifted", self.command(server, "lift-bans"))
                if running:
                    self.assertTrue(self.is_banned(server), "the server has read it already")
                    server.stop()
                server.start()
                self.assertFalse(self.is_banned(server))
                self.assertEqual("There are no temporary bans.", self.command(server, "lift-bans"))

    def test_failures(self):
        server = self.start()
        self.assertIn("Usage", self.command(server, "lift-bans", "guest", code=2))
        server.stop()
        os.remove(server.path("database"))
        self.assertIn("There is no database", self.command(server, "lift-bans", code=1))
        self.assertFalse(os.path.exists(server.path("database")))
