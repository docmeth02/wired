"""Clients, transfers, bans and trackers with IPv6, on its own and together with IPv4."""

import signal
import socket
import ssl
import unittest

import client
import test_tracker
from harness import DaemonTestCase, has_address, link_local_address, wait_until

# Assigned by scripts/test-linux.sh. The first two are in the same /64 network, as if a device had changed its address.
ADDRESS, NEW_ADDRESS, OTHER_ADDRESS = "2001:db8:1::1", "2001:db8:1::2", "2001:db8:2::1"

ONLY_IPV4, ONLY_IPV6, BOTH = ["127.0.0.1"], ["::1"], ["127.0.0.1", "::1"]

needs_networks = unittest.skipUnless(all(map(has_address, (ADDRESS, NEW_ADDRESS, OTHER_ADDRESS))),
                                     "needs the addresses of scripts/test-linux.sh")
needs_link_local = unittest.skipUnless(has_address(link_local_address()), "needs a link-local address")


class ServerTest(DaemonTestCase):
    def log_in(self, server, user="guest", password="", **ends):
        return self.connect(server, **ends).login(user, password)

    def is_banned(self, server, **ends):
        with server.connect(**ends) as connection:
            return connection.request("HELLO", reply=(200, 511)).code == 511

    def test_login_and_transfers(self):
        for addresses in (ONLY_IPV4, ONLY_IPV6, BOTH):
            with self.subTest(addresses):
                server = self.start_server({"address": addresses})
                for host in addresses:
                    connection = self.log_in(server, host=host)
                    self.assertEqual(host, connection.info(connection.uid)["ip"])
                    connection.upload("/Uploads/" + host.replace(":", "."), b"content")
                    self.assertEqual(b"Hello, Wired\n", connection.download("/readme.txt"))

    def test_all_addresses_are_the_default(self):
        server = self.start_server({"address": None})
        for host in BOTH:
            self.assertEqual(b"Hello, Wired\n", self.log_in(server, host=host).download("/readme.txt"))

    def claims(self, server, source, other):
        """Whether a transfer can be claimed from another address than that of the user."""
        connection = self.log_in(server, **source)
        connection.send("GET", "/readme.txt", 0)
        _, key = connection.wait_transfer("/readme.txt")
        try:
            with client.TransferConnection(server.port + 1, key, **other) as transfer:
                return transfer.read_all() == b"Hello, Wired\n"
        except (OSError, ssl.SSLError):
            return False

    def test_transfer_from_another_kind_of_address(self):
        server = self.start_server({"address": BOTH})
        self.assertFalse(self.claims(server, {"host": "::1"}, {"host": "127.0.0.1"}))
        self.assertFalse(self.claims(server, {"host": "127.0.0.1"}, {"host": "::1"}))

    @needs_networks
    def test_transfer_after_a_change_of_the_address(self):
        """A device with IPv6 regularly takes a new address in its network."""
        server = self.start_server({"address": ADDRESS})
        old, new, other = ({"host": ADDRESS, "source": source} for source in (ADDRESS, NEW_ADDRESS, OTHER_ADDRESS))
        self.assertTrue(self.claims(server, old, old))
        self.assertTrue(self.claims(server, old, new))
        self.assertFalse(self.claims(server, old, other))

    def test_transfer_from_another_ipv4_address(self):
        if not has_address("127.0.0.2"):
            self.skipTest("needs a second loopback address")
        server = self.start_server()
        ends = {"host": "127.0.0.1", "source": "127.0.0.2"}
        self.assertFalse(self.claims(server, {"host": "127.0.0.1"}, ends))

    def test_banlist(self):
        server = self.start_server({"address": BOTH})
        for pattern in ("::1", "0:0::0:1", "::/64", "::/0", "::1/128"):
            with self.subTest(pattern):
                server.write("banlist", pattern + "\n")
                self.assertTrue(self.is_banned(server, host="::1"))
                self.assertFalse(self.is_banned(server, host="127.0.0.1"))
        for pattern in ("::2", "::2/128", "2001:db8::/32", "::1/", "::1/129", "::/abc", "/0", "*", "0.0.0.0/0", "[::1]"):
            with self.subTest(pattern):
                server.write("banlist", pattern + "\n")
                self.assertFalse(self.is_banned(server, host="::1"))

    @needs_link_local
    def test_banlist_with_scope(self):
        address = link_local_address()
        server = self.start_server({"address": address})
        for pattern, expected in (("fe80::1", True), ("fe80::/10", True), (address, True), ("fe80::1%other", False)):
            with self.subTest(pattern):
                server.write("banlist", pattern + "\n")
                self.assertEqual(expected, self.is_banned(server, host=address))

    def ban(self, server, admin, **victim):
        """Log in a user and ban it."""
        victim = self.log_in(server, **victim)
        admin.send("BAN", victim.uid, "")
        victim.wait_closed()

    @needs_networks
    def test_ban_covers_the_network(self):
        server = self.start_server({"address": [ADDRESS, "127.0.0.1"]})
        self.ban(server, self.log_in(server, "admin", "secret"), host=ADDRESS, source=ADDRESS)
        for restart in (False, True):
            if restart:
                server.restart()
            self.assertTrue(self.is_banned(server, host=ADDRESS, source=ADDRESS))
            self.assertTrue(self.is_banned(server, host=ADDRESS, source=NEW_ADDRESS))
            self.assertFalse(self.is_banned(server, host=ADDRESS, source=OTHER_ADDRESS))
            self.assertFalse(self.is_banned(server, host="127.0.0.1"))

    @needs_link_local
    def test_ban_of_a_link_local_address(self):
        """All hosts of a link have the same link-local network."""
        address = link_local_address()
        server = self.start_server({"address": [address, "127.0.0.1"]})
        self.ban(server, self.log_in(server, "admin", "secret"), host=address)
        self.assertTrue(self.is_banned(server, host=address))
        if has_address(address.replace("::1%", "::2%")):
            self.assertFalse(self.is_banned(server, host=address, source=address.replace("::1%", "::2%")))


class TrackerTest(DaemonTestCase):
    def servers(self, tracker, host):
        with tracker.connect(host=host) as connection:
            connection.request("HELLO", reply=200)
            items, _ = connection.request_list("SERVERS", item=720, end=721)
            return [item.named(client.TRACKER_FIELDS) for item in items]

    def urls(self, tracker, host="::1"):
        return [entry["url"] for entry in self.servers(tracker, host)]

    def register(self, tracker, url, reply=700, **ends):
        connection = self.connect(tracker, **{"host": "::1", **ends})
        connection.request("HELLO", reply=200)
        return connection.request("REGISTER", "Chat", url, "Name", 64000, "", reply=reply).fields[0]

    def update(self, tracker, key, users, host, source):
        data = test_tracker.rsa_encrypt(b"UPDATE " + client.FS.join(map(client.encode, (key, users, 1, 1, 0, 0)))
                                        + client.EOT)
        with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as sender:
            sender.bind(client.own_address(source))
            sender.sendto(data, (host, tracker.port))

    def test_urls_with_an_address(self):
        """The host is compared with the address of the server, however it is written."""
        for strict in ("no", "yes"):
            tracker = self.start_tracker({"address": BOTH, "strict lookup": strict})
            for url in ("wired://[::1]/", "wired://[::1]:3000/", "wired://[0:0:0::1]:3000/", "wired://[::0001]:3000/"):
                with self.subTest(url, strict=strict):
                    tracker.stop()
                    tracker.write("servers", "")
                    tracker.start()
                    self.register(tracker, url)
                    self.assertEqual([url], self.urls(tracker))

    def test_other_urls_are_rewritten(self):
        tracker = self.start_tracker({"address": BOTH})
        for url, expected in (("wired://[2001:db8::1]/", "wired://[::1]/"), ("wired://127.0.0.1:3000/", "wired://[::1]:3000/"),
                              ("wired://[2001:db8::1]:3000/", "wired://[::1]:3000/"), ("", "wired://[::1]/"),
                              ("wired://[::1]:99999/", "wired://[::1]/"), ("wired://:3000/", "wired://[::1]:3000/")):
            with self.subTest(url):
                tracker.stop()
                tracker.write("servers", "")
                tracker.start()
                self.register(tracker, url)
                self.assertEqual([expected], self.urls(tracker))

    def test_both_kinds_of_addresses(self):
        """A server is listed once, even if it registers with IPv6 at first and then with IPv4, or the reverse."""
        tracker = self.start_tracker({"address": BOTH})
        for host in ("::1", "127.0.0.1", "::1"):
            self.register(tracker, "wired://localhost:3000/", host=host)
            for listing in BOTH:
                self.assertEqual(["wired://localhost:3000/"], self.urls(tracker, listing))

    @needs_networks
    def test_change_of_the_address(self):
        tracker = self.start_tracker({"address": [ADDRESS, "::1"], "max update time": 0})
        old, new, other = ({"host": ADDRESS, "source": source} for source in (ADDRESS, NEW_ADDRESS, OTHER_ADDRESS))
        url = "wired://[%s]:3000/" % ADDRESS
        for ends in (old, new):
            key = self.register(tracker, url, **ends)
            self.assertEqual([url], self.urls(tracker))
        self.update(tracker, key, 1, **other)
        self.update(tracker, key, 2, **new)
        wait_until(lambda: self.servers(tracker, "::1")[0]["users"] == "2")
        self.update(tracker, key, 3, **old)
        wait_until(lambda: self.servers(tracker, "::1")[0]["users"] == "3")
        self.assertNotIn("1", [entry["users"] for entry in self.servers(tracker, "::1")])

    @needs_networks
    def test_limit_of_a_network(self):
        tracker = self.start_tracker({"address": ADDRESS, "allow multiple": "yes", "client servers": 1})
        self.register(tracker, "wired://[%s]/" % ADDRESS, host=ADDRESS, source=ADDRESS)
        self.register(tracker, "wired://[%s]/" % NEW_ADDRESS, host=ADDRESS, source=NEW_ADDRESS, reply=516)
        self.register(tracker, "wired://[%s]/" % OTHER_ADDRESS, host=ADDRESS, source=OTHER_ADDRESS)

    def test_limits_for_a_server_of_another_address(self):
        """The name leads to both addresses, but taking over its server must not get one of them more than its limit."""
        for config, reply in (({"allow multiple": "no"}, 530), ({"allow multiple": "yes", "client servers": 1}, 516)):
            with self.subTest(config):
                tracker = self.start_tracker({"address": BOTH, **config})
                self.register(tracker, "wired://[::1]:4000/", host="::1")
                self.register(tracker, "wired://localhost:3000/", host="127.0.0.1")
                self.register(tracker, "wired://localhost:3000/", host="::1", reply=reply)
                self.assertEqual({"wired://[::1]:4000/", "wired://localhost:3000/"}, set(self.urls(tracker)))

    @needs_networks
    def test_one_server_per_network(self):
        """A server with the same port is the same one with a new address."""
        tracker = self.start_tracker({"address": ADDRESS})
        old, new, other = ("wired://[%s]:3000/" % address for address in (ADDRESS, NEW_ADDRESS, OTHER_ADDRESS))
        self.register(tracker, old, host=ADDRESS, source=ADDRESS)
        self.register(tracker, new, host=ADDRESS, source=NEW_ADDRESS)
        self.assertEqual([new], self.urls(tracker, ADDRESS))
        for source in (ADDRESS, NEW_ADDRESS):
            self.register(tracker, "wired://[%s]:4000/" % source, host=ADDRESS, source=source, reply=530)
        self.register(tracker, other, host=ADDRESS, source=OTHER_ADDRESS)
        self.assertEqual({new, other}, set(self.urls(tracker, ADDRESS)))

    @needs_networks
    def test_several_servers_per_network(self):
        tracker = self.start_tracker({"address": ADDRESS, "allow multiple": "yes"})
        urls = ["wired://[%s]:3000/" % address for address in (ADDRESS, NEW_ADDRESS)]
        for url, source in zip(urls, (ADDRESS, NEW_ADDRESS)):
            self.register(tracker, url, host=ADDRESS, source=source)
        self.assertEqual(set(urls), set(self.urls(tracker, ADDRESS)))

    def test_banlist(self):
        tracker = self.start_tracker({"address": BOTH}, files={"banlist": "::/64\n"})
        self.connect(tracker, host="::1").request("HELLO", reply=511)
        self.assertEqual([], self.urls(tracker, "127.0.0.1"))

    # wired and trackerd together

    def start_both(self, server_addresses, tracker_addresses, host, tracker_config=None, **config):
        tracker = self.start_tracker({"address": tracker_addresses, **(tracker_config or {})})
        server = self.start_server({"address": server_addresses, "register": "yes",
                                    "tracker": "wiredtracker://%s:%d/Chat" % (host, tracker.port), **config})
        server.wait_log("Registered with the tracker")
        return tracker, server

    def assert_listed(self, tracker, server, host, over=None):
        """The server is listed, has sent an update, and can be reached at the URL."""
        entry = wait_until(lambda: [entry for entry in self.servers(tracker, over or host) if entry["guest"] == "1"])[0]
        self.assertEqual("wired://%s:%d/" % ("[%s]" % host if ":" in host else host, server.port), entry["url"])
        with server.connect(host=host) as connection:
            connection.login()

    def test_wired_without_a_url(self):
        """The tracker lists the address and the port that the server really has."""
        for host in BOTH:
            with self.subTest(host):
                tracker, server = self.start_both([host], [host], "[%s]" % host if ":" in host else host)
                self.assert_listed(tracker, server, host)

    def test_wired_tries_all_addresses(self):
        """The tracker has a name with addresses of both kinds, but only uses one."""
        for host in BOTH:
            with self.subTest(host):
                tracker, server = self.start_both(BOTH, [host], "localhost")
                self.assert_listed(tracker, server, host)
                server.send_signal(signal.SIGUSR1)
                server.wait_log("Registered with the tracker", count=2)
                self.assert_listed(tracker, server, host)
                self.assertEqual(1, len(self.servers(tracker, host)))

    def test_wired_lists_an_address_on_which_it_listens(self):
        """The tracker could be reached from other addresses as well."""
        cases = [([host], BOTH, "localhost", host) for host in BOTH]
        if has_address("127.0.0.2"):
            cases.append((["127.0.0.2"], ["127.0.0.1"], "127.0.0.1", "127.0.0.2"))
        if has_address(OTHER_ADDRESS):
            cases.append((["::1", "127.0.0.1", OTHER_ADDRESS], [ADDRESS], "[%s]" % ADDRESS, OTHER_ADDRESS))
        for server_addresses, tracker_addresses, host, expected in cases:
            with self.subTest(server_addresses):
                tracker, server = self.start_both(server_addresses, tracker_addresses, host)
                self.assert_listed(tracker, server, expected, over=tracker_addresses[0])

    def test_wired_is_not_listed_without_an_address(self):
        tracker = self.start_tracker()
        server = self.start_server({"address": "::1", "register": "yes",
                                    "tracker": "wiredtracker://127.0.0.1:%d/" % tracker.port})
        server.wait_log("does not listen on an address")
        self.assertEqual([], self.servers(tracker, "127.0.0.1"))

    def test_wired_with_a_url_of_one_kind(self):
        """A strict tracker refuses the registration from the other address of the server."""
        for host, url in zip(BOTH, ("wired://127.0.0.1:%d/", "wired://[::1]:%d/")):
            with self.subTest(host):
                tracker = self.start_tracker({"address": BOTH, "strict lookup": "yes"})
                server = self.start_server({"address": BOTH, "register": "yes",
                                            "tracker": "wiredtracker://localhost:%d/" % tracker.port}, start=False)
                server.settings["url"] = url % server.port
                server.write_config()
                server.start()
                server.wait_log("Registered with the tracker")
                self.assert_listed(tracker, server, host)
