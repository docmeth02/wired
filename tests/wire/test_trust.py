"""Certificates, passwords and the files in ~/.wire."""

import hashlib
import os
import ssl
import stat
import subprocess
import time

import harness
from hostileserver import HostileServer
from wiretest import OTHER_CERTIFICATE, WireTestCase

SECRETS = ("USER", "PASS", "NICK", "HELLO")


def fingerprint(path):
    with open(path) as file:
        text = file.read()
    start, end = text.index("-----BEGIN CERTIFICATE"), text.index("-----END CERTIFICATE-----") + 25
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(text[start:end])).hexdigest()


class TrustTest(WireTestCase):
    def start_fake(self, **options):
        server = HostileServer(**options)
        self.addCleanup(server.close)
        return server

    def assert_mode(self, name, mode):
        self.assertEqual(mode, stat.S_IMODE(os.stat(self.path(name)).st_mode))

    def test_trust_on_first_use(self):
        server = self.start_server()
        wire = self.start_wire()
        expected = fingerprint(harness.CERTIFICATE)
        self.open(wire, server.port)
        self.assertIn("First connection to 127.0.0.1:%d" % server.port, wire.output)
        self.assertIn(expected, wire.output)
        self.assertEqual("127.0.0.1:%d %s\n" % (server.port, expected), self.read(".wire/certificates").decode())
        self.assert_mode(".wire/certificates", 0o600)
        self.assert_mode(".wire", 0o700)
        wire.quit()
        wire = self.start_wire()
        self.open(wire, server.port)
        self.assertNotIn("First connection", wire.output)
        server.stop()
        wire.expect("Connection to 127.0.0.1 closed")

        server.settings["certificate"] = OTHER_CERTIFICATE
        server.write_config()
        server.start()
        wire.command("/open -l admin -p secret -P %d 127.0.0.1" % server.port)
        wire.expect("has changed, not connecting")
        wire.expect("Trusted:   " + expected)
        wire.expect("Presented: " + fingerprint(OTHER_CERTIFICATE))
        wire.command("/ls")
        wire.expect("Not connected")
        self.assertEqual(0, server.log().count("Login from", server.log().rindex("Listening on")))
        wire.command("/trust")
        wire.expect("Trusting the new certificate of 127.0.0.1:%d" % server.port)
        self.open(wire, server.port)
        self.assertEqual("127.0.0.1:%d %s\n" % (server.port, fingerprint(OTHER_CERTIFICATE)),
                         self.read(".wire/certificates").decode())
        self.assert_mode(".wire/certificates", 0o600)
        wire.command("/trust")
        wire.expect("No certificate has been refused")

    def test_nothing_is_sent_to_an_unknown_certificate(self):
        server = self.start_fake()
        self.write(".wire/certificates", ("# comment\nother:1 ab\n127.0.0.1:%d %s"
                                          % (server.port, "0" * 64)).encode(), 0o644)
        wire = self.start_wire()
        wire.command("/open -l admin -p secret -P %d 127.0.0.1" % server.port)
        wire.expect("has changed, not connecting")
        wire.sync()
        time.sleep(0.2)
        self.assertEqual([], server.received)
        wire.command("/trust")
        wire.expect("Trusting the new certificate")
        self.assertEqual("# comment\nother:1 ab\n127.0.0.1:%d %s\n" % (server.port, fingerprint(harness.CERTIFICATE)),
                         self.read(".wire/certificates").decode())
        self.assert_mode(".wire/certificates", 0o600)

    def test_new_entries_do_not_damage_old_ones(self):
        server = self.start_fake()
        self.write(".wire/certificates", b"other:1 ab")
        wire = self.start_wire()
        self.open(wire, server.port)
        self.assertEqual(b"other:1 ab", self.read(".wire/certificates").splitlines()[0])
        self.assertEqual(2, len(self.read(".wire/certificates").splitlines()))

    def test_lines_without_a_server(self):
        server = self.start_fake()
        lines = [b"wired:// ab", b"wired:///path ab", b"# comment", b" ab", b"[ ab", b""]
        self.write(".wire/certificates", b"\n".join(lines))
        wire = self.start_wire()
        self.open(wire, server.port)
        self.assertEqual(lines[:-1], self.read(".wire/certificates").splitlines()[:-1])

    def test_unusable_store(self):
        server = self.start_fake()
        os.makedirs(self.path(".wire/certificates"))
        wire = self.start_wire()
        wire.command("/open -P %d 127.0.0.1" % server.port)
        wire.expect("not connecting")
        wire.sync()
        self.assertEqual([], server.received)

    def test_host_names_are_separate(self):
        server = self.start_server()
        wire = self.start_wire()
        self.open(wire, server.port)
        wire.command("/open -l admin -p secret -P %d LocalHost" % server.port)
        wire.expect("First connection to localhost:%d" % server.port)

    def test_transfer_needs_the_same_certificate(self):
        data = b"content"
        path = "/file"
        server = self.start_fake(transfer_certificate=OTHER_CERTIFICATE, replies={
            "STAT": [(402, path, 0, len(data), "", "", hashlib.sha1(data).hexdigest(), "")],
            "GET": [(400, path, 0, "secret-key")]})
        wire = self.start_wire()
        self.open(wire, server.port)
        wire.command("/get " + path)
        wire.expect("The certificate for transfers differs from the one of the server")
        wire.sync()
        time.sleep(0.2)
        self.assertNotIn("secret-key", "".join(map(str, server.transfers)))
        self.assertFalse(os.path.exists(self.path("Downloads", "file")))


class PasswordTest(WireTestCase):
    def test_password_prompt(self):
        server = self.start_server(admin2={"password": "pässword x"})
        wire = self.start_wire()
        wire.command("/open -l admin2 -P %d 127.0.0.1" % server.port)
        wire.expect("Password: ")
        wire.type("pässword")
        wire.type("\t x")
        time.sleep(0.2)
        self.assertEqual("Password:", wire.screen.lines()[22])
        arguments = subprocess.run(["ps", "-ww", "-o", "args=", "-p", str(wire.process.pid)],
                                   capture_output=True, text=True).stdout
        self.assertNotIn("ssword", arguments)
        wire.type("\r")
        wire.expect("Logged in")
        # Not in the history either.
        wire.type("\x15\x1b[A")
        wire.expect_screen(lambda lines: lines[22].startswith("/open -l admin2"))
        wire.type("\x15")
        wire.sync()
        self.assertNotIn(b"ssword", wire.raw.replace(b"Password", b""))

    def test_bookmark(self):
        server = self.start_server(**{"with space": {"password": "a \"b\\ 'c"}})
        wire = self.start_wire()
        wire.command("/open -l \"with space\" -P %d 127.0.0.1" % server.port)
        wire.expect("Password: ")
        wire.command("a \"b\\ 'c")
        wire.expect("Logged in")
        wire.command('/download "~/my folder"')
        wire.command("/status some status")
        self.write(".wire/mark", b"old content that is longer" * 100, 0o644)
        wire.command("/save mark")
        wire.expect("saved")
        self.assertEqual(0o600, stat.S_IMODE(os.stat(self.path(".wire/mark")).st_mode))
        wire.command("/save certificates")
        wire.expect("reserved")
        self.assertEqual(0, wire.quit())
        wire = self.start_wire(arguments=["mark"])
        wire.expect("Logged in")
        wire.command("/save copy")
        wire.expect("saved")
        self.assertEqual(self.read(".wire/mark"), self.read(".wire/copy"))
        self.assertIn(b"download ~/my\\ folder\n", self.read(".wire/copy"))

    def test_bookmark_without_password_asks_for_it(self):
        server = self.start_server()
        self.write(".wire/mark", b"open -l admin -P %d 127.0.0.1\n" % server.port)
        wire = self.start_wire(arguments=["mark"])
        wire.expect("Password: ")
        wire.command("secret")
        wire.expect("Logged in")

    def test_guest_is_not_asked(self):
        server = self.start_server()
        wire = self.start_wire()
        wire.command("/open -P %d 127.0.0.1" % server.port)
        wire.expect("Logged in")
