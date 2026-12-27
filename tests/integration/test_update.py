"""A server of version 1.4.2 becomes one of this version. fixtures/1.4.2 was made by its own programs."""

import os
import re
import unittest

import client
from harness import HERE
from test_compat import read, shipped_config
from test_extensions import ExtensionsTestCase
from test_identities import IdentityTestCase

DATA = os.path.join(HERE, "fixtures", "1.4.2")
PASSWORDS = {"admin": "secret", "member": "secret", "editor": "secret", "Jörg": "geheim", "nopass": "", "guest": ""}
NEW_SETTINGS = ("database", "history time", "history size", "new accounts", "new accounts group", "show addresses")


class UpdateTest(ExtensionsTestCase, IdentityTestCase):
    def start_old(self):
        self.data = {name: read(DATA, name) for name in ("users", "groups", "news", "banlist")}
        server = self.start_server(start=False, files=self.data)
        self.config = shipped_config(os.path.join(DATA, "wired.conf"), {
            "zeroconf": "no", **{name: server.settings[name] for name in ("address", "port", "user", "group", "certificate")}})
        server.write(server.config_path, self.config)
        server.start()
        return server

    def old_fields(self, contents):
        """Without what this version adds at the ends of the lines."""
        return [re.sub(r":id=[0-9a-f]{32}$", "", line).rstrip(":") for line in client.text(contents).splitlines()]

    def test_accounts_and_files(self):
        server = self.start_old()
        for name, password in PASSWORDS.items():
            self.login(server, name, password).close()
        for name in ("users", "groups"):
            self.assertEqual(self.old_fields(self.data[name]), self.old_fields(read(server.root, name)))
        self.assertEqual(set(PASSWORDS), set(server.identities()))
        self.assertEqual(self.data["banlist"], read(server.root, "banlist"))
        self.assertEqual(self.config, server.read(server.config_path))
        self.assertNotRegex(server.log(), "Warning:|Error:")
        crew = self.login(server, "admin", "secret").exchange("READGROUP", "Crew")[0]
        self.assertEqual(self.old_fields(self.data["groups"])[0].split(":"), crew.fields[:24])

    def test_defaults_of_new_settings(self):
        """The chat is stored for a week, others only see addresses with a privilege, and nobody can register."""
        for setting in NEW_SETTINGS:
            self.assertNotRegex(read(DATA, "wired.conf").decode(), "(?m)^#?%s = " % setting)
        server = self.start_old()
        editor = self.extended(server, "editor", "secret")
        self.assertEqual(("604800", "off"), (editor.parameters["history"], editor.parameters["register"]))
        for connection, address in ((editor, ""), (self.login(server, "admin", "secret"), "127.0.0.1")):
            users = connection.request_list("WHO", 1, item=310, end=311)[0]
            self.assertIn(address, [user.fields[7] for user in users if user.fields[6] == "editor"])
        self.assertTrue(os.path.exists(server.path("database")))

    def test_news(self):
        """All are there, also those that no program could show, and the older version finds them again."""
        server = self.start_old()
        editor = self.login(server, "editor", "secret")
        editor.send("POST", "from the new version")
        texts = [message.fields[2] for message in editor.request_list("NEWS", item=320, end=321)[0]]
        self.assertEqual(["from the new version"] + ["news by %s – ü" % name for name in ("guest", "Jörg", "editor", "member")]
                         + ["Umlaute äöü, 日本語", "line one\nline two"], texts[:7])
        self.assertRegex(texts[7], "^latin \ufffd+$")
        self.assertRegex(texts[8], "^mac \ufffd+$")
        self.assertEqual(self.data["news"], read(server.root, "news.original"))
        # The older version reads this file.
        self.assertTrue(read(server.root, "news").rstrip(b"\x1d").endswith(b"\x1d" + self.data["news"].rstrip(b"\x1d")))


if __name__ == "__main__":
    unittest.main()
