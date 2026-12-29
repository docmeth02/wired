"""What happens when accounts, files or settings change while a client or the indexer is using them."""

import os
import signal
import time

import client
import system
from harness import ALL_PRIVILEGES, DaemonTestCase, account_line, group_fields, user_fields, wait_until

SLOW_UPLOAD = 50000
LIMITED = {"download": 1, "download_speed": 100000}


class DaemonRaceTest(DaemonTestCase):
    def privileges(self, connection):
        return connection.request("PRIVILEGES", reply=602).fields

    def start_with_full_queue(self, **options):
        """Return the server, a user with one upload running, and the transfer connection of that upload."""
        server = self.start_server({"client uploads": 1}, **options)
        admin = self.login(server, "admin")
        running, _ = admin.start_upload("/Uploads/running", b"x")
        self.addCleanup(running.close)
        return server, admin, running

    # Accounts

    def test_account_changes_during_a_transfer(self):
        """The transfer must not go on with the account that has been replaced."""
        server = self.start_server(files={"files/big": bytes(400000)}, limited=LIMITED)
        admin, limited = self.login(server, "admin"), self.login(server, "limited")
        with limited.start_download("/big") as transfer:
            received = len(transfer.read_some(20000))
            for _ in range(5):
                self.assertEqual([], admin.exchange("EDITUSER", *user_fields("limited", **LIMITED)))
                received += len(transfer.read_some(30000))
            admin.exchange("EDITUSER", *user_fields("limited", download=1))
            received += len(transfer.read_all())
        self.assertEqual(400000, received)
        self.assert_alive(server)

    def test_account_changes_during_a_login(self):
        """Checking a password takes a moment, in which the account may lose its privileges."""
        server = self.start_server(member={"password": "secret", **ALL_PRIVILEGES})
        self.login(server, "member", "secret")      # converts the password
        admin = self.login(server, "admin")
        for expected in ("0", "1") * 3:
            with self.subTest(expected):
                member = self.connect(server)
                member.hello()
                member.send("NICK", "member")
                member.send("USER", "member")
                member.send("PASS", client.password_hash("secret"))
                privileges = ALL_PRIVILEGES if expected == "1" else {}
                admin.exchange("EDITUSER", *user_fields("member", "secret", **privileges))
                member.wait_for(201)
                self.assertEqual(expected, self.privileges(member)[0])

    def test_delete_group_completely_or_not_at_all(self):
        server = self.start_server({"groups": "accounts/groups"}, member={"group": "group"}, files={
            "accounts/groups": account_line(group_fields("group", kick_users=1))})
        admin, member = self.login(server, "admin"), self.login(server, "member")
        self.assertIn("1", self.privileges(member)[:20])
        before = server.read("users")
        self.addCleanup(system.chmod, server.path("accounts"), 0o700)
        system.chmod(server.path("accounts"), 0o500)
        self.assert_error(500, admin, "DELETEGROUP", "group")
        self.assertEqual(before, server.read("users"))
        system.chmod(server.path("accounts"), 0o700)
        self.assertEqual([304], admin.codes("DELETEGROUP", "group"), "the member is no longer an administrator")
        self.assertNotIn(":group:", server.read("users"))
        self.assertNotIn("1", self.privileges(member)[:20], "a connected member keeps the privileges of the group")

    # Transfers

    def start_slow_upload(self, server, user):
        """The server has received much more of this upload than it writes in the next seconds, but no more than fits
        into its receive buffer, because it would not notice the end of the connection behind that."""
        data = os.urandom(300000)
        transfer, _ = user.start_upload("/Uploads/data", data)
        transfer.write(data[:SLOW_UPLOAD])
        partial = server.file("Uploads", "data.WiredTransfer")
        wait_until(lambda: os.path.exists(partial) and os.path.getsize(partial) > 0)
        return transfer, data

    def test_resume_while_the_old_transfer_is_busy(self):
        """Clients do this at once after their connection was cut."""
        for whole_session in (False, True):
            with self.subTest(whole_session=whole_session):
                server = self.start_server(member={"upload": 1, "upload_speed": SLOW_UPLOAD // 10})
                user, other = self.login(server, "member"), self.login(server, "member")
                transfer, data = self.start_slow_upload(server, user)
                transfer.close()
                if whole_session:
                    user.close()
                    user = other
                started = time.monotonic()
                resumed, offset = user.start_upload("/Uploads/data", data)
                self.assertLess(time.monotonic() - started, 4)
                self.assertLess(offset, SLOW_UPLOAD, "the old transfer was not busy any more")
                self.login(server, "admin").exchange("EDITUSER", *user_fields("member", upload=1))
                with resumed:
                    resumed.write(data[offset:])
                    resumed.wait_finished()
                with open(server.file("Uploads", "data"), "rb") as file:
                    self.assertEqual(data, file.read())
                self.assert_alive(server)

    def test_running_upload_keeps_its_file(self):
        server = self.start_server(member={"upload": 1, "upload_speed": SLOW_UPLOAD // 10})
        user, other = self.login(server, "member"), self.login(server, "member")
        transfer, data = self.start_slow_upload(server, user)
        for connection in (user, other):
            self.assert_error(500, connection, "PUT", "/Uploads/data", len(data), client.file_checksum(data))
        self.login(server, "admin").exchange("EDITUSER", *user_fields("member", upload=1))
        with transfer:
            transfer.write(data[SLOW_UPLOAD:])
            transfer.wait_finished()
        with open(server.file("Uploads", "data"), "rb") as file:
            self.assertEqual(data, file.read())

    def test_upload_under_another_name_of_the_same_file(self):
        server = self.start_server()
        if not os.path.exists(server.file("UPLOADS")):
            self.skipTest("the volume distinguishes upper and lower case")
        first, second = self.login(server), self.login(server)
        transfer, _ = first.start_upload("/Uploads/file", b"12345678")
        with transfer:
            transfer.write(b"1234")
            self.assert_error(500, second, "PUT", "/Uploads/FILE", 8, client.file_checksum(b"abcdefgh"))
            transfer.write(b"5678")
            transfer.wait_finished()
        self.assertEqual("12345678", server.read("files/Uploads/file"))

    def test_data_in_the_same_record_as_the_command(self):
        server = self.start_server()
        guest = self.login(server)
        for size in (5, 12000):
            with self.subTest(size):
                data = os.urandom(size)
                path = "/Uploads/%d" % size
                guest.send("PUT", path, size, client.file_checksum(data))
                _, key = guest.wait_transfer(path)
                with client.Connection(server.port + 1) as transfer:
                    transfer.send_raw(b"TRANSFER " + key.encode() + client.EOT + data)
                    transfer.wait_closed()
                with open(server.file("Uploads", str(size)), "rb") as file:
                    self.assertEqual(data, file.read())

    def test_partial_file_disappears_while_the_upload_is_queued(self):
        server, admin, running = self.start_with_full_queue(files={"files/Uploads/data.WiredTransfer": "01234"})
        admin.request("PUT", "/Uploads/data", 10, client.file_checksum(b"0123456789"), reply=401)
        os.remove(server.file("Uploads", "data.WiredTransfer"))
        running.write(b"x")
        offset, key = admin.wait_transfer("/Uploads/data")
        self.assertEqual(0, offset)
        with client.TransferConnection(server.port + 1, key) as transfer:
            transfer.write(b"0123456789")
            transfer.wait_finished()
        self.assertEqual("0123456789", server.read("files/Uploads/data"))

    def test_impossible_upload_is_refused_before_it_is_queued(self):
        """A later error would not tell the client which upload it is about."""
        server, admin, _ = self.start_with_full_queue()
        self.assert_error(500, admin, "PUT", "/missing/data", 5, "")

    def test_slow_transfer_ends_with_its_user(self):
        server = self.start_server(files={"files/big": bytes(100000)}, slow={"download": 1, "download_speed": 100})
        slow = self.login(server, "slow")
        with slow.start_download("/big") as transfer:
            self.assertTrue(transfer.read_some(1))
            slow.close()
            server.wait_log("Sent ", timeout=3)

    def test_new_limit_applies_at_once(self):
        server = self.start_server(files={"files/big": bytes(100000)}, slow={"download": 1, "download_speed": 100})
        slow, admin = self.login(server, "slow"), self.login(server, "admin")
        with slow.start_download("/big") as transfer:
            self.assertTrue(transfer.read_some(1))
            admin.exchange("EDITUSER", *user_fields("slow", download=1))
            self.assertEqual(99999, len(transfer.read_all()))

    # Index and signals

    def start_indexed(self, config=None, **options):
        server = self.start_server({"index": "files.index", "search method": "index", **(config or {})}, **options)
        server.wait_log("Indexed", timeout=120)    # it gives way to everything else on a busy machine
        return server

    def test_signals_with_index_timer(self):
        """A thread that starts before the signals are blocked gets them, and they end the server."""
        server = self.start_indexed({"index time": 1000})
        for count in range(1, 11):
            server.send_signal(signal.SIGHUP)
            server.wait_log("Signal HUP received", count=count)
        self.assert_alive(server)

    def test_failed_index_keeps_the_old_one(self):
        server = self.start_indexed()
        before = server.read("files.index")
        os.rename(server.path("files"), server.path("unmounted"))
        server.send_signal(signal.SIGUSR2)
        server.wait_log("keeping the old index")
        self.assertEqual(before, server.read("files.index"))
        self.assertFalse(os.path.exists(server.path("files.index~")))
        os.rename(server.path("unmounted"), server.path("files"))
        self.assertIn("/readme.txt", self.login(server).search("readme"))

    def test_reload_during_indexing(self):
        files = {"files/many/%04d" % number: "" for number in range(3000)}
        server = self.start_indexed(files={**files, "other/new.txt": ""})
        server.send_signal(signal.SIGUSR2)
        server.wait_log("Indexing files", count=2, timeout=120)
        server.settings["files"] = "other"
        server.write_config()
        server.send_signal(signal.SIGHUP)
        guest = self.login(server)
        wait_until(lambda: "/new.txt" in guest.search("new"), timeout=120)
        self.assertEqual({}, guest.search("0001"))

    def test_reload_after_indexing(self):
        """A new files folder gets a new index; the old one would show the names of the old folder."""
        server = self.start_indexed(files={"files/ancient.txt": "", "other/new.txt": ""})
        guest = self.login(server)
        self.assertEqual(["/ancient.txt"], list(guest.search("ancient")))
        server.settings["files"] = "other"
        server.write_config()
        server.send_signal(signal.SIGHUP)
        wait_until(lambda: "/new.txt" in guest.search("new"), timeout=120)
        self.assertEqual({}, guest.search("ancient"))
