"""Handshake, login and the state a connection must be in for a command."""

import base64
import datetime
import os
import re
import socket

import client
from harness import ALL_PRIVILEGES, DaemonTestCase, PRIVILEGES, VERSION, wait_until


class LoginTest(DaemonTestCase):
    def test_hello(self):
        fields = self.connect(self.start_server()).hello().fields
        self.assertEqual(7, len(fields))
        version, protocol, name, description, started, files, size = fields
        self.assertRegex(version, r"^Wired/%s \(.*\)" % re.escape(VERSION))
        self.assertEqual(("1.1", "Test Server", "Integration test"), (protocol, name, description))
        age = datetime.datetime.now(datetime.timezone.utc) - datetime.datetime.fromisoformat(started)
        self.assertLess(abs(age.total_seconds()), 60)
        self.assertTrue(files.isdigit() and size.isdigit())

    def test_guest(self):
        connection = self.connect(self.start_server()).login()
        self.assertGreater(connection.uid, 0)
        self.assertIn(connection.uid, connection.users())

    def test_password(self):
        connection = self.connect(self.start_server()).login("admin", "secret")
        self.assertEqual("1", connection.users()[connection.uid]["admin"])

    def test_wrong_password_then_right_one(self):
        connection = self.connect(self.start_server())
        connection.hello()
        connection.send("USER", "admin")
        for wrong in ("", "secret", client.password_hash("Secret"), client.password_hash("secret").upper()):
            self.assert_error(510, connection, "PASS", wrong)
        self.assertEqual([], connection.codes("NEWS"), "logged in with a wrong password")
        connection.request("PASS", client.password_hash("secret"), reply=201)

    def test_unknown_user(self):
        connection = self.connect(self.start_server())
        connection.hello()
        for name in ("nobody", "", "#", "GUEST"):
            with self.subTest(name):
                with self.connect(self.daemons[0]) as connection:
                    connection.hello()
                    connection.send("USER", name)
                    self.assert_error(510, connection, "PASS", "")

    def test_ping_before_hello(self):
        self.assertEqual("Pong", self.connect(self.start_server()).request("PING", reply=202).fields[0])

    def test_commands_are_ignored_before_login(self):
        server = self.start_server()
        connection = self.connect(server)
        for state in ("connected", "said hello", "gave user"):
            if state == "said hello":
                connection.hello()
            elif state == "gave user":
                connection.send("USER", "admin")
            for command in (("NEWS",), ("LIST", "/"), ("WHO", 1), ("GET", "/readme.txt", 0), ("PRIVILEGES",),
                            ("SAY", 1, "x"), ("DELETE", "/readme.txt"), ("CREATEUSER", "x"), ("BANNER",)):
                with self.subTest(state=state, command=command[0]):
                    self.assertEqual([], connection.codes(*command))
        with open(server.file("readme.txt"), "rb") as file:
            self.assertEqual(b"Hello, Wired\n", file.read())

    def test_pass_needs_user(self):
        connection = self.connect(self.start_server())
        self.assertEqual([], connection.codes("PASS", ""))
        connection.hello()
        self.assertEqual([], connection.codes("PASS", ""))

    def test_second_login_is_ignored(self):
        connection = self.connect(self.start_server()).login()
        self.assertEqual([], connection.codes("HELLO"))
        self.assertEqual([], connection.codes("USER", "admin"))
        self.assertEqual([], connection.codes("PASS", client.password_hash("secret")))
        self.assertEqual("guest", connection.users()[connection.uid]["login"])

    def test_unknown_command_and_missing_arguments(self):
        connection = self.connect(self.start_server()).login("admin", "secret")
        self.assert_error(501, connection, "NOSUCHCOMMAND", "x")
        self.assert_error(501, connection, "AAA")
        self.assert_error(501, connection, "ZZZ")
        self.assert_error(503, connection, "LIST")
        self.assert_error(503, connection, "MOVE", "/readme.txt")

    def test_commands_ignore_case(self):
        self.connect(self.start_server()).request("hello", reply=200)

    def test_uids_are_unique(self):
        server = self.start_server()
        self.assertEqual(5, len({self.login(server).uid for _ in range(5)}))

    def test_privileges_reply(self):
        server = self.start_server()
        guest = self.login(server).request("PRIVILEGES", reply=602).named(PRIVILEGES)
        self.assertEqual({"get_user_info", "post_news", "download", "upload"},
                         {name for name, value in guest.items() if value == "1"})
        admin = self.login(server, "admin").request("PRIVILEGES", reply=602).named(PRIVILEGES)
        self.assertEqual(set(ALL_PRIVILEGES), {name for name, value in admin.items() if value == "1"})

    def test_banner(self):
        self.assertEqual([""], self.login(self.start_server()).request("BANNER", reply=203).fields)
        image = bytes(range(256)) * 20
        server = self.start_server({"banner": "banner.png"}, files={"banner.png": image})
        reply = self.login(server).request("BANNER", reply=203)
        self.assertEqual(image, base64.b64decode("".join(reply.fields)))

    def test_status_file(self):
        server = self.start_server()
        # The server accepts connections before it writes the file for the first time.
        wait_until(lambda: os.path.exists(server.path("wired.status")))
        self.assertEqual(0, server.status()["users"])
        connections = [self.login(server) for _ in range(3)]
        self.assertEqual((3, 3), (server.status()["users"], server.status()["total_users"]))
        connections[0].close()
        wait_until(lambda: server.status()["users"] == 2)
        self.assertEqual(3, server.status()["total_users"])

    def test_ports(self):
        """The server listens on the control port and on the next one for transfers, and only on its address."""
        server = self.start_server()
        for port in (server.port, server.port + 1):
            socket.create_connection(("127.0.0.1", port), 5).close()
        self.assert_alive(server)
