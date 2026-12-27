"""The setting "legacy tls", with which the original clients from 2011 can connect."""

import os
import socket
import ssl
import struct

import client
from fakeserver import FakeServer
from harness import DaemonTestCase, account_line, group_fields, user_fields, wait_until
from test_compat import OLD_CIPHERS, weak_context

# Those of the original programs, which only know TLS 1.0.
ORIGINAL_CIPHERS = ("ALL:!LOW:!EXP:!MD5", "RC4:ALL:!LOW:!EXP:!MD5", "NULL:RC4:ALL:!LOW:!EXP:!MD5", OLD_CIPHERS)

SSL3, TLS1, TLS1_1 = 0x300, 0x301, 0x302
AES256_SHA, DHE_RSA_AES256_SHA, FALLBACK_SCSV = 0x35, 0x39, 0x5600
ALERT, HANDSHAKE = 21, 22
HANDSHAKE_FAILURE, INAPPROPRIATE_FALLBACK = 40, 86

WARNING = '"legacy tls" is on'


def original_context(ciphers=OLD_CIPHERS):
    return weak_context(ciphers, ssl.TLSVersion.TLSv1)


def answer_to_hello(port, version, *suites):
    """Send the greeting of a client that current versions of OpenSSL can't imitate. Returns the kind of the answer,
    and which alert it is."""
    hello = (struct.pack(">H", version) + os.urandom(32) + b"\0"
             + struct.pack(">H", 2 * len(suites)) + b"".join(struct.pack(">H", suite) for suite in suites) + b"\1\0")
    message = b"\1" + struct.pack(">I", len(hello))[1:] + hello
    with socket.create_connection(("127.0.0.1", port), client.TIMEOUT) as connection:
        connection.sendall(struct.pack(">BHH", HANDSHAKE, version, len(message)) + message)
        answer = connection.recv(7, socket.MSG_WAITALL)
    return answer[0], answer[6] if answer[0] == ALERT else None


class LegacyTLSTest(DaemonTestCase):
    def ports(self, server, tracker):
        return server.port, server.port + 1, tracker.port

    def start_both(self, legacy="yes", **settings):
        return (self.start_server({"legacy tls": legacy, **settings}), self.start_tracker({"legacy tls": legacy}))

    def assert_original_client_refused(self, port):
        with self.assertRaises((ssl.SSLError, ConnectionError)):
            client.Connection(port, context=original_context()).close()

    def login_lines(self, server):
        return [line[line.index("Login from"):] for line in server.log().splitlines() if "Login from" in line]

    def test_off_by_default(self):
        server, tracker = self.start_server(), self.start_tracker()
        for port in self.ports(server, tracker):
            self.assert_original_client_refused(port)
        for daemon in (server, tracker):
            self.assertNotIn(WARNING, daemon.log())

    def test_session_and_transfers(self):
        data = os.urandom(3 * 1024 * 1024 + 17)
        server = self.start_server({"legacy tls": "yes"})
        for ciphers in ORIGINAL_CIPHERS:
            with self.subTest(ciphers):
                with server.connect(context=original_context(ciphers)) as guest:
                    guest.login()
                    self.assertEqual("TLSv1", guest.socket.version())
                    path = "/Uploads/%d.bin" % ORIGINAL_CIPHERS.index(ciphers)
                    guest.upload(path, data)
                    self.assertEqual(data, guest.download(path))
        self.assertEqual(1, server.log().count(WARNING))
        self.assert_alive(server)

    def test_tracker(self):
        """An original server registers, and an original client reads the list."""
        tracker = self.start_tracker({"legacy tls": "yes"})
        with tracker.connect(context=original_context()) as server:
            server.request("HELLO", reply=200)
            server.request("REGISTER", "Chat", "wired://127.0.0.1/", "Old Server", 1000, "From 2011", reply=700)
        with tracker.connect(context=original_context()) as connection:
            connection.request("HELLO", reply=200)
            servers, _ = connection.request_list("SERVERS", item=720, end=721)
        self.assertEqual(["Old Server"], [item.named(client.TRACKER_FIELDS)["name"] for item in servers])
        self.assertEqual(2, tracker.log().count("Connect from 127.0.0.1 over the outdated TLSv1\n"))
        self.assertEqual(1, tracker.log().count(WARNING))
        with tracker.connect() as connection:
            connection.request("HELLO", reply=200)
        self.assertEqual(2, tracker.log().count("over the outdated"))
        tracker.check()

    def test_cipher_settings(self):
        """No list of the administrator leaves the original clients without a suite."""
        for ciphers in ("HIGH", OLD_CIPHERS, "ECDHE+AESGCM", "NULL"):
            with self.subTest(ciphers):
                server = self.start_server({"legacy tls": "yes", "control cipher": ciphers,
                                            "transfer cipher": ciphers})
                tracker = self.start_tracker({"legacy tls": "yes", "cipher": ciphers})
                for port in self.ports(server, tracker):
                    client.Connection(port, context=original_context()).close()

    def test_weak_connections_are_refused(self):
        for port in self.ports(*self.start_both()):
            with self.subTest(port):
                self.assertEqual((HANDSHAKE, None), answer_to_hello(port, TLS1, DHE_RSA_AES256_SHA))
                self.assertEqual((ALERT, HANDSHAKE_FAILURE), answer_to_hello(port, TLS1, AES256_SHA))
                self.assertEqual((ALERT, HANDSHAKE_FAILURE), answer_to_hello(port, SSL3, DHE_RSA_AES256_SHA))
                for version in (TLS1, TLS1_1):
                    self.assertEqual((ALERT, INAPPROPRIATE_FALLBACK),
                                     answer_to_hello(port, version, DHE_RSA_AES256_SHA, FALLBACK_SCSV))
                for ciphers in ("eNULL", "aNULL", "kRSA"):
                    for version in (ssl.TLSVersion.TLSv1, ssl.TLSVersion.TLSv1_2):
                        with self.assertRaises((ssl.SSLError, ConnectionError)):
                            client.Connection(port, context=weak_context(ciphers, version)).close()

    def test_current_clients_get_the_same(self):
        """Also those that would accept something weaker."""
        def results(daemons):
            for port in self.ports(*daemons):
                for version in (ssl.TLSVersion.TLSv1_2, ssl.TLSVersion.TLSv1_3):
                    context = weak_context("ALL", ssl.TLSVersion.TLSv1)
                    context.maximum_version = version
                    with client.Connection(port, context=context) as connection:
                        yield connection.socket.version(), connection.socket.cipher()

        off, on = list(results(self.start_both("no"))), list(results(self.start_both()))
        self.assertEqual(["TLSv1.2", "TLSv1.3"] * 3, [version for version, _ in on])
        self.assertEqual(off, on)

    def test_reload(self):
        server, tracker = self.start_both("no")
        connections = []
        for daemon in (server, tracker):
            self.reload(daemon, legacy_tls="yes")
            daemon.wait_log(WARNING)
        for port in self.ports(server, tracker):
            connections.append(client.Connection(port, context=original_context()))
            self.addCleanup(connections[-1].close)
        for daemon in (server, tracker):
            self.reload(daemon, legacy_tls="yes", name="Renamed")
            with daemon.connect() as connection:
                wait_until(lambda: connection.request("HELLO", reply=200).fields[2] == "Renamed")
            self.assertEqual(1, daemon.log().count(WARNING))
            self.reload(daemon, legacy_tls=None, name="Renamed again")
            with daemon.connect() as connection:
                wait_until(lambda: connection.request("HELLO", reply=200).fields[2] == "Renamed again")
        for port in self.ports(server, tracker):
            wait_until(lambda: self.is_refused(port))
        # Who is connected stays.
        connections[0].request("HELLO", reply=200)
        connections[2].request("HELLO", reply=200)
        self.assert_alive(server)
        tracker.check()

    def is_refused(self, port):
        try:
            client.Connection(port, context=original_context()).close()
        except (ssl.SSLError, ConnectionError):
            return True
        return False

    def test_log_of_logins(self):
        """It names the version, and whether the account can administer the server, also through its group."""
        client.require_openssl()
        server = self.start_server({"legacy tls": "yes"}, files={
            "groups": account_line(group_fields("Moderators", kick_users=1)),
            "users": account_line(user_fields("admin", "secret", create_accounts=1))
                     + account_line(user_fields("moderator", "secret", "Moderators"))
                     + account_line(user_fields("guest"))})
        old, administrator = " over the outdated TLSv1", ", the account can administer the server"
        for name, password, suffix in (("admin", "secret", old + administrator),
                                       ("moderator", "secret", old + administrator), ("guest", "", old)):
            with self.subTest(name):
                with server.connect(context=original_context()) as connection:
                    connection.login(name, password)
                self.assertRegex(self.login_lines(server)[-1], "^Login from .* succeeded%s$" % suffix)
                with server.connect() as connection:
                    connection.login(name, password)
                self.assertRegex(self.login_lines(server)[-1], "^Login from .* succeeded$")
        self.assertEqual(6, len(self.login_lines(server)))

    def test_registration_never_uses_it(self):
        """The server itself does not connect to a tracker that only knows TLS 1.0."""
        old_tracker = FakeServer(legacy=True)
        self.addCleanup(old_tracker.close)
        old_tracker.context.maximum_version = ssl.TLSVersion.TLSv1
        client.Connection(old_tracker.port, context=original_context()).close()
        server = self.start_server({"legacy tls": "yes", "register": "yes",
                                    "tracker": "wiredtracker://127.0.0.1:%d/" % old_tracker.port})
        server.wait_log("Could not connect to tracker 127.0.0.1")
        self.assert_alive(server)
