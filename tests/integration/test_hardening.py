"""Stored passwords, limits for logins and connections, and what clients can reach."""

import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
import unittest

import client
import system
from harness import (ALL_PRIVILEGES, DaemonTestCase, account_line, group_fields, privilege_fields, user_fields,
                     wait_until)

HASHED = re.compile(r"^\$pbkdf2-sha256\$i=\d{6,}\$[\w+/=]{24}\$[\w+/=]{44}$")
PLACEHOLDER = "*" * 40

# An address of this computer that is not a loopback address, although it belongs to the loopback interface.
LINK_LOCAL = "fe80::1%" + socket.if_nameindex()[0][1]     # of the loopback interface


class HardeningTest(DaemonTestCase):
    def password_field(self, server, name):
        return next(line.split(":")[1] for line in server.read("users").splitlines() if line.startswith(name + ":"))

    def assert_login_refused(self, server, *login):
        with server.connect() as connection:
            with self.assertRaisesRegex(client.CommandFailed, "510"):
                connection.login(*login)

    def connect_to(self, connection_class, host, port):
        """Connect to an address other than 127.0.0.1, which the client class always uses."""
        connection = connection_class.__new__(connection_class)
        connection.port, connection.buffer, connection.pending = port, b"", []
        connection.socket = client.tls_context().wrap_socket(socket.create_connection((host, port), client.TIMEOUT))
        self.addCleanup(connection.close)
        return connection

    def require_link_local(self):
        try:
            with socket.socket(socket.AF_INET6) as probe:
                probe.bind(socket.getaddrinfo(LINK_LOCAL, 0, type=socket.SOCK_STREAM)[0][4])
        except OSError as error:
            self.skipTest("%s: %s" % (LINK_LOCAL, error))

    # Passwords

    def test_password_is_hashed_at_login(self):
        server = self.start_server(target={"password": "one", "post_news": 1})
        before = server.read("users").splitlines()
        self.login(server, "target", "one")
        stored = self.password_field(server, "target")
        self.assertRegex(stored, HASHED)
        after = server.read("users").splitlines()
        self.assertEqual(before[:-1], after[:-1])
        self.assertEqual(before[-1].split(":")[2:], after[-1].split(":")[2:])

        self.login(server, "target", "one")
        self.assertEqual(stored, self.password_field(server, "target"))
        self.assert_login_refused(server, "target", "two")
        server.restart()
        self.login(server, "target", "one")

    def test_failed_login_does_not_store_a_hash(self):
        server = self.start_server(target={"password": "one"})
        before = server.read("users")
        self.assert_login_refused(server, "target", "two")
        self.assertEqual(before, server.read("users"))

    def test_same_password_gets_different_hashes(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        for name in ("a", "b"):
            admin.exchange("CREATEUSER", *user_fields(name, "same"))
        self.assertNotEqual(self.password_field(server, "a"), self.password_field(server, "b"))

    def test_stored_hash_is_no_password(self):
        server = self.start_server()
        self.login(server, "admin")
        for token in (self.password_field(server, "admin"), PLACEHOLDER):
            connection = self.connect(server)
            connection.hello()
            connection.send("USER", "admin")
            self.assert_error(510, connection, "PASS", token)

    def test_password_is_not_sent_to_clients(self):
        server = self.start_server(target={"password": "one"})
        admin = self.login(server, "admin")
        self.assertEqual(PLACEHOLDER, admin.request("READUSER", "target", reply=600).fields[1])
        self.assertEqual("", admin.request("READUSER", "guest", reply=600).fields[1])

    def test_edit_keeps_or_changes_the_password(self):
        server = self.start_server(target={"password": "one"})
        admin = self.login(server, "admin")

        def edit(**changes):
            fields = admin.request("READUSER", "target", reply=600).fields
            fields[1] = changes.get("password", fields[1])
            self.assertEqual([], admin.exchange("EDITUSER", *fields))

        edit()
        self.login(server, "target", "one")
        edit(password=client.password_hash("two"))
        self.assertRegex(self.password_field(server, "target"), HASHED)
        self.assert_login_refused(server, "target", "one")
        self.login(server, "target", "two")
        edit(password="")
        self.assertEqual("", self.password_field(server, "target"))
        self.login(server, "target")

    def test_other_programs_can_write_digests(self):
        """The preference pane writes the SHA-1 digest of a new password."""
        server = self.start_server()
        self.login(server, "admin")
        server.write("users", account_line(user_fields("admin", "changed", **ALL_PRIVILEGES)))
        self.assert_login_refused(server, "admin", "secret")
        self.login(server, "admin", "changed")
        self.assertRegex(self.password_field(server, "admin"), HASHED)

    # Failed logins

    def test_failed_logins_are_refused_for_a_while(self):
        server = self.start_server(target={"password": "one"})
        for _ in range(5):
            self.assert_login_refused(server, "target", "wrong")
        with server.connect() as connection:
            started = time.monotonic()
            with self.assertRaisesRegex(client.CommandFailed, "510"):
                connection.login("target", "one")
            self.assertLess(time.monotonic() - started, 0.2, "the password was checked")
            connection.wait_closed()
        time.sleep(5.2)
        self.login(server, "target", "one")
        self.assert_login_refused(server, "target", "wrong")
        self.assert_login_refused(server, "target", "one")

    def test_unknown_user_looks_like_wrong_password(self):
        server = self.start_server(target={"password": "one"})
        self.login(server, "target", "one")

        def attempt(name):
            with server.connect() as connection:
                connection.hello()
                connection.send("USER", name)
                started = time.monotonic()
                connection.send("PASS", client.password_hash("wrong"))
                with self.assertRaises(client.CommandFailed) as caught:
                    connection.wait_for(201)
                return time.monotonic() - started, str(caught.exception)

        # Alternating, so that the load of the machine affects both. Without the hash of an
        # unknown user the times would differ by a factor of a hundred.
        wrong, unknown = zip(*[(attempt("target"), attempt("nobody")) for _ in range(2)])
        self.assertEqual(wrong[0][1], unknown[0][1])
        ratio = min(wrong)[0] / min(unknown)[0]
        self.assertTrue(0.2 < ratio < 5, "wrong password takes %.2f times as long as unknown user" % ratio)

    def test_password_checks_do_not_block_others(self):
        server = self.start_server(target={"password": "one"})
        other = self.login(server)
        attempts = [self.connect(server) for _ in range(4)]
        for connection in attempts:
            connection.hello()
            connection.send("USER", "target")
            connection.send("PASS", client.password_hash("wrong"))
        started = time.monotonic()
        for _ in range(5):
            other.sync()
        elapsed = time.monotonic() - started
        for connection in attempts:
            with self.assertRaisesRegex(client.CommandFailed, "510"):
                connection.wait_for(201)
        self.assertLess(elapsed, time.monotonic() - started)

    # Administrators without a password

    def start_with_open_admin(self, address):
        return self.start_server({"address": address}, files={
            "users": account_line(user_fields("admin", **ALL_PRIVILEGES)) + account_line(user_fields("guest"))})

    def test_admin_without_password_is_local(self):
        server = self.start_with_open_admin("127.0.0.1")
        server.wait_log('The account "admin" can administer the server and has no password')
        self.connect(server).login("admin")

    def test_admin_without_password_is_refused_from_elsewhere(self):
        self.require_link_local()
        server = self.start_with_open_admin(LINK_LOCAL)
        self.connect_to(client.ControlConnection, LINK_LOCAL, server.port).login("guest")
        with self.assertRaisesRegex(client.CommandFailed, "510"):
            self.connect_to(client.ControlConnection, LINK_LOCAL, server.port).login("admin")

    def test_refused_admin_without_password_looks_like_unknown_user(self):
        self.require_link_local()
        server = self.start_with_open_admin(LINK_LOCAL)

        def attempt(name):
            connection = self.connect_to(client.ControlConnection, LINK_LOCAL, server.port)
            connection.hello()
            connection.send("USER", name)
            started = time.monotonic()
            connection.send("PASS", "")
            with self.assertRaisesRegex(client.CommandFailed, "510"):
                connection.wait_for(201)
            return time.monotonic() - started

        open_admin, unknown = zip(*[(attempt("admin"), attempt("nobody")) for _ in range(2)])
        ratio = min(open_admin) / min(unknown)
        self.assertTrue(0.2 < ratio < 5, "an admin without a password takes %.2f times as long as unknown user" % ratio)
        # Both count: the fifth failure is the last one that is checked.
        attempt("admin")
        server.wait_log("Refusing logins from")

    # Connections

    def test_connections_of_a_client_are_limited(self):
        server = self.start_server({"client connections": 3})
        connections = [self.login(server) for _ in range(3)]
        with self.assertRaises(OSError):
            server.connect()
        connections[0].close()

        def connected():
            try:
                return self.login(server)
            except OSError:
                return None
        wait_until(connected)

    def test_all_connections_are_limited(self):
        server = self.start_server({"total connections": 2})
        for _ in range(2):
            self.login(server)
        with self.assertRaises(OSError):
            server.connect()

    def test_login_timeout(self):
        server = self.start_server({"login timeout": 3})
        logged_in = self.login(server)
        silent = socket.create_connection(("127.0.0.1", server.port), client.TIMEOUT)
        self.addCleanup(silent.close)
        greeted, slow = self.connect(server), self.connect(server)
        greeted.hello()
        slow.send_raw(b"HEL")
        started = time.monotonic()
        greeted.wait_closed(8)
        slow.wait_closed(8)
        self.assertEqual(b"", silent.recv(1))
        self.assertLess(time.monotonic() - started, 7)
        logged_in.sync()

    def test_endless_command(self):
        server = self.start_server()
        guest = self.login(server)
        try:
            for _ in range(20):
                guest.send_raw(b"x" * 65536)
        except OSError:
            pass
        guest.wait_closed()
        self.assert_alive(server)

    def test_silent_transfer_connection(self):
        server = self.start_server()
        connection = self.connect_to(client.Connection, "127.0.0.1", server.port + 1)
        connection.wait_closed(8)

    # Transfers

    def test_hash_works_once(self):
        server = self.start_server()
        guest = self.login(server)
        guest.send("GET", "/readme.txt", 0)
        _, key = guest.wait_transfer("/readme.txt")
        self.assertRegex(key, "^[0-9a-f]{40}$")
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"Hello, Wired\n", transfer.read_all())
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"", transfer.read_all())

    def test_hash_belongs_to_an_address(self):
        server = self.start_server({"address": ["127.0.0.1", "::1"]})
        guest = self.login(server)
        guest.send("GET", "/readme.txt", 0)
        _, key = guest.wait_transfer("/readme.txt")
        thief = self.connect_to(client.TransferConnection, "::1", server.port + 1)
        thief.send("TRANSFER", key)
        self.assertEqual(b"", thief.read_all())
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"Hello, Wired\n", transfer.read_all())

    def test_waiting_transfers_are_limited(self):
        server = self.start_server({"client downloads": 1})
        guest = self.login(server)
        for _ in range(150):
            guest.send("GET", "/readme.txt", 0)
        codes = [message.code for message in guest.sync()]
        self.assertIn(523, codes)
        self.assertLessEqual(codes.count(401) + codes.count(400), 101)

    # Files

    def test_metadata_is_out_of_reach(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        content = server.read("files/Drop Box/.wired/type")
        for path in ("/Drop Box/.wired", "/Drop Box/.wired/type", "/Drop Box/.WIRED/type", "/Drop Box//.wired/./type",
                     "/Drop Box/.wi\u200cred/type"):
            with self.subTest(path):
                for command in (("LIST", path), ("STAT", path), ("DELETE", path), ("GET", path, 0),
                                ("MOVE", path, "/stolen"), ("PUT", path, 1, "0" * 40), ("FOLDER", path + "x/.wired")):
                    self.assertTrue(all(code >= 500 for code in admin.codes(*command)), command)
        self.assertNotEqual([], admin.codes("MOVE", "/readme.txt", "/folder/.wired"))
        self.assertEqual(content, server.read("files/Drop Box/.wired/type"))
        self.assertFalse(os.path.exists(server.file("stolen")))

    def test_links_of_the_administrator_are_followed(self):
        server = self.start_server(files={"elsewhere/shared.txt": "shared"})
        os.symlink(server.path("elsewhere"), server.file("link"))
        guest = self.login(server)
        self.assertEqual(["/link/shared.txt"], list(guest.list("/link")[0]))
        self.assertEqual(b"shared", guest.download("/link/shared.txt"))
        for path in ("/link/../users", "/../users", "/folder/../../users"):
            self.assertTrue(all(code >= 500 for code in guest.codes("GET", path, 0)), path)

    def test_moved_link_does_not_lead_elsewhere(self):
        """A relative link that leaves its folder would point to another place after a move."""
        server = self.start_server(files={"secret.txt": "secret", "files/a/b/secret.txt": "harmless"})
        os.symlink("../secret.txt", server.file("a", "b", "link"))
        admin = self.login(server, "admin")
        for source, target in (("/a/b/link", "/link"), ("/a/b", "/b")):
            with self.subTest(source):
                self.assertNotEqual([], admin.codes("MOVE", source, target))
                self.assertFalse(os.path.lexists(server.file(target[1:])))
        self.assertEqual([], admin.codes("MOVE", "/a/b/link", "/a/b/renamed"))

    def test_upload_does_not_follow_a_link(self):
        server = self.start_server(files={"outside.txt": "outside"})
        os.symlink(server.path("outside.txt"), server.file("Uploads", "new.txt"))
        guest = self.login(server)
        self.assertNotEqual([], guest.codes("PUT", "/Uploads/new.txt", 4, client.file_checksum(b"evil")))
        self.assertEqual("outside", server.read("outside.txt"))

    def test_account_folder_is_a_boundary(self):
        server = self.start_server(boxed={"files": "/folder", "download": 1})
        boxed = self.login(server, "boxed")
        self.assertEqual({"/inner.txt", "/deep"}, set(boxed.list("/")[0]))
        for path in ("/../readme.txt", "/deep/../../readme.txt"):
            self.assertTrue(all(code >= 500 for code in boxed.codes("GET", path, 0)), path)

    def test_edit_checks_the_fields_that_were_not_sent(self):
        """Fields that are missing keep their stored value, which may be more than the editor has."""
        server = self.start_server(
            files={"groups": account_line(group_fields("admins", **ALL_PRIVILEGES)) +
                             account_line(group_fields("elsewhere") + ["/Uploads"])},
            editor={"edit_accounts": 1, "files": "/folder"}, chief={"password": "secret", "group": "admins", "files": "/folder"},
            other={"files": "/Uploads"}, member={"files": "/folder"})
        editor = self.login(server, "editor")
        before = server.read("users"), server.read("groups")
        password = client.password_hash("mine")
        for command in (("EDITUSER", "chief", password), ("EDITUSER", "chief"), ("EDITUSER", "other", password, ""),
                        ("EDITUSER", *user_fields("member", group="admins")), ("EDITGROUP", "admins", *privilege_fields({}), "/"),
                        ("EDITGROUP", "elsewhere"), ("EDITGROUP", *group_fields("elsewhere"))):
            with self.subTest(command):
                self.assert_error(516, editor, *command)
        self.assertEqual(before, (server.read("users"), server.read("groups")))
        self.assertEqual([], editor.exchange("EDITUSER", "member", password))
        self.login(server, "member", "mine")

    def test_client_cannot_forge_log_lines(self):
        self.require_plain_sessions("extended ones can't have such names and versions")
        server = self.start_server()
        connection = self.connect(server).login("admin", "secret", nick="evil\nForged: nick\x1b[2J",
                                                version="Test/1.0 (Test\nForged: version; 1.0; none)")
        for command in (("STAT", "/x\nForged: path"), ("DELETE", "/x\nForged: path"), ("FOLDER", "/x\nForged: path"),
                        ("PUT", "/x\x1bForged", 1, "0" * 40)):
            self.assert_error(520, connection, *command)
        server.wait_log("Forged: version")
        self.assertNotIn("\nForged", server.log())
        self.assertNotIn("\x1b", server.log())

    def test_custom_icon_of_the_finder(self):
        server = self.start_server(files={"files/Icon\r": "icon"})
        self.assertEqual(b"icon", self.login(server).download("/Icon\r"))

    # Files of the server

    def test_modes_of_files(self):
        server = self.start_server()
        for name in ("users", "groups"):
            system.chmod(server.path(name), 0o644)
            self.assertFalse(system.is_private(server.path(name)))
        admin = self.login(server, "admin")
        admin.exchange("CREATEUSER", *user_fields("new", "one"))
        admin.exchange("CREATEGROUP", "group", *user_fields("x")[3:])
        for name in ("users", "groups"):
            with self.subTest(name):
                self.assertTrue(system.is_private(server.path(name)))
        self.assertEqual([], [name for name in os.listdir(server.root) if name.startswith(("users.", "groups."))])

    def test_folder_with_other_letters(self):
        """Its path is an option of the server."""
        server = self.start_server(start=False)
        folder = server.root + " Jürgen 日本"
        shutil.copytree(server.root, folder)
        self.addCleanup(shutil.rmtree, folder, ignore_errors=True)
        server.root = folder
        server.start()
        self.assert_alive(server)

    @unittest.skipUnless(system.WINDOWS, "only Windows has drives")
    def test_path_without_a_drive(self):
        for path in ("/etc/banlist", "C:banlist", "//server/share/banlist"):
            server = self.start_server({"banlist": path}, start=False)
            result = server.run_to_completion("-t")
            self.assertNotEqual(0, result.returncode, path)
            self.assertIn('Could not interpret the setting "banlist"', result.stdout + result.stderr)
            self.assertIn("Neither a path on a drive", result.stdout + result.stderr)

    def test_failed_write_keeps_the_accounts(self):
        server = self.start_server({"users": "accounts/users"}, files={
            "accounts/users": account_line(user_fields("admin", "secret", **ALL_PRIVILEGES))})
        before = server.read("accounts/users")
        admin = self.login(server, "admin")
        self.addCleanup(system.chmod, server.path("accounts"), 0o700)
        before = server.read("accounts/users")
        system.chmod(server.path("accounts"), 0o500)
        self.assert_error(500, admin, "CREATEUSER", *user_fields("new"))
        self.assertEqual(before, server.read("accounts/users"))

    def test_linked_users_file_stays_a_link(self):
        server = self.start_server({"users": "link"}, start=False)
        os.symlink("users", server.path("link"))
        server.start()
        self.login(server, "admin").exchange("CREATEUSER", *user_fields("new"))
        self.assertTrue(os.path.islink(server.path("link")))
        self.assertIn("\nnew:", server.read("users"))

    def test_link_to_a_missing_file_stays_a_link(self):
        for target in ("elsewhere/news", None):
            with self.subTest(target):
                server = self.start_server({"news": "link"}, start=False, files={"elsewhere/other": ""})
                os.symlink(target or server.path("elsewhere/news"), server.path("link"))
                server.start()
                admin = self.login(server, "admin")
                self.assertEqual([322], [reply.code for reply in admin.exchange("POST", "Hello")])
                self.assertTrue(os.path.islink(server.path("link")))
                self.assertIn("Hello", server.read("elsewhere/news"))

    def test_unreadable_comments_are_kept(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("COMMENT", "/folder", "keep"))
        path = server.file(".wired", "comments")
        system.chmod(path, 0)
        self.assert_error(500, admin, "COMMENT", "/readme.txt", "text")
        self.assert_error(500, admin, "COMMENT", "/readme.txt", "")
        admin.exchange("DELETE", "/readme.txt")
        system.chmod(path, 0o644)
        self.assertIn("keep", server.read("files/.wired/comments"))

    def test_upload_does_not_replace_a_new_file(self):
        server = self.start_server()
        guest = self.login(server)
        transfer, _ = guest.start_upload("/Uploads/data", b"uploaded")
        with transfer:
            server.write("files/Uploads/data", "new")
            transfer.write(b"uploaded")
            transfer.wait_finished()
        server.wait_log("Could not move")
        self.assertEqual("new", server.read("files/Uploads/data"))
        self.assertEqual("uploaded", server.read("files/Uploads/data.WiredTransfer"))

    def start_limited(self, limit, **options):
        """A server that is started by a shell after this command."""
        server = self.start_server(start=False, **options)
        command = server.command
        server.command = lambda *options: ["/bin/sh", "-c", limit + ' && exec "$@"', "sh", *command(*options)]
        return server.start()

    @unittest.skipIf(system.WINDOWS, "Windows has no limits for processes")
    def test_upload_to_a_full_volume(self):
        """The last write before there is no more space stores a part of the data."""
        limit = "trap '' XFSZ && ulimit -f 100"
        # The unit is 512 or 1024 bytes, depending on the shell.
        size = int(subprocess.check_output(["/bin/sh", "-c", limit + ' && exec "$0" -c "$1"', sys.executable,
                                            "import resource; print(resource.getrlimit(resource.RLIMIT_FSIZE)[0])"]))
        server = self.start_limited(limit)
        transfer, _ = self.login(server).start_upload("/Uploads/data", bytes(150000))
        with transfer:
            try:
                transfer.write(bytes(150000))
            except OSError:
                pass        # the server has closed the connection
            transfer.wait_finished()
        server.wait_log("Could not write upload")
        self.assertEqual(size, os.path.getsize(server.file("Uploads", "data.WiredTransfer")))
        self.assert_alive(server)

    @unittest.skipIf(system.WINDOWS, "Windows has no limits for processes")
    def test_low_limit_for_descriptors(self):
        server = self.start_limited("ulimit -n 100")
        server.wait_log('Limiting "total connections" to 18')
        self.assert_alive(server)

    @unittest.skipIf(system.WINDOWS, "Windows has no limits for processes")
    def test_many_accounts_with_a_low_limit(self):
        """The accounts are read at the start and with each reload, which must not need a descriptor for each of them."""
        users = "".join(account_line(user_fields("user%d" % number, group="crew")) for number in range(200))
        server = self.start_limited("ulimit -n 100", files={"users": self._default_users() + users + account_line(user_fields("root", kick_users=1)),
                                                            "groups": account_line(group_fields("crew"))})
        warning = 'The account "root" can administer the server and has no password'
        server.wait_log(warning)
        for count in range(2, 5):
            self.reload(server)
            server.wait_log(warning, count)
        self.assertNotIn("Could not", server.log())
        self.login(server, "user199").sync()

    # Transfers

    def test_queued_download_that_can_not_be_opened(self):
        """Clients can't tell which file a bare error is about, but they see a transfer that ends without data."""
        server = self.start_server({"client downloads": 1}, files={"files/one": "one", "files/two": "two"})
        guest = self.login(server)
        running = guest.request("GET", "/readme.txt", 0, reply=400).fields[2]
        for path in ("/one", "/two"):
            guest.request("GET", path, 0, reply=401)
        os.remove(server.file("one"))
        with client.TransferConnection(server.port + 1, running) as transfer:
            transfer.read_all()
        _, key = guest.wait_transfer("/one")
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"", transfer.read_all())
        _, key = guest.wait_transfer("/two")
        with client.TransferConnection(server.port + 1, key) as transfer:
            self.assertEqual(b"two", transfer.read_all())
        self.assert_alive(server)

    # Trackers

    def test_reload_registers_again(self):
        tracker = self.start_tracker()
        server = self.start_server({"register": "yes", "url": "wired://127.0.0.1/",
                                    "tracker": "wiredtracker://127.0.0.1:%d/" % tracker.port})
        server.wait_log("Registered with the tracker")
        server.send_signal(signal.SIGHUP)
        server.wait_log("Registered with the tracker", count=2)
        self.assert_alive(server)
