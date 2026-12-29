"""Kicking, temporary bans and the banlist."""

import os
import time

import client
import system
from harness import DaemonTestCase


class BanTest(DaemonTestCase):
    def assert_banned(self, server):
        with server.connect() as connection:
            connection.request("HELLO", reply=511)
            connection.wait_closed()

    def test_banlist(self):
        server = self.start_server()
        for pattern in ("127.0.0.1", "127.0.0.*", "127.*.*.*", "127.0.0.0/8", "127.0.0.0/255.0.0.0"):
            with self.subTest(pattern):
                # The file is read at every connection.
                server.write("banlist", "# comment\n\n10.0.0.1\n%s\n" % pattern)
                self.assert_banned(server)
        for pattern in ("127.0.0.2", "10.*.*.*", "128.0.0.0/8", "#127.0.0.1", "nonsense"):
            with self.subTest(pattern):
                server.write("banlist", pattern + "\n")
                with server.connect() as connection:
                    connection.hello()
        self.assert_alive(server)

    def test_default_banlist(self):
        server = self.start_server({"banlist": None}, files={"banlist": "127.0.0.1\n"})
        self.assert_banned(server)

    def test_missing_banlist(self):
        """No file is the same as an empty one, and bans still work."""
        for name in (None, "missing", ""):
            with self.subTest(name):
                server = self.start_server({"banlist": name})
                os.remove(server.path("banlist"))
                admin, victim = self.login(server, "admin"), self.login(server)
                self.assertNotIn("Error: ", server.log())
                admin.send("BAN", victim.uid, "")
                victim.wait_closed()
                self.assert_banned(server)

    def test_banlist_created_later(self):
        server = self.start_server()
        os.remove(server.path("banlist"))
        self.assert_alive(server)
        server.write("banlist", "127.0.0.1\n")
        self.assert_banned(server)

    def test_unreadable_banlist(self):
        """Logged once, not at each connection, and again after it could be read."""
        for name, message in (("folder", "Could not read folder: Is a directory"),
                              ("denied", "Could not read denied: Permission denied")):
            with self.subTest(name):
                server = self.start_server({"banlist": name}, files={"denied": ""})
                os.mkdir(server.path("folder"))
                system.chmod(server.path("denied"), 0)
                for _ in range(3):
                    self.assert_alive(server)
                self.assertEqual(1, server.log().count(message), server.log_tail())
                os.rename(server.path(name), server.path("moved"))
                server.write(name, "127.0.0.1\n")
                self.assert_banned(server)
                os.remove(server.path(name))
                os.rename(server.path("moved"), server.path(name))
                self.assert_alive(server)
                self.assertEqual(2, server.log().count(message), server.log_tail())

    def test_default_ban_time(self):
        """Without a duration, a temporary ban must not end at once."""
        server = self.start_server({"ban time": None})
        admin, victim = self.login(server, "admin"), self.login(server)
        admin.send("BAN", victim.uid, "")
        victim.wait_closed()
        self.assert_banned(server)

    def test_kick(self):
        server = self.start_server()
        admin, victim, other = self.login(server, "admin"), self.login(server), self.login(server)
        admin.send("KICK", victim.uid, "go away")
        expected = [str(victim.uid), str(admin.uid), "go away"]
        self.assertEqual(expected, admin.wait_for(306).fields)
        self.assertEqual(expected, other.wait_for(306).fields)
        self.assertIn(client.Message(306, expected), victim.wait_closed())
        self.assertNotIn(victim.uid, other.users())
        self.login(server)

    def test_ban_expires(self):
        server = self.start_server({"ban time": 2})
        admin, victim = self.login(server, "admin"), self.login(server)
        started = time.monotonic()
        admin.send("BAN", victim.uid, "be gone")
        expected = [str(victim.uid), str(admin.uid), "be gone"]
        self.assertEqual(expected, admin.wait_for(307).fields)
        self.assertIn(client.Message(307, expected), victim.wait_closed())
        self.assert_banned(server)
        self.assertEqual([321], admin.codes("NEWS"), "the ban affects a user who is logged in")
        time.sleep(max(0.0, started + 3.0 - time.monotonic()))
        self.assert_alive(server)

    def test_ban_twice(self):
        """wd_tempban_expire_timer (banlist.c) uses the first ban of the address, which the second one has freed."""
        server = self.start_server({"ban time": 2})
        self.require_sanitizer(server)
        admin, first, second = self.login(server, "admin"), self.login(server), self.login(server)
        for victim in (first, second):
            admin.send("BAN", victim.uid, "")
            victim.wait_closed()
        time.sleep(3)
        self.assert_alive(server)

    def test_cannot_be_kicked(self):
        server = self.start_server(moderator={"kick_users": 1, "ban_users": 1})
        admin, moderator = self.login(server, "admin"), self.login(server, "moderator")
        self.assert_error(515, moderator, "KICK", admin.uid, "x")
        self.assert_error(515, moderator, "BAN", admin.uid, "x")
        admin.sync()

    def test_unknown_uid(self):
        admin = self.login(self.start_server(), "admin")
        for uid in (0, 4711, "x"):
            self.assert_error(512, admin, "KICK", uid, "x")
            self.assert_error(512, admin, "BAN", uid, "x")
