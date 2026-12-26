"""Clients that use what they may do to the disadvantage of others."""

import os
import threading
import time

import client
from harness import DaemonTestCase, account_line, group_fields, user_fields, wait_until

PRIVATE_CHATS = 16
PENDING_CONNECTIONS = 50
MAX_TEXT = 65536


class DaemonAbuseTest(DaemonTestCase):
    # Chats

    def test_private_chats_are_limited(self):
        server = self.start_server()
        first, second = self.login(server), self.login(server)
        chats = [first.request("PRIVCHAT", reply=330).fields[0] for _ in range(PRIVATE_CHATS)]
        self.assert_error(500, first, "PRIVCHAT")
        invited = second.request("PRIVCHAT", reply=330).fields[0]
        self.assert_error(500, first, "JOIN", invited)
        first.exchange("LEAVE", chats[0])
        self.assertEqual([], first.codes("JOIN", invited))
        self.assertIn(first.uid, second.users(invited))
        self.assert_error(500, first, "PRIVCHAT")

    def test_long_texts_are_refused(self):
        server = self.start_server()
        sender, recipient = self.login(server), self.login(server)
        for command, target in (("MSG", recipient.uid), ("SAY", 1), ("ME", 1)):
            with self.subTest(command):
                self.assert_error(542 if client.TAGGED else 500, sender, command, target, "x" * (MAX_TEXT + 1))
                sender.send(command, target, "x" * MAX_TEXT)
                self.assertEqual("x" * MAX_TEXT, recipient.wait_for(300, 301, 305).fields[-1])
                sender.sync()

    def test_flood_slows_down_the_sender(self):
        """Not the recipient but the sender has to pay for it, and nobody else."""
        server = self.start_server()
        recipient, sender, other = self.login(server), self.login(server), self.login(server)
        count = 100
        thread = threading.Thread(target=lambda: [sender.send("MSG", recipient.uid, "x" * 60000) for _ in range(count)])
        thread.start()
        self.addCleanup(thread.join)
        time.sleep(3)
        started = time.monotonic()
        other.send("SAY", 1, "hello")
        other.sync()
        self.assertLess(time.monotonic() - started, 4)
        for _ in range(count):
            recipient.wait_for(305)
        self.assertNotIn("Too many messages", server.read("daemon.log"))

    def test_recipient_who_never_reads_is_disconnected(self):
        server = self.start_server()
        recipient, senders = self.login(server), [self.login(server) for _ in range(8)]
        # Up to 4 MB wait in the server, and Linux takes more than 2 MB on top of that for a local connection.
        for _ in range(20):
            for sender in senders:
                sender.send("MSG", recipient.uid, "x" * MAX_TEXT)
        server.wait_log("Too many messages waiting")
        self.assert_alive(server)

    # Connections

    def test_connections_without_login_are_limited(self):
        server = self.start_server({"client connections": 200})
        users = [self.login(server) for _ in range(PENDING_CONNECTIONS + 2)]
        pending = [self.connect(server) for _ in range(PENDING_CONNECTIONS)]
        with self.assertRaises((OSError, client.ProtocolError)):
            self.connect(server).hello()
        server.wait_log("are not logged in")
        users[0].sync()
        pending[0].login()
        self.login(server)
        for connection in pending[1:3]:
            connection.close()
        wait_until(lambda: server.read("daemon.log").count("Disconnect from") >= 2)
        self.assert_alive(server)

    # Transfers

    def test_transfers_that_are_not_started_lose_their_place(self):
        server = self.start_server({"total downloads": 1, "client downloads": 1},
                                   files={"files/one": "1", "files/two": "2"})
        idle, active = self.login(server), self.login(server)
        for _ in range(3):
            idle.send("GET", "/one", 0)
        idle.wait_for(400)
        idle.sync()
        active.send("GET", "/two", 0)
        active.wait_for(400, timeout=18)

    def test_partial_names_of_reserved_names(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        for name in (".wired", ".WIRED", "._data", ""):
            with self.subTest(name):
                self.assert_error(520, admin, "PUT", "/Uploads/%s.WiredTransfer" % name, 1, client.file_checksum(b"x"))
        admin.upload("/Uploads/.wired.xWiredTransfer", b"x")
        wait_until(lambda: os.path.exists(server.file("Uploads", ".wired.xWiredTransfer")))
        self.assertTrue(os.path.isdir(server.file("Uploads", ".wired")), "the metadata of the folder")
        admin.upload("/Uploads/data.WiredTransfer", b"x")
        wait_until(lambda: os.path.exists(server.file("Uploads", "data")))

    def test_comments_stay_in_the_files_folder(self):
        server = self.start_server(files={"files/one": "1"})
        admin = self.login(server, "admin")
        admin.exchange("COMMENT", "/one", "a comment")
        self.assertEqual("a comment", admin.stat("/one")["comment"])
        self.assertNotIn("Finder", server.read("daemon.log"))

    # Accounts

    def test_limits_of_the_editor(self):
        limits = {"download_speed": 1000, "upload_speed": 1000, "download_limit": 2, "upload_limit": 2}
        rights = {"create_accounts": 1, "edit_accounts": 1}
        group = account_line(group_fields("limited", **limits))
        server = self.start_server(files={"groups": group}, editor={**rights, **limits}, victim=limits)
        editor = self.login(server, "editor")
        for name in limits:
            for value in (0, limits[name] + 1):
                with self.subTest(name, value=value):
                    changed = {**limits, name: value}
                    self.assert_error(516, editor, "EDITUSER", *user_fields("editor", **rights, **changed))
                    self.assert_error(516, editor, "CREATEUSER", *user_fields("new", **changed))
                    self.assert_error(516, editor, "EDITGROUP", *group_fields("limited", **changed))
        self.assertEqual([], editor.codes("EDITUSER", *user_fields("victim", **{**limits, "download_speed": 500})))
        self.assertEqual([], editor.codes("CREATEUSER", *user_fields("member", group="limited")),
                         "the limits of the group count")

    def test_deleting_a_group_that_restricts_its_members(self):
        server = self.start_server(
            files={"groups": account_line(group_fields("weak")) + account_line(group_fields("strong", kick_users=1))},
            deleter={"delete_accounts": 1}, elevated={"delete_accounts": 1, "elevate_privileges": 1},
            restricted={"group": "weak", "ban_users": 1}, member={"group": "strong"})
        before = server.read("users")
        deleter = self.login(server, "deleter")
        self.assert_error(516, deleter, "DELETEGROUP", "weak")
        self.assertEqual(before, server.read("users"))
        self.assertEqual([], deleter.codes("DELETEGROUP", "strong"))
        self.assertEqual([], self.login(server, "admin").codes("DELETEGROUP", "weak"))
