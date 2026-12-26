"""Public and private chat, topics, messages and changes of a user."""

import concurrent.futures

from client import INFO_FIELDS, Message, STATUS_FIELDS, USER_FIELDS, password_hash
from harness import DaemonTestCase, wait_until

UNICODE = "Grüße 你好 \U0001f600"
TOPIC_FIELDS = ("cid", "nick", "login", "ip", "date", "topic")


class ChatTest(DaemonTestCase):
    def pair(self, server=None):
        server = server or self.start_server()
        first, second = self.login(server, "admin"), self.login(server)
        first.wait_for(302, match=lambda message: message.fields[1] == str(second.uid))
        return first, second

    def private_chat(self, owner):
        cid = int(owner.request("PRIVCHAT", reply=330).fields[0])
        self.assertLess(cid, 2 ** 31, "older clients read the id as a signed number")
        return cid

    # Users

    def test_join_and_leave(self):
        server = self.start_server()
        watcher = self.login(server)
        joining = self.connect(server)
        joining.hello()
        joining.send("NICK", UNICODE)
        joining.send("ICON", 42, "aW1hZ2U=")
        joining.send("STATUS", "busy")
        joining.send("USER", "admin")
        joining.request("PASS", password_hash("secret"), reply=201)
        user = watcher.wait_for(302).named(USER_FIELDS)
        self.assertEqual(("1", UNICODE, "admin", "42", "busy", "aW1hZ2U=", "0", "1", "127.0.0.1"),
                         tuple(user[name] for name in ("cid", "nick", "login", "icon", "status", "image", "idle",
                                                       "admin", "ip")))
        self.assertEqual(user, watcher.users()[int(user["uid"])])
        joining.close()
        self.assertEqual(["1", user["uid"]], watcher.wait_for(303).fields)
        self.assertEqual([watcher.uid], list(watcher.users()))

    def test_changes_are_broadcast(self):
        admin, guest = self.pair()
        for command, value, field in (("NICK", UNICODE, "nick"), ("STATUS", "away", "status"), ("ICON", "7", "icon")):
            guest.send(command, value)
            change = admin.wait_for(304).named(STATUS_FIELDS)
            self.assertEqual((str(guest.uid), value), (change["uid"], change[field]))
            guest.wait_for(304)
            self.assertEqual([], guest.exchange(command, value), "%s without a change" % command)
        guest.send("ICON", 7, "bmV3")
        self.assertEqual([str(guest.uid), "bmV3"], admin.wait_for(340).fields)

    def test_info(self):
        server = self.start_server()
        admin, guest = self.pair(server)
        with self.connect(server) as other:
            other.login(version="Wired Client/1.5 (Mac OS X; 10.6; i386)")
            info = admin.info(other.uid)
            self.assertEqual(set(INFO_FIELDS), set(info))
            self.assertEqual(("guest", "guest", "127.0.0.1", "Wired Client/1.5 (Mac OS X; 10.6; i386)"),
                             (info["nick"], info["login"], info["ip"], info["version"]))
            self.assertEqual(other.socket.cipher()[0], info["cipher"])
            self.assertGreaterEqual(int(info["bits"]), 128)
            self.assertEqual(("", ""), (info["downloads"], info["uploads"]))
        self.assert_error(512, admin, "INFO", 4711)
        self.assertEqual(str(guest.uid), guest.info(guest.uid)["uid"])

    # Public chat

    def test_say_and_me(self):
        admin, guest = self.pair()
        for command, code in (("SAY", 300), ("ME", 301)):
            guest.send(command, 1, UNICODE)
            for connection in (admin, guest):
                self.assertEqual(["1", str(guest.uid), UNICODE], connection.wait_for(code).fields)

    def test_lines_are_sent_separately(self):
        self.require_plain_sessions("extended ones must not send CR or an empty text")
        guest = self.login(self.start_server())
        messages = guest.exchange("SAY", 1, "one\r\ntwo\n\nthree")
        self.assertEqual(["one", "two", "three"], [message.fields[2] for message in messages])
        self.assertEqual([], guest.exchange("SAY", 1, ""))

    def test_simultaneous_logins(self):
        """Everybody learns about everybody, from the list or from the announcement."""
        server = self.start_server()

        def login(_number):
            guest = self.login(server)
            return guest, set(guest.users())

        for _ in range(15):
            with concurrent.futures.ThreadPoolExecutor(8) as pool:
                guests = list(pool.map(login, range(8)))
            for guest, listed in guests:
                guest.request("PING", reply=202)
                announced = {int(message.fields[1]) for message in guest.pending if message.code == 302}
                self.assertLessEqual({other.uid for other, _ in guests}, listed | announced)
            for guest, _ in guests:
                guest.close()

    def test_long_message(self):
        admin, guest = self.pair()
        line = "x" * 65000
        guest.send("SAY", 1, line)
        self.assertEqual(line, admin.wait_for(300).fields[2])

    def test_unknown_chat(self):
        guest = self.login(self.start_server())
        for command in (("SAY", 99, "x"), ("ME", 99, "x"), ("WHO", 99), ("JOIN", 99), ("LEAVE", 99), ("LEAVE", 1),
                        ("TOPIC", 99, "x"), ("DECLINE", 99), ("INVITE", guest.uid, 99)):
            with self.subTest(command):
                self.assertEqual([], guest.exchange(*command))
        self.assertIn(guest.uid, guest.users())

    def test_topic(self):
        server = self.start_server()
        admin, guest = self.pair(server)
        admin.send("TOPIC", 1, UNICODE)
        for connection in (admin, guest, self.login(server)):
            topic = connection.wait_for(341).named(TOPIC_FIELDS)
            self.assertEqual(("1", "admin", "admin", "127.0.0.1", UNICODE),
                             (topic["cid"], topic["nick"], topic["login"], topic["ip"], topic["topic"]))

    def test_broadcast(self):
        admin, guest = self.pair()
        admin.send("BROADCAST", UNICODE)
        for connection in (admin, guest):
            self.assertEqual([str(admin.uid), UNICODE], connection.wait_for(309).fields)

    # Messages

    def test_message(self):
        server = self.start_server()
        admin, guest = self.pair(server)
        third = self.login(server)
        third.sync()
        self.assertEqual([], guest.exchange("MSG", admin.uid, UNICODE + "\nline 2"))
        self.assertEqual([str(guest.uid), UNICODE + "\nline 2"], admin.wait_for(305).fields)
        self.assertEqual([], third.sync())
        guest.send("MSG", guest.uid, "to myself")
        self.assertEqual("to myself", guest.wait_for(305).fields[1])
        self.assert_error(512, guest, "MSG", 4711, "x")

    # Private chat

    def test_private_chat(self):
        server = self.start_server()
        admin, guest = self.pair(server)
        outsider = self.login(server)
        cid = self.private_chat(admin)
        self.assertNotEqual(1, cid)

        admin.send("INVITE", guest.uid, cid)
        self.assertEqual([str(cid), str(admin.uid)], guest.wait_for(331).fields)
        guest.send("JOIN", cid)
        self.assertEqual([str(cid), str(guest.uid)], admin.wait_for(
            302, match=lambda message: message.fields[0] == str(cid)).fields[:2])
        self.assertEqual({admin.uid, guest.uid}, set(guest.users(cid)))

        guest.send("TOPIC", cid, "secret topic")        # needs no privilege in a private chat
        self.assertEqual("secret topic", admin.wait_for(341).fields[-1])
        guest.send("SAY", cid, "secret")
        self.assertEqual([str(cid), str(guest.uid), "secret"], admin.wait_for(300).fields)

        for command in (("SAY", cid, "x"), ("ME", cid, "x"), ("WHO", cid), ("TOPIC", cid, "x"),
                        ("INVITE", guest.uid, cid)):
            with self.subTest("outsider", command=command[0]):
                self.assertEqual([], outsider.exchange(*command))
        admin.pending.clear()
        self.assertEqual([], admin.sync())

        guest.send("LEAVE", cid)
        self.assertEqual([str(cid), str(guest.uid)], admin.wait_for(303).fields)
        self.assertEqual({admin.uid}, set(admin.users(cid)))
        self.assertEqual(3, len(admin.users()), "leaving a private chat must not affect the public one")

    def test_decline(self):
        admin, guest = self.pair()
        cid = self.private_chat(admin)
        admin.send("INVITE", guest.uid, cid)
        guest.wait_for(331)
        guest.send("DECLINE", cid)
        self.assertEqual([str(cid), str(guest.uid)], admin.wait_for(332).fields)

    def test_private_chat_ends_with_its_last_user(self):
        server = self.start_server()
        admin, guest = self.pair(server)
        cid = self.private_chat(admin)
        self.assertEqual([], admin.exchange("LEAVE", cid))
        self.assertEqual([], admin.exchange("JOIN", cid))

        cid = self.private_chat(admin)
        guest.send("JOIN", cid)
        self.assertEqual({admin.uid, guest.uid}, set(guest.users(cid)))
        admin.close()
        wait_until(lambda: set(guest.users(cid)) == {guest.uid})
        self.assert_alive(server)

    def test_outsider_cannot_leave_private_chat(self):
        """wd_cmd_leave (commands.c) announces the departure of a user who is not in the chat."""
        admin, guest = self.pair()
        cid = self.private_chat(admin)
        guest.exchange("LEAVE", cid)
        self.assertNotIn(Message(303, [str(cid), str(guest.uid)]), admin.sync())
