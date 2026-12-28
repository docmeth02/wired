"""Old configuration and data files still work, and weak TLS is refused."""

import os
import re
import shutil
import ssl
import warnings

import client
from harness import DaemonTestCase, HERE, REPOSITORY

OLD_CIPHERS = "ALL:NULL:!MD5:@STRENGTH"
DEFAULT_DATA = os.path.join(REPOSITORY, "wired", "run")
DEFAULT_TRACKER_DATA = os.path.join(REPOSITORY, "trackerd", "run")


def weak_context(ciphers, version):
    """A client that offers only this. @SECLEVEL=0 switches off the restrictions of its own OpenSSL."""
    client.require_openssl()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", DeprecationWarning)
        context.minimum_version = version
        context.maximum_version = version
    context.set_ciphers(ciphers + ":@SECLEVEL=0")
    return context


def weak_contexts():
    return {
        "NULL cipher": weak_context("eNULL", ssl.TLSVersion.TLSv1_2),
        "anonymous cipher": weak_context("aNULL", ssl.TLSVersion.TLSv1_2),
        "TLS 1.0": weak_context("ALL", ssl.TLSVersion.TLSv1),
        "TLS 1.1": weak_context("ALL", ssl.TLSVersion.TLSv1_1),
    }


def read(*components):
    with open(os.path.join(*components), "rb") as file:
        return file.read()


def shipped_config(path, overrides):
    """A configuration file as it is installed with a daemon, with the settings a test must change."""
    source = client.text(read(path))
    lines = []
    remaining = dict(overrides)
    for line in source.splitlines():
        name = line.partition("=")[0].strip()
        if name in remaining and not line.startswith("#"):
            line = "%s = %s" % (name, remaining.pop(name))
        lines.append(line)
    return "\n".join(lines + ["%s = %s" % item for item in remaining.items()]) + "\n"


class CompatibilityTest(DaemonTestCase):
    def assert_weak_tls_refused(self, port):
        for name, context in weak_contexts().items():
            with self.subTest(name, port=port):
                with self.assertRaises((ssl.SSLError, ConnectionError)):
                    client.Connection(port, context=context).close()

    def assert_modern_tls_accepted(self, connect):
        for version in (ssl.TLSVersion.TLSv1_2, ssl.TLSVersion.TLSv1_3):
            with self.subTest(version.name):
                if version > ssl.TLSVersion.TLSv1_2:
                    client.require_openssl()
                context = client.tls_context()
                context.minimum_version = context.maximum_version = version
                with connect(context=context) as connection:
                    connection.request("HELLO", reply=200)

    def start_with_shipped_config(self, daemon, path):
        daemon.write(daemon.config_path, shipped_config(path, {
            key: daemon.settings[key] for key in ("address", "port", "user", "group", "certificate")}
            | ({"zeroconf": "no"} if daemon.name == "wired" else {})))
        return daemon.start()

    def start_with_old_config(self, daemon, name):
        """The files from 2011 are kept in fixtures/."""
        self.start_with_shipped_config(daemon, os.path.join(HERE, "fixtures", name))
        self.assertIn("cipher = " + OLD_CIPHERS, daemon.read(daemon.config_path))
        return daemon

    def test_current_configs(self):
        for daemon in (self.start_server(start=False), self.start_tracker(start=False)):
            with self.subTest(daemon.name):
                self.start_with_shipped_config(
                    daemon, os.path.join(REPOSITORY, daemon.name, daemon.name, daemon.name + ".conf.in"))
                self.assert_modern_tls_accepted(daemon.connect)
                self.assert_weak_tls_refused(daemon.port)
                daemon.check()

    def test_old_wired_config(self):
        server = self.start_with_old_config(self.start_server(start=False), "wired-1.3.4.conf.in")
        self.assert_modern_tls_accepted(server.connect)
        self.assert_weak_tls_refused(server.port)
        self.assert_weak_tls_refused(server.port + 1)
        connection = self.login(server)
        self.assertEqual(b"Hello, Wired\n", connection.download("/readme.txt"))
        self.assert_alive(server)

    def test_old_trackerd_config(self):
        tracker = self.start_with_old_config(self.start_tracker(start=False), "trackerd-1.0.2.conf.in")
        self.assert_modern_tls_accepted(tracker.connect)
        self.assert_weak_tls_refused(tracker.port)
        tracker.check()

    def test_weak_tls_is_refused_without_cipher_setting(self):
        server = self.start_server()
        self.assert_modern_tls_accepted(server.connect)
        self.assert_weak_tls_refused(server.port)
        self.assert_weak_tls_refused(server.port + 1)
        self.assert_alive(server)

    def test_only_weak_ciphers_configured(self):
        """A setting that allows nothing else must not make the server accept unencrypted connections."""
        server = self.start_server({"control cipher": "NULL:aNULL", "transfer cipher": "NULL:aNULL"})
        self.assert_weak_tls_refused(server.port)
        self.assert_weak_tls_refused(server.port + 1)
        server.check()

    def test_default_data_files(self):
        """Those from wired/run are accepted, and only get identities for the accounts."""
        names = ("users", "groups", "banlist", "news")
        original = {name: read(DEFAULT_DATA, name) for name in names}
        server = self.start_server(start=False, files=original)
        shutil.rmtree(server.file())
        shutil.copytree(os.path.join(DEFAULT_DATA, "files"), server.file())
        server.start()

        admin = self.connect(server).login("admin")
        self.assertEqual({"admin", "guest"},
                         {item.fields[0] for item in admin.request_list("USERS", item=610, end=611)[0]})
        self.assertEqual(["1"] * 18 + ["0"] * 4 + ["1"], admin.request("PRIVILEGES", reply=602).fields)
        guest = self.login(server)
        self.assertEqual("1 0 1 0 1 1".split() + ["0"] * 17, guest.request("PRIVILEGES", reply=602).fields)
        self.assertEqual({"/Uploads": "2", "/Drop Box": "3"},
                         {path: entry["type"] for path, entry in guest.list("/")[0].items()})
        # The lines get the last known field as well, the folder.
        for name in ("users", "groups"):
            self.assertEqual(re.sub(r"(?m)^([^#\n].*:\d)$", r"\1:", client.text(original.pop(name))), server.read_accounts(name))
        self.assertEqual({"admin", "guest"}, set(server.identities()))
        self.assertEqual({"Members", "Moderators"}, set(server.identities("groups")))
        self.assertEqual(original, {name: read(server.root, name) for name in original})
        self.assert_alive(server)

    def test_default_tracker_data_files(self):
        names = ("categories", "banlist")
        original = {name: read(DEFAULT_TRACKER_DATA, name) for name in names}
        tracker = self.start_tracker(files=original)
        connection = self.connect(tracker)
        connection.request("HELLO", reply=200)
        self.assertEqual([], connection.request_list("CATEGORIES", item=710, end=711)[0])
        self.assertEqual(original, {name: read(tracker.root, name) for name in names})

    def test_certificate_is_created(self):
        """Without a certificate file the server creates a key and a self-signed certificate."""
        for start in (self.start_server, self.start_tracker):
            daemon = start({"certificate": "etc/certificate.pem"})
            with self.subTest(daemon.name):
                self.assert_modern_tls_accepted(daemon.connect)
