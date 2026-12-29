"""Deleting an account ends its sessions."""

import os
import signal
import time

import client
import system
from harness import ALL_PRIVILEGES, DaemonTestCase, account_line, group_fields, user_fields


class AccountDeletionTest(DaemonTestCase):
    def assert_left(self, watcher, *users):
        """The others were told like when a client disconnects by itself, once for each user."""
        left = {watcher.wait_for(303).fields[1] for _ in users}
        self.assertEqual({str(user.uid) for user in users}, left)
        self.assertEqual([], [message for message in watcher.sync() if message.code in (303, 306, 307)])

    def assert_logged_in(self, *connections):
        for connection in connections:
            connection.sync()

    def test_all_sessions_of_the_account(self):
        server = self.start_server(target={}, bystander={})
        admin, bystander = self.login(server, "admin"), self.login(server, "bystander")
        targets = [self.login(server, "target") for _ in range(2)]
        admin.send("DELETEUSER", "target")
        for target in targets:
            target.wait_closed()
        self.assert_left(admin, *targets)
        self.assert_left(bystander, *targets)
        self.assertEqual({admin.uid, bystander.uid}, set(admin.users()))
        self.assertEqual(2, server.status()["users"])

    def test_own_account(self):
        server = self.start_server(target=ALL_PRIVILEGES)
        admin, target = self.login(server, "admin"), self.login(server, "target")
        target.send_raw(b"READUSER guest\4PING\4DELETEUSER target\4")
        self.assertEqual([600, 202], [message.code for message in target.wait_closed() if message.code in (600, 202)])
        self.assert_left(admin, target)

    def test_command_after_the_deletion(self):
        """The server may already be waiting for the next command of the user then."""
        server = self.start_server()
        admin = self.login(server, "admin")
        for number in range(10):
            self.assertEqual([], admin.exchange("CREATEUSER", *user_fields("target", "secret", **ALL_PRIVILEGES)))
            target = self.login(server, "target", "secret")
            self.assertEqual([], admin.exchange("DELETEUSER", "target"))
            try:
                target.send("CREATEUSER", *user_fields("created%d" % number, "secret", **ALL_PRIVILEGES))
            except OSError:
                pass
            target.wait_closed()
        self.assertNotIn("created", server.read("users"))

    def test_account_that_cannot_be_kicked(self):
        server = self.start_server(target={"cannot_be_kicked": 1})
        admin, target = self.login(server, "admin"), self.login(server, "target")
        self.assert_error(515, admin, "KICK", target.uid, "")
        admin.send("DELETEUSER", "target")
        target.wait_closed()
        self.assert_left(admin, target)

    def test_guest_account(self):
        server = self.start_server()
        admin, guest = self.login(server, "admin"), self.login(server)
        admin.send("DELETEUSER", "guest")
        guest.wait_closed()
        self.assert_left(admin, guest)

    def test_login_at_the_same_time(self):
        """The login either comes first, and is announced before the parting, or fails."""
        server = self.start_server()
        admin = self.login(server, "admin")
        results = set()
        for number in range(40):
            if number % 4 == 0 and number > 0:
                # Otherwise the address would be refused after some failed logins.
                server.restart()
                admin = self.login(server, "admin")
            self.assertEqual([], admin.exchange("CREATEUSER", *user_fields("target", "secret")))
            target = self.connect(server)
            target.hello()
            target.send("USER", "target")
            start = time.monotonic()
            target.send("PASS", client.password_hash("secret"))
            if number == 0:
                target.wait_for(201)
                delay = time.monotonic() - start
                target.pending.append(client.Message(201, []))
            else:
                time.sleep(delay)
            admin.send("DELETEUSER", "target")
            code = target.wait_for(201, 510).code
            results.add(code)
            # Stay close to the moment of the login, also if the first one took unusually long.
            delay *= 0.85 if code == 201 else 1.1
            if code == 201:
                target.wait_closed()
                joined, left = admin.wait_for(302, 303), admin.wait_for(303)
                self.assertEqual((302, joined.fields[1]), (joined.code, left.fields[1]))
            self.assertEqual([], [message for message in admin.sync() if message.code in (302, 303)])
            self.assertEqual([admin.uid], list(admin.users()))
            target.close()
        self.assertEqual({201, 510}, results)
        self.assertNotIn("Too many failures", server.log())

    def test_transfers(self):
        """They end like those of a user who is kicked, and make room for others."""
        for command in ("KICK", "DELETEUSER"):
            with self.subTest(command):
                server = self.start_server({"total uploads": 1}, target={"upload": 1, "upload_anywhere": 1})
                admin, target, guest = (self.login(server, name) for name in ("admin", "target", "guest"))
                running, _ = target.start_upload("/Uploads/running", b"xy")
                self.addCleanup(running.close)
                running.write(b"x")
                target.send("PUT", "/Uploads/queued", 1, client.file_checksum(b"x"))
                self.assertEqual("/Uploads/queued", target.wait_for(401).fields[0])
                guest.send("PUT", "/Uploads/other", 1, client.file_checksum(b"x"))
                guest.wait_for(401)
                admin.send(command, *((target.uid, "") if command == "KICK" else ("target",)))
                running.wait_closed()
                target.wait_closed()
                guest.wait_transfer("/Uploads/other")

    def test_deletion_that_fails(self):
        users = "".join(account_line(fields) for fields in (user_fields("admin", "secret", **ALL_PRIVILEGES),
                                                            user_fields("target")))
        server = self.start_server({"users": "accounts/users"}, files={"accounts/users": users})
        admin, target = self.login(server, "admin"), self.login(server, "target")
        system.chmod(server.path("accounts"), 0o500)
        self.addCleanup(system.chmod, server.path("accounts"), 0o700)
        self.assert_error(500, admin, "DELETEUSER", "target")
        time.sleep(0.3)
        self.assert_logged_in(target, admin)
        system.chmod(server.path("accounts"), 0o700)
        admin.send("DELETEUSER", "target")
        target.wait_closed()

    def test_group(self):
        """Its members lose the privileges of the group, but stay."""
        server = self.start_server(member={"group": "group"},
                                   files={"groups": account_line(group_fields("group", broadcast=1))})
        admin, member = self.login(server, "admin"), self.login(server, "member")
        self.assertEqual([], admin.exchange("DELETEGROUP", "group"))
        self.assertEqual("0", member.wait_for(602).fields[1])
        time.sleep(0.3)
        self.assert_logged_in(member, admin)
        admin.send("DELETEUSER", "member")
        member.wait_closed()

    def test_account_removed_by_another_program(self):
        server = self.start_server(target={}, bystander={})
        admin, target, bystander = (self.login(server, name) for name in ("admin", "target", "bystander"))
        lines = server.read("users").splitlines(True)
        server.write("users", "".join(line for line in lines if not line.startswith("target:")))
        server.send_signal(signal.SIGHUP)
        target.wait_closed()
        self.assert_left(admin, target)
        self.assert_logged_in(bystander, admin)

        # Without the file nobody knows whether an account still exists.
        os.rename(server.path("users"), server.path("moved"))
        server.send_signal(signal.SIGHUP)
        server.wait_log("reloading configuration", count=2)
        time.sleep(0.5)
        self.assert_logged_in(bystander, admin)
