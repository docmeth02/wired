"""Identities and rights of accounts, and the database that knows them."""

import os
import random
import re
import signal
import sqlite3
import threading
import time
import unittest

import client
import system
from harness import (ALL_PRIVILEGES, DaemonTestCase, PRIVILEGES, account_line, group_fields, user_fields, wait_until)

DAY = 86400
RIGHTS = "rights=invite=1 react=0 later-version=1"
GROUP_RIGHTS = "rights=invite=0"


class IdentityTestCase(DaemonTestCase):
    def query(self, server, sql, *values):
        """Only while the server doesn't run, or to look or change a time."""
        connection = sqlite3.connect(server.path("database"), timeout=10)
        try:
            with connection:
                return connection.execute(sql, values).fetchall()
        finally:
            connection.close()

    def known(self, server, kind=1):
        """The identities by name, as the database has them."""
        return dict(self.query(server, "SELECT name, identity FROM accounts WHERE type = ? AND missing IS NULL AND "
                                       "deleted IS NULL", kind))

    def edit(self, server, name, change):
        """What an editor does that replaces the file."""
        server.write(name + ".new", change(server.read(name)))
        system.patiently(os.replace, server.path(name + ".new"), server.path(name))

    def reload_completely(self, server):
        """Waits until the reload is over: everybody gets a 602 then."""
        watcher = self.login(server, "admin")
        self.reload(server)
        watcher.wait_for(602)
        return watcher

    def line(self, server, account, name="users"):
        return next(line for line in server.read(name).splitlines() if line.startswith(account + ":"))


class IdentitiesTest(IdentityTestCase):
    def test_added_at_the_start(self):
        server = self.start_server(member={}, files={"groups": account_line(group_fields("group"))})
        users, groups = server.identities(), server.identities("groups")
        self.assertEqual(({"admin", "guest", "member"}, {"group"}), (set(users), set(groups)))
        self.assertEqual(4, len({*users.values(), *groups.values()}))
        self.assertEqual((users, groups), (self.known(server), self.known(server, 2)))
        before = server.read("users") + server.read("groups")
        server.restart()
        self.assertEqual(before, server.read("users") + server.read("groups"))
        self.assertTrue(system.is_private(server.path("users")))

    def test_added_at_a_reload_and_a_login(self):
        server = self.start_server()
        self.edit(server, "users", lambda text: text + account_line(user_fields("first")))
        self.reload_completely(server)
        self.assertIn("first", server.identities())
        self.edit(server, "users", lambda text: text + account_line(user_fields("second", "secret")))
        self.login(server, "second", "secret")
        self.assertIn("second", server.identities())
        self.assertEqual(server.identities(), self.known(server))

    def test_commands_keep_them(self):
        """Also over a plain session, which knows neither identities nor rights."""
        server = self.start_server(files={
            "users": self._default_users() + account_line(user_fields("member", "secret", files="") + [RIGHTS]),
            "groups": account_line(group_fields("group") + ["", GROUP_RIGHTS])})
        admin = self.login(server, "admin")
        users, groups = server.identities(), server.identities("groups")
        for command, fields in (("EDITUSER", user_fields("member", "other", "group", upload=1)),
                                ("EDITGROUP", group_fields("group", upload=1)),
                                ("CREATEUSER", user_fields("new")), ("DELETEUSER", ["new"]),
                                ("CREATEGROUP", group_fields("new")), ("DELETEGROUP", ["new"])):
            self.assertEqual([], admin.exchange(command, *fields))
            self.assertEqual((users, groups), tuple({name: identity for name, identity in server.identities(file).items()
                                                     if name != "new"} for file in ("users", "groups")))
            self.assertTrue(self.line(server, "member").endswith(":" + RIGHTS))
            self.assertTrue(self.line(server, "group", "groups").endswith(":" + GROUP_RIGHTS))

    def test_clients_can_not_send_or_see_them(self):
        server = self.start_server(member={})
        admin = self.login(server, "admin")
        identities = server.identities()
        for fields in (["id=" + "0" * 32, "rights=invite=1"], ["", "id=" + identities["admin"], "rights=invite=1"]):
            self.assertEqual([], admin.exchange("EDITUSER", *user_fields("member"), *fields))
            self.assertEqual(identities, server.identities())
            admin.exchange("CREATEUSER", *user_fields("new"), *fields)
            self.assertNotIn(server.identities()["new"], ("0" * 32, identities["admin"]))
            self.assertEqual([], admin.exchange("DELETEUSER", "new"))
            self.assertNotIn("rights=", server.read("users"))
        received = str([admin.exchange(*command) for command in (["READUSER", "member"], ["USERS"], ["PRIVILEGES"])])
        self.assertNotIn("id=", received)
        self.assertNotIn(identities["member"], received)

    def test_deleted_account_comes_back(self):
        """Only the commands delete an identity. Without it, somebody else could get what belonged to the account."""
        server = self.start_server(member={}, files={"groups": account_line(group_fields("group"))})
        admin = self.login(server, "admin")
        old = {name: (server.read(name), server.identities(name)) for name in ("users", "groups")}
        self.assertEqual([], admin.exchange("DELETEUSER", "member"))
        self.assertEqual([], admin.exchange("DELETEGROUP", "group"))
        for name, (content, _) in old.items():
            server.write(name, content)
        self.reload_completely(server)
        for name, account in (("users", "member"), ("groups", "group")):
            self.assertNotEqual(old[name][1][account], server.identities(name)[account])
        self.assertEqual(old["users"][1]["admin"], server.identities()["admin"])

    def test_missing_for_a_while(self):
        server = self.start_server(member={})
        content, identities = server.read("users"), server.identities()
        for days, kept in ((89, True), (91, False)):
            with self.subTest(days):
                self.edit(server, "users", lambda text: text.replace(self.line(server, "member") + "\n", ""))
                self.reload_completely(server)
                self.query(server, "UPDATE accounts SET missing = missing - ? WHERE missing IS NOT NULL", days * DAY)
                server.write("users", content)
                self.reload_completely(server)
                self.assertEqual(kept, identities["member"] == server.identities()["member"])

    def test_copied_and_renamed(self):
        server = self.start_server(member={}, bystander={})
        identities = server.identities()
        # The copy comes first.
        self.edit(server, "users", lambda text: self.line(server, "member").replace("member", "copy", 1) + "\n" + text)
        self.reload_completely(server)
        after = server.identities()
        self.assertNotIn(after.pop("copy"), identities.values())
        self.assertEqual(identities, after)
        self.edit(server, "users", lambda text: text.replace("\nmember:", "\nrenamed:"))
        self.reload_completely(server)
        self.assertEqual(identities["member"], server.identities()["renamed"])
        self.assertEqual(identities["member"], self.known(server)["renamed"])

    def test_last_login(self):
        server = self.start_server(member={"password": "secret"})
        connection = self.connect(server)
        with self.assertRaises(client.ProtocolError):
            connection.login("member", "wrong")
        self.assertEqual([(None,)], self.query(server, "SELECT login FROM accounts WHERE name = 'member'"))
        self.login(server, "member", "secret")
        ((login,),) = self.query(server, "SELECT login FROM accounts WHERE name = 'member'")
        self.assertLess(abs(login - time.time()), 60)

    def start_with_accounts_folder(self, **accounts):
        """The accounts are in a folder of their own, so that they can become read-only."""
        server = self.start_server(start=False, **accounts)
        os.mkdir(server.path("accounts"))
        os.rename(server.path("users"), server.path("accounts/users"))
        server.settings["users"] = "accounts/users"
        server.write_config()
        return server

    def make_read_only(self, server):
        system.chmod(server.path("accounts"), 0o500)
        if os.access(server.path("accounts"), os.W_OK):
            self.skipTest("this user can write everywhere")

    def test_file_can_not_be_written(self):
        """Logins work, and the identities come later."""
        server = self.start_with_accounts_folder(member={}, replaced={"password": "one"})
        self.make_read_only(server)
        server.start()
        member, replaced = self.login(server, "member"), self.login(server, "replaced", "one")
        self.assertEqual({}, server.identities("accounts/users"))
        system.chmod(server.path("accounts"), 0o700)
        # The session has no identity by which the server could tell that this is another account.
        self.edit(server, "accounts/users", lambda text: text.replace(client.password_hash("one"), client.password_hash("two")))
        self.reload_completely(server)
        self.assertEqual({"admin", "guest", "member", "replaced"}, set(server.identities("accounts/users")))
        replaced.wait_closed()
        member.sync()

    def test_replaced_in_a_file_that_can_not_be_written(self):
        """The server can't give an identity to the new account, but knows that it is not the one of the session."""
        server = self.start_with_accounts_folder(member={}, bystander={})
        server.start()
        member, bystander = self.login(server, "member"), self.login(server, "bystander")
        self.edit(server, "accounts/users", lambda text: re.sub(r"(?m)^(member:.*):id=.*$", r"\1", text))
        self.make_read_only(server)
        self.reload_completely(server)
        system.chmod(server.path("accounts"), 0o700)
        member.wait_closed()
        bystander.sync()

    def test_deleted_account_comes_back_in_a_file_that_can_not_be_written(self):
        """The session gets nothing that belongs to the deleted identity. Here it shows by the time of the login."""
        server = self.start_with_accounts_folder(member={})
        server.start()
        content, identity = server.read("accounts/users"), server.identities("accounts/users")["member"]
        self.assertEqual([], self.login(server, "admin").exchange("DELETEUSER", "member"))
        server.write("accounts/users", content)
        self.make_read_only(server)
        member = self.login(server, "member")
        self.reload_completely(server)
        member.sync()
        self.assertEqual([(None,)], self.query(server, "SELECT login FROM accounts WHERE identity = ?", identity))
        system.chmod(server.path("accounts"), 0o700)

    def test_older_versions_change_the_files(self):
        """2.0 keeps the fields, 1.4.2 drops them from accounts that it changes. The database has a copy of them."""
        server = self.start_server(files={
            "users": self._default_users() + account_line(user_fields("member", "secret", files="") + [RIGHTS])
                     + account_line(user_fields("other", files="") + [RIGHTS])})
        identities = server.identities()
        server.stop()
        self.edit(server, "users", lambda text: text.replace(
            self.line(server, "member"), account_line(user_fields("member", "secret", files="", upload=1)).strip()))
        server.start()
        after = server.identities()
        self.assertNotEqual(identities.pop("member"), after.pop("member"))
        self.assertEqual(identities, after)
        self.assertNotIn("rights=", self.line(server, "member"))
        self.assertTrue(self.line(server, "other").endswith(RIGHTS))
        self.assertEqual({(RIGHTS,), ("",)},
                         set(self.query(server, "SELECT fields FROM accounts WHERE name = 'member'")))
        self.login(server, "member", "secret")


class SessionTest(IdentityTestCase):
    """Sessions belong to the identity that the account had at the login."""

    def test_account_is_replaced(self):
        server = self.start_server(member={}, bystander={})
        for number, change in enumerate((
                lambda text: text.replace("\nmember:", "\nrenamed:"),
                lambda text: text.replace("\nrenamed:", "\nmember:").replace(server.identities()["renamed"], "f" * 32),
                lambda text: re.sub(r"(?m)^(member:.*):id=.*$", r"\1", text))):
            with self.subTest(number):
                login = "renamed" if number == 1 else "member"
                member, bystander = self.login(server, login), self.login(server, "bystander")
                self.edit(server, "users", change)
                watcher = self.reload_completely(server)
                member.wait_closed()
                self.assertEqual(str(member.uid), watcher.wait_for(303).fields[1])
                bystander.wait_for(602)
                bystander.sync()

    def test_two_accounts_exchange_their_names(self):
        server = self.start_server(first={"password": "one"}, second={"password": "two", **ALL_PRIVILEGES})
        first, second = self.login(server, "first", "one"), self.login(server, "second", "two")
        self.edit(server, "users", lambda text: text.replace("\nfirst:", "\nx:").replace("\nsecond:", "\nfirst:")
                                                    .replace("\nx:", "\nsecond:"))
        self.reload(server)
        received = first.wait_closed() + second.wait_closed()
        self.assertEqual([], [message for message in received if message.code == 602])

    def test_accounts_can_not_be_read(self):
        """Nobody knows what they contain then, so everybody stays."""
        server = self.start_server(member={"group": "group"}, files={
            "groups": account_line(group_fields("group", broadcast=1))})
        member = self.login(server, "member")
        for name in ("users", "groups"):
            with self.subTest(name):
                os.rename(server.path(name), server.path("saved"))
                os.mkdir(server.path(name))
                self.reload(server)
                time.sleep(1)
                self.assertEqual([], [message for message in member.sync() if message.code == 602])
                os.rmdir(server.path(name))
                os.rename(server.path("saved"), server.path(name))
        self.assertEqual("1", member.request("PRIVILEGES", reply=602).named(PRIVILEGES)["broadcast"])

    def test_reload_is_one_step(self):
        """Whoever gets the new privileges finds that all others have theirs."""
        server = self.start_server(files={"groups": account_line(group_fields("group"))},
                                   **{"member%d" % number: {"group": "group"} for number in range(8)})
        members = [self.login(server, "member%d" % number) for number in range(8)]
        admin = self.login(server, "admin")
        for number in range(20):
            allowed = number % 2 == 0
            admin.send("EDITGROUP", *group_fields("group", get_user_info=allowed, kick_users=allowed))
            for member in members:
                self.assertEqual("1" if allowed else "0", member.wait_for(602).named(PRIVILEGES)["kick_users"])
                states = {user.fields[3] for user in member.request_list("WHO", 1, item=310, end=311)[0]
                          if user.fields[5].startswith("member")}
                self.assertEqual({"1" if allowed else "0"}, states)
            admin.sync()

    def test_races(self):
        """Reloads, logins and changes by commands and another program at the same time."""
        server = self.start_server(steady={}, **{"member%d" % number: {"password": "secret"} for number in range(4)})
        steady = self.login(server, "steady")
        identities = server.identities()
        end = time.monotonic() + 6
        problems = []

        def run(action):
            try:
                while time.monotonic() < end:
                    action()
            except Exception as error:
                problems.append(repr(error))

        def log_in():
            name = "member%d" % random.randrange(4)
            with server.connect() as connection:
                connection.login(name, "secret")
                connection.sync()

        admin = self.login(server, "admin")

        def change():
            fields = user_fields("member%d" % random.randrange(4), upload=random.randrange(2))
            fields[1] = "*" * 40        # keeps the password; a new one could refuse a login at the same time
            problems.extend(admin.codes("EDITUSER", *fields))

        def create():
            for command, fields in (("CREATEUSER", user_fields("new")), ("DELETEUSER", ["new"])):
                problems.extend(creator.codes(command, *fields))

        creator = self.login(server, "admin")
        actions = [log_in, log_in, change, create, lambda: (server.send_signal(signal.SIGHUP), time.sleep(0.05))]
        threads = [threading.Thread(target=run, args=[action]) for action in actions]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        # Those who are logged in get their privileges with each reload.
        self.assertEqual([], [problem for problem in problems if problem != 602])
        self.assertEqual(identities, server.identities())
        self.assertEqual(identities, self.known(server))
        steady.sync()
        self.assert_alive(server)

    def test_replaced_during_a_login(self):
        """However it ends, nobody stays logged in to an account of somebody else."""
        server = self.start_server(member={"password": "secret"})
        for _ in range(15):
            connection = self.connect(server)
            connection.hello()
            connection.send("USER", "member")
            connection.send("PASS", client.password_hash("secret"))
            time.sleep(random.random() * 0.2)
            self.edit(server, "users", lambda text: re.sub(r"(?m)^(member:.*):id=.*$", r"\1:id=" + os.urandom(16).hex(), text))
            self.reload_completely(server)
            try:
                connection.wait_for(201, 510)
                connection.send("PRIVILEGES")
                connection.wait_for(602)
            except (client.ProtocolError, OSError):
                continue
            # Then the login came after the change, and survives the next reload.
            self.reload_completely(server)
            connection.sync()


class DatabaseTest(IdentityTestCase):
    def assert_works_without(self, server):
        """Everything of Wired 1.1 works, and the identities stay."""
        identities = server.identities()
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("CREATEUSER", *user_fields("new", "secret")))
        self.login(server, "new", "secret")
        self.assertIn("new", server.identities())
        self.assertEqual([], admin.exchange("DELETEUSER", "new"))
        self.reload_completely(server)
        self.assertEqual(identities, server.identities())
        self.assert_alive(server)

    def test_files_are_private(self):
        server = self.start_server()
        for suffix in ("", "-wal", "-shm"):
            self.assertTrue(system.is_private(server.path("database" + suffix)))
        server.stop()
        self.assertFalse(os.path.exists(server.path("database-wal")))
        self.assertEqual([("ok",)], self.query(server, "PRAGMA integrity_check"))

    def test_other_path(self):
        server = self.start_server({"database": "data/wired.db"}, files={"data/empty": ""})
        self.assertTrue(os.path.exists(server.path("data/wired.db")))
        self.assertFalse(os.path.exists(server.path("database")))

    def test_store_value(self):
        """Another one for each database, but always the same for one."""
        servers = [self.start_server() for _ in range(2)]
        values = [self.query(server, "SELECT identifier FROM store") for server in servers]
        self.assertNotEqual(*values)
        servers[0].restart()
        self.assertEqual(values[0], self.query(servers[0], "SELECT identifier FROM store"))

    def test_unusable(self):
        def newer(server):
            self.query(server, "PRAGMA user_version = 99")

        def negative(server):
            self.query(server, "PRAGMA user_version = -1")

        def damaged(server):
            with open(server.path("database"), "r+b") as file:
                file.write(os.urandom(4096))

        def folder(server):
            os.unlink(server.path("database"))
            os.mkdir(server.path("database"))

        def without_tables(server):
            os.unlink(server.path("database"))
            self.query(server, "PRAGMA user_version = 1")

        def of_another_program(server):
            os.unlink(server.path("database"))
            self.query(server, "CREATE TABLE something (name TEXT)")

        for damage in (newer, negative, damaged, folder, without_tables, of_another_program):
            with self.subTest(damage.__name__):
                server = self.start_server(member={})
                server.stop()
                damage(server)
                before = b"" if damage is folder else open(server.path("database"), "rb").read()
                server.start()
                server.wait_log("Could not use the database")
                self.assert_works_without(server)
                server.stop()
                if damage is not folder:
                    self.assertEqual(before, open(server.path("database"), "rb").read())

    def test_read_only(self):
        server = self.start_server(member={})
        server.stop()
        system.chmod(server.path("database"), 0o400)
        if os.access(server.path("database"), os.W_OK):
            self.skipTest("this user can write everywhere")
        server.start()
        server.wait_log("Could not use the database")
        self.assert_works_without(server)

    def test_vanishes(self):
        """No empty one takes its place while the server runs, as it would know nobody."""
        server = self.start_server(member={})
        identities = server.identities()
        system.move_database(server.path("database"), server.path("moved"))
        self.reload_completely(server)
        server.wait_log("The file was moved or deleted")
        self.assert_works_without(server)
        self.assertEqual([], self.login(server, "admin").exchange("DELETEUSER", "member"))
        self.assertFalse(os.path.exists(server.path("database")))
        os.rename(server.path("moved"), server.path("database"))
        time.sleep(5.5)
        self.reload_completely(server)
        server.wait_log("works again")
        # It has not missed the deletion.
        self.assertEqual([(1,)], self.query(server, "SELECT deleted IS NOT NULL FROM accounts WHERE identity = ?",
                                            identities["member"]))

    def test_deleted_between_two_starts(self):
        """The accounts keep their identities."""
        server = self.start_server(member={})
        identities = server.identities()
        server.stop()
        os.unlink(server.path("database"))
        server.start()
        self.assertEqual(identities, server.identities())
        self.assertEqual(identities, self.known(server))

    def test_locked_by_another_program(self):
        server = self.start_server(member={})
        connection = sqlite3.connect(server.path("database"), isolation_level=None)
        self.addCleanup(connection.close)
        connection.execute("BEGIN IMMEDIATE")
        self.assert_works_without(server)
        server.wait_log("Could not use the database")
        connection.execute("ROLLBACK")
        time.sleep(5.5)
        self.reload_completely(server)
        server.wait_log("works again")

    def test_check_of_the_config_creates_nothing(self):
        server = self.start_server(start=False)
        self.assertEqual(0, server.run_to_completion("-t").returncode)
        self.assertFalse(os.path.exists(server.path("database")))
        self.assertEqual({}, server.identities())

    def test_killed_while_writing(self):
        """The files are complete and agree after the next start, and no account has lost its identity."""
        server = self.start_server(member={}, files={"groups": account_line(group_fields("group"))})
        steady = {name: server.identities(name) for name in ("users", "groups")}
        for number in range(12):
            admin = self.login(server, "admin")

            def write():
                try:
                    for count in range(1000):
                        for command, fields in (
                                ("CREATEUSER", user_fields("new")), ("EDITUSER", user_fields("new", group="group")),
                                ("CREATEGROUP", group_fields("new")), ("DELETEGROUP", ["new"]), ("DELETEUSER", ["new"])):
                            admin.codes(command, *fields)
                except (client.ProtocolError, OSError):
                    pass

            thread = threading.Thread(target=write)
            thread.start()
            time.sleep(0.05 + random.random() * 0.3)
            server.process.kill()
            server.process.wait()
            thread.join()
            server.start()
            self.assertNotIn("Could not use the database", server.log())
            for kind, name in ((1, "users"), (2, "groups")):
                identities = server.identities(name)
                self.assertEqual(identities, self.known(server, kind))
                identities.pop("new", None)
                self.assertEqual(steady[name], identities)
            self.assertEqual([("ok",)], self.query(server, "PRAGMA integrity_check"))
            self.login(server, "admin").codes("DELETEUSER", "new")
            self.login(server, "admin").codes("DELETEGROUP", "new")


if __name__ == "__main__":
    unittest.main()
