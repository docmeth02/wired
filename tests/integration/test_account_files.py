"""Changes of the users and groups files at the same time as logins, other changes and other programs."""

import base64
import contextlib
import fcntl
import hashlib
import os
import time

import client
from harness import ALL_PRIVILEGES, DaemonTestCase, account_line, group_fields, user_fields

SLOW_ITERATIONS = 10000000      # the most that the server accepts
LOCK_TIMEOUT = 5


def slow_hash(password):
    """A stored password whose check takes a second or more."""
    salt = bytes(16)
    derived = hashlib.pbkdf2_hmac("sha256", client.password_hash(password).encode(), salt, SLOW_ITERATIONS)
    return "$pbkdf2-sha256$i=%d$%s$%s" % (SLOW_ITERATIONS, base64.b64encode(salt).decode(),
                                          base64.b64encode(derived).decode())


@contextlib.contextmanager
def locked(folder):
    """What Wired Classic Server.app does while it changes the files."""
    descriptor = os.open(folder, os.O_RDONLY | os.O_CLOEXEC)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


class AccountFilesTest(DaemonTestCase):
    # Logins

    def start_slow_login(self):
        fields = user_fields("member", "secret")
        fields[1] = slow_hash("secret")
        server = self.start_server(files={"users": self._default_users() + account_line(fields)})
        admin, member = self.login(server, "admin"), self.connect(server)
        member.hello()
        member.send("NICK", "member")
        member.send("USER", "member")
        member.send("PASS", client.password_hash("secret"))
        time.sleep(0.2)
        return server, admin, member

    def test_account_is_replaced_during_a_login(self):
        server, admin, member = self.start_slow_login()
        self.assertEqual([], admin.codes("DELETEUSER", "member"))
        self.assertEqual([], admin.codes("CREATEUSER", *user_fields("member", "other", **ALL_PRIVILEGES)))
        self.assertEqual(510, member.wait_for(201, 510, timeout=120).code)
        self.assert_alive(server)

    def test_password_is_changed_during_a_login(self):
        server, admin, member = self.start_slow_login()
        self.assertEqual([], admin.codes("EDITUSER", *user_fields("member", "other")))
        self.assertEqual(510, member.wait_for(201, 510, timeout=120).code)
        self.assert_alive(server)

    def test_logins_that_convert_the_same_password(self):
        server = self.start_server(member={"password": "secret"})
        members = [self.connect(server) for _ in range(4)]
        for member in members:
            member.hello()
            member.send("NICK", "member")
            member.send("USER", "member")
        for member in members:
            member.send("PASS", client.password_hash("secret"))
        self.assertEqual([201] * 4, [member.wait_for(201, 510).code for member in members])

    # Files

    def test_group_is_not_deleted_if_its_file_can_not_be_written(self):
        """The members must not even lose the group for a moment."""
        server = self.start_server({"groups": "accounts/groups"}, member={"group": "group"}, files={
            "accounts/groups": account_line(group_fields("group"))})
        admin = self.login(server, "admin")
        before = os.stat(server.path("users")).st_ino
        self.addCleanup(os.chmod, server.path("accounts"), 0o700)
        os.chmod(server.path("accounts"), 0o500)
        self.assert_error(500, admin, "DELETEGROUP", "group")
        self.assertEqual(before, os.stat(server.path("users")).st_ino)
        self.assertEqual([], [name for name in os.listdir(server.root) if name.startswith("users.")])

    def test_changes_wait_for_the_lock(self):
        server = self.start_server(member={"password": "secret"}, files={"groups": account_line(group_fields("group"))})
        admin = self.login(server, "admin")
        for command, arguments in (("CREATEUSER", user_fields("new")), ("EDITUSER", user_fields("new", download=1)),
                                   ("DELETEUSER", ["new"]), ("CREATEGROUP", group_fields("other")),
                                   ("EDITGROUP", group_fields("other", download=1)), ("DELETEGROUP", ["group"])):
            with self.subTest(command):
                before = server.read("users") + server.read("groups")
                with locked(server.root):
                    admin.send(command, *arguments)
                    time.sleep(0.5)
                    self.assertEqual(before, server.read("users") + server.read("groups"))
                admin.sync()
                self.assertNotEqual(before, server.read("users") + server.read("groups"))
        with locked(server.root):
            member = self.connect(server)
            member.hello()
            member.send("USER", "member")
            member.send("PASS", client.password_hash("secret"))
            time.sleep(1)
            self.assertIn(client.password_hash("secret"), server.read("users"))
        member.wait_for(201)
        self.assertNotIn(client.password_hash("secret"), server.read("users"))
        self.assertNotIn("Could not lock", server.read("daemon.log"), "a thread has waited for its own lock")

    def test_change_without_the_lock(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        before = server.read("users")
        with locked(server.root):
            started = time.monotonic()
            self.assertEqual([500], admin.codes("CREATEUSER", *user_fields("new")))
            self.assertGreater(time.monotonic() - started, LOCK_TIMEOUT - 1)
        self.assertEqual(before, server.read("users"))
        server.wait_log("Could not lock the folder")
        self.assertEqual([], admin.codes("CREATEUSER", *user_fields("new")))

    def test_accounts_in_two_folders(self):
        server = self.start_server({"groups": "accounts/groups"}, member={"group": "group"}, files={
            "accounts/groups": account_line(group_fields("group"))})
        admin = self.login(server, "admin")
        with locked(server.path("accounts")):
            admin.send("DELETEGROUP", "group")
            time.sleep(0.5)
            self.assertIn("group:", server.read("accounts/groups"))
        admin.sync()
        self.assertEqual("", server.read("accounts/groups"))
        self.assertNotIn(":group:", server.read("users"))

    # Uploads

    def test_refused_uploads_leave_no_files(self):
        server = self.start_server({"client uploads": 1}, files={"files/Uploads/old.WiredTransfer": ""})
        guest = self.login(server, "admin")
        for number in range(105):
            guest.send("PUT", "/Uploads/%d" % number, 1, client.file_checksum(b"x"))
        self.assertEqual(5, [message.code for message in guest.sync()].count(523))
        self.assert_error(523, guest, "PUT", "/Uploads/old", 1, client.file_checksum(b"x"))
        names = [name for name in os.listdir(server.file("Uploads")) if name.endswith(".WiredTransfer")]
        self.assertEqual(101, len(names))
        self.assertIn("old.WiredTransfer", names)
