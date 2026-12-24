"""The certificate that the daemons create for themselves."""

import hashlib
import os
import ssl
import stat

from harness import DaemonTestCase


class CertificateTest(DaemonTestCase):
    def daemons_with(self, certificate, start=True, files=None):
        """Both daemons, one after the other, each as a subtest."""
        for name, start_daemon in (("wired", self.start_server), ("trackerd", self.start_tracker)):
            with self.subTest(name):
                yield start_daemon({"certificate": certificate}, start=start, files=files)

    def fingerprint(self, daemon):
        with daemon.connect() as connection:
            return hashlib.sha256(connection.socket.getpeercert(binary_form=True)).hexdigest()

    def test_created_once(self):
        for daemon in self.daemons_with("new.pem"):
            path = daemon.path("new.pem")
            content = daemon.read("new.pem")
            self.assertEqual(0o600, stat.S_IMODE(os.stat(path).st_mode))
            self.assertRegex(content, r"BEGIN (RSA )?PRIVATE KEY")
            fingerprint = self.fingerprint(daemon)
            self.assertEqual(hashlib.sha256(ssl.PEM_cert_to_DER_cert(
                content[content.index("-----BEGIN CERTIFICATE"):])).hexdigest(), fingerprint)
            daemon.restart()
            self.assertEqual(fingerprint, self.fingerprint(daemon))
            self.assertEqual(content, daemon.read("new.pem"))
            self.assertEqual([], [name for name in os.listdir(daemon.root) if name.startswith("new.pem.")])

    def test_folder_is_not_writable(self):
        for daemon in self.daemons_with("closed/new.pem", start=False, files={"closed/other": ""}):
            self.addCleanup(os.chmod, daemon.path("closed"), 0o700)
            os.chmod(daemon.path("closed"), 0o500)
            daemon.start()
            daemon.wait_log("Could not store a certificate")
            self.fingerprint(daemon)
            self.assertEqual(["other"], os.listdir(daemon.path("closed")))
            os.chmod(daemon.path("closed"), 0o700)

    def test_unusable_file_is_not_replaced(self):
        for daemon in self.daemons_with("bad.pem", files={"bad.pem": "nonsense"}):
            daemon.wait_log("Using a temporary")
            self.fingerprint(daemon)
            self.assertEqual("nonsense", daemon.read("bad.pem"))

    def test_config_test_creates_nothing(self):
        for daemon in self.daemons_with("new.pem", start=False):
            self.assertEqual(0, daemon.run_to_completion("-t").returncode)
            self.assertFalse(os.path.exists(daemon.path("new.pem")))
