"""The files that a new server starts with: groups, and accounts that users create with an invitation code."""

import os
import re
import shutil
import subprocess
import unittest

import client
import system
from harness import PRIVILEGES, REPOSITORY
from test_compat import DEFAULT_DATA, read, shipped_config
from test_joining import JoiningTestCase
from test_rights import EVERYBODY, MEMBERS

GROUP_SETTING = "new accounts group = Members"
MEMBER = {"post_news", "download", "upload"}
MODERATOR = MEMBER | {"get_user_info", "kick_users", "ban_users", "set_topic"}


class NewServerTestCase(JoiningTestCase):
    def default_config(self, server):
        """The path of the one that is installed."""
        return os.path.join(os.path.dirname(server.command()[0]), "etc", "wired.conf")

    def start_with(self, server, config):
        """The settings that a test must change are those of the computer."""
        server.write(server.config_path, shipped_config(config, {
            "zeroconf": "no", **{name: server.settings[name] for name in ("address", "port", "user", "group", "certificate")}}))
        server.start()

    def effective(self, connection):
        """The privileges and rights of the session."""
        message = connection.run("PRIVILEGES").messages[-1]
        privileges = {name for name, value in zip(PRIVILEGES, message.fields) if value != "0"}
        return privileges, set(message.attributes["effective"].split())


class NewServerTest(NewServerTestCase):
    def start_new(self):
        server = self.start_server(start=False, files={name: read(DEFAULT_DATA, name) for name in ("users", "groups", "banlist", "news")})
        self.start_with(server, self.default_config(server))
        self.assertNotRegex(server.log(), "Users can not register|can administer the server\n")
        return server, self.member(server, "admin", "")

    def test_invitation_code(self):
        """The administrator can create one at once, and nobody can register without one."""
        server, admin = self.start_new()
        visitor = self.visitor(server)
        self.assertEqual("invite", visitor.parameters["register"])
        self.assertEqual(543, self.register(server, "zoe", connection=visitor).code)
        code, _ = self.code(admin)
        self.assertEqual(0, self.register(server, "zoe", code, connection=visitor).code)
        self.assertEqual("Members", self.group(server, "zoe"))
        zoe = self.member(server, "zoe")
        self.assertEqual((MEMBER, EVERYBODY | MEMBERS), self.effective(zoe))
        for command in (("INFO", admin.uid), ("CREATECODE",), ("CODES",), ("TOPIC", 1, "text"), ("KICK", admin.uid, ""),
                        ("BAN", admin.uid, ""), ("DELETE", "/readme.txt"), ("FOLDER", "/new"), ("USERS",), ("PAGES",)):
            with self.subTest(command):
                self.assertEqual(516, zoe.run(*command).code)

    def test_guest(self):
        """Who has no password can only chat, read and download."""
        server, admin = self.start_new()
        server.write("files/song", b"contents")
        guest = self.member(server, "guest", "")
        self.assertEqual(({"download"}, EVERYBODY), self.effective(guest))
        self.assertEqual(b"contents", guest.download("/song"))
        guest.send("SAY", 1, "hello")
        self.assertEqual("hello", admin.wait_for(300).fields[2])
        self.assertEqual(0, guest.run("NEWS").code)
        for command in (("INFO", admin.uid), ("POST", "text"), ("PUT", "/Uploads/new", 1, client.file_checksum(b"x")),
                        ("FOLDER", "/Uploads/new"), ("TOPIC", 1, "text"), ("KICK", admin.uid, "")):
            with self.subTest(command):
                self.assertEqual(516, guest.run(*command).code)

    def test_moderator(self):
        server, admin = self.start_new()
        for name, group in (("mod", "Moderators"), ("other", "Moderators"), ("member", "Members")):
            self.assertEqual(0, admin.run("CREATEUSER", name, client.password_hash("secret"), group, *["0"] * len(PRIVILEGES)).code)
        moderator, other, member = (self.member(server, name, extension=client.EXTENSION) for name in ("mod", "other", "member"))
        self.assertEqual((MODERATOR, EVERYBODY | MEMBERS | {"moderate", "answer-pages"}), self.effective(moderator))
        for command in (("CREATECODE",), ("CODES",), ("CLEARNEWS",), ("USERS",), ("GROUPS",), ("DELETE", "/readme.txt"),
                        ("CREATEBOARD", "Board"), ("BROADCAST", "text"),
                        ("CREATEUSER", "new", "", "", *["0"] * len(PRIVILEGES))):
            with self.subTest(command):
                self.assertEqual(516, moderator.run(*command).code)
        for command in ("KICK", "BAN"):
            with self.subTest(command):
                self.assertEqual(515, moderator.run(command, admin.uid, "").code)
        self.assertEqual(0, moderator.run("TOPIC", 1, "text").code)
        self.assertEqual(0, moderator.run("INFO", member.uid).code)
        self.assertEqual(0, member.run("PAGE", "Help").code)
        self.assertEqual([True], ["Help" in message.fields for message in moderator.run("PAGES").messages if message.code == 380])
        self.assertEqual(0, moderator.run("KICK", other.uid, "").code)
        other.wait_closed()
        self.assertEqual(0, moderator.run("KICK", member.uid, "").code)
        member.wait_closed()
        self.assert_alive(server)


@unittest.skipUnless(shutil.which("sha1sum") and not system.WINDOWS, "needs sha1sum and is only for Linux")
class SetupTest(NewServerTestCase):
    """linux/wired-setup.in, which creates the files after an installation."""

    def setUp(self):
        super().setUp()
        self.server = self.start_server(start=False, files={"unused": ""})
        self.root, self.samples = self.server.path("data"), self.server.path("share", "wired", "server")
        shutil.copytree(DEFAULT_DATA, self.samples)
        os.makedirs(os.path.join(self.samples, "etc"))
        shutil.copy(self.default_config(self.server), os.path.join(self.samples, "etc"))
        os.mkdir(self.root)
        script = client.text(read(REPOSITORY, "linux", "wired-setup.in"))
        for name, value in (("WIRED_ROOT", self.root), ("TRACKERD_ROOT", self.root), ("WD_USER", "wired"),
                            ("CMAKE_INSTALL_FULL_DATADIR", self.server.path("share"))):
            script = script.replace("@%s@" % name, value)
        self.server.write("wired-setup", script)

    def set_up(self):
        return subprocess.run(["/bin/sh", self.server.path("wired-setup"), "server"], check=True, capture_output=True, text=True,
                              timeout=60).stdout

    def contents(self):
        return {name: read(self.root, name) for name in ("users", "groups", "etc/wired.conf")}

    def test_new(self):
        password = re.search(r"with the password (\S+)", self.set_up())[1]
        new = self.contents()
        self.assertEqual(read(DEFAULT_DATA, "groups"), new["groups"])
        self.assertIn(GROUP_SETTING, client.text(new["etc/wired.conf"]).splitlines())
        self.assertNotIn("password", self.set_up())
        self.assertEqual(new, self.contents())

        for name in ("users", "groups", "news", "banlist"):
            shutil.copy(os.path.join(self.root, name), self.server.path(name))
        self.start_with(self.server, os.path.join(self.root, "etc", "wired.conf"))
        code, _ = self.code(self.member(self.server, "admin", password))
        self.assertEqual(0, self.register(self.server, "zoe", code).code)
        self.assertEqual("Members", self.group(self.server, "zoe"))

    def test_interrupted(self):
        """Before there are accounts, it is still a new server, and a file that is not complete doesn't count."""
        self.server.write(os.path.join(self.root, "groups.new"), "part")
        os.mkdir(os.path.join(self.root, "etc"))
        shutil.copy(os.path.join(self.samples, "etc", "wired.conf"), os.path.join(self.root, "etc"))
        self.assertIn("with the password", self.set_up())
        self.assertIn(GROUP_SETTING, client.text(self.contents()["etc/wired.conf"]).splitlines())
        self.assertEqual(read(DEFAULT_DATA, "groups"), self.contents()["groups"])
        self.assertFalse([name for _, _, names in os.walk(self.root) for name in names if name.endswith(".new")])

    def test_accounts_elsewhere(self):
        """An existing server can have them in another folder."""
        os.mkdir(os.path.join(self.root, "etc"))
        self.server.write(os.path.join(self.root, "etc", "wired.conf"), "users = etc/users\n")
        self.set_up()
        self.assertEqual(b"users = etc/users\n", self.contents()["etc/wired.conf"])
        self.assertNotRegex(client.text(self.contents()["groups"]), "(?m)^[^#]")

    def test_missing_samples(self):
        self.set_up()
        shutil.rmtree(self.samples)
        with self.assertRaises(subprocess.CalledProcessError):
            self.set_up()

    def test_existing(self):
        """Nothing changes, and files that are missing get no groups and no accounts for everybody with a code."""
        self.set_up()
        old = {"users": b"admin:::1\n", "groups": b"# mine\n", "etc/wired.conf": b"name = Old\n"}
        for name, contents in old.items():
            with open(os.path.join(self.root, name), "wb") as file:
                file.write(contents)
        self.set_up()
        self.assertEqual(old, self.contents())
        for name in ("groups", "etc/wired.conf"):
            os.remove(os.path.join(self.root, name))
        self.set_up()
        self.assertEqual(old["users"], self.contents()["users"])
        self.assertNotRegex(client.text(self.contents()["groups"]), "(?m)^[^#]")
        config = client.text(self.contents()["etc/wired.conf"]).splitlines()
        self.assertIn("#" + GROUP_SETTING, config)
        self.assertNotIn(GROUP_SETTING, config)


if __name__ == "__main__":
    unittest.main()
