"""Servers with IPv6, on its own and together with IPv4."""

import os
import socket
import unittest

import harness
from test_trust import fingerprint
from wiretest import WireTestCase


MANY_ADDRESSES = "many-addresses.test"      # in the hosts file of scripts/test-linux.sh


def resolves(name):
    try:
        return bool(socket.getaddrinfo(name, None))
    except socket.gaierror:
        return False


class AddressTest(WireTestCase):
    def connect(self, wire, target):
        wire.command("/open -l admin -p secret " + target)
        wire.expect("Logged in")

    def test_ways_to_write_an_address(self):
        server = self.start_server({"address": "::1"})
        wire = self.start_wire()
        for target in ("[::1]:%d", "[0:0::1]:%d", "wired://[::1]:%d/", "-P %d ::1", "-P %d [::0001]"):
            with self.subTest(target):
                self.connect(wire, target % server.port)
        # All of them are the same server, whose certificate is trusted once.
        self.assertEqual("[::1]:%d %s\n" % (server.port, fingerprint(harness.CERTIFICATE)),
                         self.read(".wire/certificates").decode())

    def test_changed_certificate_with_another_spelling(self):
        server = self.start_server({"address": "::1"})
        self.write(".wire/certificates", ("[0:0::1]:%d %s\n" % (server.port, "0" * 64)).encode())
        wire = self.start_wire()
        wire.command("/open -l admin -p secret [::1]:%d" % server.port)
        wire.expect("has changed, not connecting")
        wire.command("/trust")
        wire.expect("Trusting the new certificate")
        self.connect(wire, "[::1]:%d" % server.port)
        self.assertEqual("[::1]:%d %s\n" % (server.port, fingerprint(harness.CERTIFICATE)),
                         self.read(".wire/certificates").decode())

    def test_name_with_both_kinds_of_addresses(self):
        """The server only listens on one of them. Transfers go there as well."""
        for address in ("127.0.0.1", "::1"):
            with self.subTest(address):
                server = self.start_server({"address": address})
                wire = self.start_wire()
                self.connect(wire, "localhost:%d" % server.port)
                wire.transfer("/get readme.txt", "completed")
                os.remove(self.path("Downloads/readme.txt"))

    @unittest.skipUnless(resolves(MANY_ADDRESSES), "needs the hosts of scripts/test-linux.sh")
    def test_name_with_many_addresses(self):
        port, lock = harness.reserve_ports()
        self.addCleanup(lock.close)
        wire = self.start_wire()
        wire.command("/open %s:%d" % (MANY_ADDRESSES, port))
        wire.expect("Could not connect to " + MANY_ADDRESSES)
        tried = [line.split()[3] for line in wire.screen.lines() if "Trying" in line]
        self.assertEqual([4, 4], [sum(":" in address for address in tried), sum("." in address for address in tried)])
