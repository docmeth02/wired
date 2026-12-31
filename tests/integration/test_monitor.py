"""Wired 1.2: who is online with all transfers, and bans that can be seen and lifted (RFC 4, section 10.11)."""

import datetime
import sqlite3
import time

import client
from harness import ALL_PRIVILEGES, wait_until
from test_rights import RightsTestCase
from test_transfers import SLOW, SLOW_SIZE

MONITOR_ONLY = "x1 draft=1 monitor=1"
ADDRESS = "127.0.0.1"


def seconds(string):
    return datetime.datetime.fromisoformat(string).timestamp()


class MonitorTestCase(RightsTestCase):
    def session(self, server, name="admin", password=None, **options):
        password = ("secret" if name == "admin" else "") if password is None else password
        return self.extended(server, name, password, extension=MONITOR_ONLY, **options)

    def assert_refused(self, code, connection, *command):
        result = connection.run(*command)
        self.assertEqual((code, []), (result.code, result.messages), command)


class MonitorTest(MonitorTestCase):
    def monitor(self, connection):
        """The users by their ids, each with the message and those of the transfers."""
        result = connection.run("MONITOR")
        self.assertEqual(0, result.code)
        self.totals = result.attributes
        users = {}
        for message in result.messages:
            uid = int(message.fields[0])
            if message.code == 660:
                self.assertNotIn(uid, users)
                users[uid] = (message, [])
                last = uid
            elif message.code == 661:
                self.assertEqual(last, uid)
                users[uid][1].append(message)
        return users

    def transfers(self, connection, user):
        return {message.fields[2]: message for message in self.monitor(connection)[user.uid][1]}

    def test_users(self):
        started = time.time()
        server = self.start_server()
        guest, admin = self.login(server), self.session(server)
        with server.connect() as connection:
            connection.hello()
            users = self.monitor(admin)
        self.assertEqual({guest.uid, admin.uid}, set(users))
        for message, transfers in users.values():
            self.assertEqual([], transfers)
            for string in message.fields[1:3]:
                self.assertTrue(started - 2 <= seconds(string) <= time.time() + 1, string)
        self.assertEqual({"since", "logins", "downloads", "uploads", "sent", "received"}, set(self.totals))
        self.assertEqual("2", self.totals["logins"])
        self.assertTrue(started - 2 <= seconds(self.totals["since"]) <= time.time() + 1)

    def test_totals(self):
        server = self.start_server(files={"files/x": b"12345"})
        guest, admin = self.login(server), self.session(server)
        guest.download("/x")
        guest.download("/x")
        self.login(server, "admin", "secret").upload("/y", b"123")
        self.monitor(admin)
        wait_until(lambda: self.monitor(admin) and self.totals["uploads"] == "1")
        self.assertEqual(["2", "1", "10", "3"], [self.totals[name] for name in ("downloads", "uploads", "sent", "received")])

    def test_idle_time_stays(self):
        server = self.start_server()
        admin = self.session(server)
        before = self.monitor(admin)[admin.uid][0].fields[2]
        time.sleep(2)
        self.assertEqual(before, self.monitor(admin)[admin.uid][0].fields[2])

    def test_idle_time_and_set_clock(self):
        """Only what a user does counts, whatever happens to the clock. The dates are those of the clock as it is now."""
        limits = {600: 1, 1: -2}
        sessions = {}
        for limit, hours in limits.items():
            server = self.start_server({"idle time": limit}, start=False)
            set_clock = self.start_with_clock(server)
            sessions[limit] = (self.session(server), self.login(server, "admin", "secret"))
            set_clock(hours)
        started = time.monotonic()
        admin, watcher = sessions[1]
        wait_until(lambda: watcher.users()[admin.uid]["idle"] == "1", timeout=75)       # the server looks once a minute
        admin, watcher = sessions[600]
        time.sleep(max(0, started + 65 - time.monotonic()))
        self.assertEqual("0", watcher.users()[admin.uid]["idle"])
        for limit, hours in limits.items():
            admin, watcher = sessions[limit]
            watcher.sync()
            now = time.time() + hours * 3600
            for date in (watcher.info(admin.uid)["idle_time"], watcher.info(watcher.uid)["idle_time"]):
                self.assertTrue(now - 120 < seconds(date) < now + 2, date)
            self.assertTrue(now - 120 < seconds(self.monitor(admin)[watcher.uid][0].fields[2]) < now + 2)
            self.assertLess(seconds(watcher.info(admin.uid)["idle_time"]), now - 30)

    def test_transfers(self):
        files = {"files/slow%d.bin" % number: bytes(SLOW_SIZE) for number in range(4)}
        server = self.start_server({"client downloads": 2}, files=files,
                                   slow=dict(ALL_PRIVILEGES, download_speed=SLOW, upload_speed=SLOW))
        slow, admin = self.login(server, "slow"), self.session(server)
        running = slow.start_download("/slow0.bin")
        self.assertTrue(running.read_some(1))
        slow.request("GET", "/slow1.bin", 0, reply=400)
        slow.request("GET", "/slow2.bin", 0, reply=401)
        slow.request("GET", "/slow3.bin", 0, reply=401)
        upload, _ = slow.start_upload("/up.bin", bytes(SLOW_SIZE))
        upload.write(bytes(1000))
        wait_until(lambda: self.transfers(admin, slow)["/up.bin"].attributes.get("transferred", "0") != "0")
        transfers = self.transfers(admin, slow)
        self.assertEqual({"/slow0.bin": ("0", "running"), "/slow1.bin": ("0", "waiting"), "/slow2.bin": ("0", "queued"),
                          "/slow3.bin": ("0", "queued"), "/up.bin": ("1", "running")},
                         {path: (message.fields[1], message.attributes["state"]) for path, message in transfers.items()})
        self.assertEqual({str(SLOW_SIZE)}, {message.fields[3] for message in transfers.values()})
        self.assertEqual({"state", "transferred", "speed"}, set(transfers["/slow0.bin"].attributes))
        self.assertEqual({"state"}, set(transfers["/slow1.bin"].attributes))
        self.assertEqual({"state": "queued", "position": "2"}, transfers["/slow3.bin"].attributes)
        running.close()
        upload.close()
        slow.close()
        wait_until(lambda: slow.uid not in self.monitor(admin))
        self.assert_alive(server)

    def test_drop_boxes(self):
        """Also for a user with a folder of its own, and for one who looks and has another."""
        server = self.start_server({"client downloads": 0}, files={"files/home/box/.wired/type": "3", "files/home/box/x": bytes(9),
                                                                   "files/home/x": bytes(9), "files/home/box/y": bytes(9),
                                                                   "files/home/y": bytes(9), "files/other/box/x": bytes(9)},
                                   home=dict(ALL_PRIVILEGES, files="home"), viewer={"get_user_info": 1},
                                   other={"get_user_info": 1, "files": "other"})
        home, admin = self.login(server, "home"), self.session(server)
        for path in ("/box/x", "/box/y", "/x", "/y"):
            home.request("GET", path, 0, reply=400)
        self.assertEqual({"/box/x", "/box/y", "/x", "/y"}, set(self.transfers(admin, home)))
        for name in ("viewer", "other"):
            with self.subTest(name):
                self.assertEqual({"/x", "/y"}, set(self.transfers(self.session(server, name), home)))

    def test_privilege(self):
        server = self.start_server(nobody={"get_user_info": 0}, viewer={"get_user_info": 1})
        self.monitor(self.session(server, "viewer"))
        self.assert_refused(516, self.session(server, "nobody"), "MONITOR")

    def test_without_the_capability(self):
        server = self.start_server()
        for connection in (self.login(server, "admin", "secret"), self.extended(server, "admin", "secret", extension=client.TAGS_ONLY)):
            for command in (("MONITOR",), ("BANS",), ("LIFTBAN", "1")):
                self.assertEqual([501], connection.codes(*command))

    def test_too_often(self):
        """Together with the other commands to look after the server."""
        server = self.start_server()
        admin = self.session(server)
        codes = [admin.run(("MONITOR", "BANS")[number % 2]).code for number in range(130)]
        self.assertEqual({0, 541}, set(codes))
        self.assertTrue(119 <= codes.count(0) <= 125, codes.count(0))


class BansTest(MonitorTestCase):
    def start_server(self, config=None, **options):
        return super().start_server({**self.BOTH_ADDRESSES, **(config or {})}, **options)

    def session(self, server, name="admin", **options):
        return super().session(server, name, **{"ends": self.OTHER_ADDRESS, **options})

    def query(self, server, sql, *values):
        connection = sqlite3.connect(server.path("database"), timeout=10)
        try:
            with connection:
                return connection.execute(sql, values).fetchall()
        finally:
            connection.close()

    def bans(self, connection):
        result = connection.run("BANS")
        self.assertEqual(0, result.code)
        return [message for message in result.messages if message.code == 662]

    def ban(self, server, by, reason="", name="guest", **options):
        victim = self.login(server, name, nick="Zoë", **options)
        by.send("BAN", victim.uid, reason)
        victim.wait_closed()

    def is_banned(self, server, **options):
        with server.connect(**options) as connection:
            return connection.request("HELLO", reply=(200, 511)).code == 511

    def test_list(self):
        server = self.start_server({"ban time": 100}, moderator={"ban_users": 1, "kick_users": 1})
        admin, moderator = self.session(server), self.session(server, "moderator", nick="Mo")
        self.assertEqual([], self.bans(admin))
        started = time.time()
        self.ban(server, moderator, "a\nb")
        wait_until(lambda: self.bans(admin))
        ban, = self.bans(admin)
        self.assertEqual({"user": "guest", "user-nick": "Zoë", "member": "0", "nick": "Mo", "login": "moderator",
                          "reason": "a\nb", "ip": ADDRESS}, ban.attributes)
        self.assertTrue(started - 2 <= seconds(ban.fields[1]) <= time.time() + 1)
        self.assertEqual(100, seconds(ban.fields[2]) - seconds(ban.fields[1]))
        # Whoever can not see addresses does not get them here either.
        ban, = self.bans(moderator)
        self.assertEqual({"user", "user-nick", "member", "nick", "login", "reason"}, set(ban.attributes))

    def test_lift(self):
        server = self.start_server()
        admin = self.session(server)
        self.ban(server, admin)
        self.assertTrue(self.is_banned(server))
        wait_until(lambda: self.query(server, "SELECT * FROM bans"))
        number = self.bans(admin)[0].fields[0]
        self.assertEqual(0, admin.run("LIFTBAN", number).code)
        self.assertFalse(self.is_banned(server))
        self.assertEqual([], self.bans(admin))
        self.assertEqual([], self.query(server, "SELECT * FROM bans"))
        self.assert_refused(540, admin, "LIFTBAN", number)
        self.assert_refused(540, admin, "LIFTBAN", "99999999999999999999")
        for value in ("x", "-1", ""):
            self.assert_refused(503, admin, "LIFTBAN", value)
        server.restart()
        self.assertFalse(self.is_banned(server))

    def test_restart(self):
        server = self.start_server({"ban time": 1000})
        admin = self.session(server)
        self.ban(server, admin, "why")
        wait_until(lambda: self.query(server, "SELECT * FROM bans"))
        before = [(ban.fields, ban.attributes) for ban in self.bans(admin)]
        for stop in (server.stop, lambda: server.stop(9)):
            stop()
            server.start()
            self.assertTrue(self.is_banned(server))
        # Only somebody with another address could get in now.
        self.query(server, "UPDATE bans SET client = '127.0.0.2'")
        server.restart()
        admin = self.session(server)
        (fields, attributes), = [(ban.fields, ban.attributes) for ban in self.bans(admin)]
        self.assertEqual(before[0][0], fields)
        self.assertEqual({**before[0][1], "ip": "127.0.0.2"}, attributes)
        # The numbers go on.
        self.ban(server, admin)
        wait_until(lambda: len(self.bans(admin)) == 2)
        self.assertEqual(fields[0], self.bans(admin)[0].fields[0])

    def test_expires(self):
        server = self.start_server({"ban time": 2})
        admin = self.session(server)
        self.ban(server, admin)
        wait_until(lambda: self.query(server, "SELECT * FROM bans"))
        server.stop()
        time.sleep(3)
        server.start()
        self.assertFalse(self.is_banned(server))
        self.assertEqual([], self.query(server, "SELECT * FROM bans"))
        admin = self.session(server)
        self.ban(server, admin)
        wait_until(lambda: self.bans(admin))
        wait_until(lambda: not self.bans(admin))
        self.assertFalse(self.is_banned(server))

    def test_again(self):
        """The new ban of an address replaces the old one, also with less time."""
        server = self.start_server({"ban time": 1000})
        admin = self.session(server)
        first, second = self.login(server), self.login(server)
        admin.send("BAN", first.uid, "1")
        first.wait_closed()
        self.reload(server, **{"ban time": 100})
        admin.send("BAN", second.uid, "2")
        second.wait_closed()
        wait_until(lambda: [ban.attributes["reason"] for ban in self.bans(admin)] == ["2"])
        self.assertEqual([("2",)], self.query(server, "SELECT reason FROM bans"))
        self.assertEqual([(100,)], self.query(server, "SELECT expires - time FROM bans"))

    def test_result(self):
        """Tells whether the user was banned, or only disconnected because it has the same address."""
        server = self.start_server()
        admin, near = self.session(server), self.session(server, ends={})
        self.assertEqual({"banned": "0"}, near.run("BAN", self.login(server).uid, "x").attributes)
        self.assertEqual([], self.bans(admin))
        self.assertEqual({"banned": "1"}, admin.run("BAN", self.login(server).uid, "x").attributes)
        self.assertEqual(1, len(self.bans(admin)))
        self.assertEqual({}, admin.run("BAN", 4711, "x").attributes)
        # Not without the capability.
        connection = self.extended(server, "admin", "secret", extension=client.TAGS_ONLY, ends=self.OTHER_ADDRESS)
        result = connection.run("BAN", near.uid, "x")
        self.assertEqual((515, {}), (result.code, result.attributes))
        result = connection.run("BAN", self.login(server, ends=self.OTHER_ADDRESS).uid, "x")
        self.assertEqual((0, {}), (result.code, result.attributes))

    def test_clock_was_set_back(self):
        """A ban never lasts longer than its time, whatever the clock said when it was added."""
        server = self.start_server({"ban time": 100})
        self.ban(server, self.session(server))
        for length, shift in ((100, 86400), (3, 86400), (100, -90)):
            with self.subTest((length, shift)):
                wait_until(lambda: self.query(server, "SELECT * FROM bans"))
                server.stop()
                started = int(time.time())
                self.query(server, "UPDATE bans SET time = ?, expires = ?", started + shift, started + shift + length)
                server.start()
                self.assertTrue(self.is_banned(server))
                ban, = self.bans(self.session(server))
                left = length + min(shift, 0)
                self.assertTrue(started + left - 1 <= seconds(ban.fields[2]) <= time.time() + left + 1, ban.fields)
                self.assertEqual(length, seconds(ban.fields[2]) - seconds(ban.fields[1]))
                if length == 3:
                    wait_until(lambda: not self.is_banned(server))
                    self.assertEqual([], self.bans(self.session(server)))
                    self.assertEqual([], self.query(server, "SELECT * FROM bans"))
                    self.ban(server, self.session(server))

    def test_database_is_busy_at_the_start(self):
        """The bans apply soon after it is not any more, and not only a minute later."""
        server = self.start_server()
        self.ban(server, self.session(server))
        wait_until(lambda: self.query(server, "SELECT * FROM bans"))
        server.stop()
        connection = sqlite3.connect(server.path("database"), isolation_level=None)
        self.addCleanup(connection.close)
        connection.execute("PRAGMA locking_mode = EXCLUSIVE")
        connection.execute("BEGIN EXCLUSIVE")
        server.start()
        self.assertFalse(self.is_banned(server), "nobody can know it")
        connection.execute("COMMIT")
        connection.close()
        wait_until(lambda: self.is_banned(server), timeout=15)

    def test_without_the_database(self):
        """A ban works as before, and is stored as soon as that is possible again."""
        server = self.start_server()
        admin = self.session(server)
        self.query(server, "ALTER TABLE bans RENAME TO moved")
        self.ban(server, admin, "x")
        self.assertTrue(self.is_banned(server))
        wait_until(lambda: self.bans(admin))
        self.assertEqual(0, admin.run("LIFTBAN", self.bans(admin)[0].fields[0]).code)
        self.assertFalse(self.is_banned(server))
        self.query(server, "ALTER TABLE moved RENAME TO bans")
        time.sleep(5.5)         # until the server opens the database again
        self.ban(server, admin, "y")
        wait_until(lambda: self.query(server, "SELECT * FROM bans"))
        self.query(server, "ALTER TABLE bans RENAME TO moved")
        self.assert_refused(500, admin, "LIFTBAN", self.bans(admin)[0].fields[0])
        self.assertTrue(self.is_banned(server), "it would be back after a restart")

        server = self.start_server({"database": "files"})
        admin = self.session(server)
        self.ban(server, admin)
        self.assertTrue(self.is_banned(server))

    def test_hostile_texts(self):
        server = self.start_server()
        admin, plain = self.session(server), self.plain(server, "admin", "secret", ends=self.OTHER_ADDRESS)
        victims = [self.login(server) for _ in range(3)]
        for victim, reason in zip(victims, ("x" * 60000, b"\xff\xfe';--", "a\x1dip=1\x1e\x01")):
            plain.send("BAN", victim.uid, reason)
            victim.wait_closed()
            wait_until(lambda: self.bans(admin))
            ban, = self.bans(admin)
            self.assertEqual(ADDRESS, ban.attributes["ip"])
            self.assertLessEqual(len(ban.attributes["reason"].encode()), 1000)
            self.assertEqual(0, admin.run("LIFTBAN", ban.fields[0]).code)
        self.assert_alive(server)

    def test_permanent_bans_are_not_listed(self):
        server = self.start_server()
        admin = self.session(server)
        server.write("banlist", ADDRESS + "\n")
        self.assertTrue(self.is_banned(server))
        self.assertEqual([], self.bans(admin))

    def test_privilege(self):
        server = self.start_server(moderator={"kick_users": 1, "get_user_info": 1})
        for name in ("moderator", "guest"):
            session = self.session(server, name)
            self.assert_refused(516, session, "BANS")
            self.assert_refused(516, session, "LIFTBAN", "1")
