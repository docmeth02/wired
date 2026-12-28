"""Wired 1.2: reading and changing the settings of the server (RFC 4, section 10.10)."""

import base64
import fcntl
import os
import random
import re
import signal
import threading
import time

import client
from harness import account_line, group_fields, user_fields, wait_until
from test_rights import RightsTestCase, rights_line

SETTINGS_ONLY = "x1 draft=1 settings=1 rights=1"
PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 40
CHANGEABLE = {
    "name", "description", "banner", "idle-time", "ban-time", "new-accounts", "new-accounts-group", "history-time",
    "history-size", "connects-time", "news-limit", "pictures", "picture-size", "message-pictures", "picture-space",
    "attachments", "index-time", "total-downloads", "total-uploads", "client-downloads", "client-uploads",
    "total-download-speed", "total-upload-speed"}
FIXED = {
    "port", "total-connections", "client-connections", "login-timeout", "zeroconf", "legacy-tls", "show-addresses",
    "show-dot-files", "show-invisible-files", "ignore-expression", "attachments-folder", "search-method", "register",
    "tracker", "url", "bandwidth", "events-time"}
MANAGER = dict(password="secret", create_accounts=1, edit_accounts=1)


class SettingsTestCase(RightsTestCase):
    def start(self, config=None, **options):
        """With "manager", who can change settings, but not elevate."""
        users = rights_line(user_fields("manager", **MANAGER), "change-settings=1") + options.pop("users", "")
        return self.start_server(config, files={"users": self._default_users() + users, "groups": options.pop("groups", "")},
                                 **options)

    def session(self, server, name="admin", password="secret"):
        return self.extended(server, name, password, extension=SETTINGS_ONLY)

    def settings(self, connection):
        result = connection.run("SETTINGS")
        self.assertEqual(0, result.code)
        self.state = result.attributes["file"]
        return {message.fields[0]: message for message in result.messages if message.code == 650}

    def values(self, connection):
        return {name: message.fields[1] for name, message in self.settings(connection).items()}

    def change(self, connection, *arguments):
        """The code, the attributes, and what has changed."""
        result = connection.run("SETSETTINGS", *arguments)
        return result.code, result.attributes, {message.fields[0]: message.fields[1] for message in result.messages
                                                if message.code == 651}

    def assert_refused(self, connection, code, *arguments, **attributes):
        result = connection.run("SETSETTINGS", *arguments)
        self.assertEqual((code, attributes, []), (result.code, result.attributes, result.messages), arguments)

    def config(self, server):
        return server.read(server.config_path)

    def write_config(self, server, contents):
        server.write(server.config_path + ".new", contents)
        os.rename(server.config_path + ".new", server.config_path)


class SettingsTest(SettingsTestCase):
    def test_list(self):
        server = self.start({"tracker": ["wired://127.0.0.1/", "wired://localhost/\x1dx"], "ignore expression": "/^x/i",
                             "new accounts": "Nonsense", "connects time": "x", "history size": 5, "idle time": "0x10",
                             "picture size": 5000000, "picture space": 1000000})
        settings = self.settings(self.session(server))
        self.assertEqual(CHANGEABLE | FIXED, set(settings))
        self.assertEqual("writable", self.state)
        self.assertEqual(FIXED, {name for name, message in settings.items() if message.attributes.get("fixed") == "1"})
        self.assertEqual({"banner"}, {name for name, message in settings.items() if "default" not in message.attributes})
        values = {name: message.fields[1] for name, message in settings.items()}
        for name, value in {
                "name": "Test Server", "banner": "", "idle-time": "16", "new-accounts": "off", "new-accounts-group": "",
                "history-size": "1000000", "connects-time": "0", "pictures": "1", "attachments": "0", "port": str(server.port),
                "picture-size": "1000000", "message-pictures": "4", "total-connections": "400", "login-timeout": "30",
                "ignore-expression": "/^x/i", "attachments-folder": "Attachments", "search-method": "live",
                }.items():
            with self.subTest(name):
                self.assertEqual(value, values[name])
        # A separator in the file can not be taken for one of the message.
        self.assertRegex(values["tracker"], "^wired://127.0.0.1/\x1dwired://localhost/[^\x1d]?x$")
        defaults = {name: message.attributes.get("default") for name, message in settings.items()}
        for name, value in {"name": "Wired Server", "idle-time": "600", "ban-time": "1800", "new-accounts": "invite",
                            "history-time": "604800", "connects-time": "720", "picture-size": "10000000", "news-limit": "0",
                            "attachments": "1", "total-downloads": "10", "port": "2000"}.items():
            with self.subTest(name):
                self.assertEqual(value, defaults[name])

    def test_nothing_else_is_visible(self):
        server = self.start()
        result = self.session(server).run("SETTINGS")
        text = repr(result)
        for secret in (server.root, "certificate", "database", "cipher", "banlist"):
            self.assertNotIn(secret, text)

    def test_right(self):
        users = (rights_line(user_fields("no", **{**MANAGER, "elevate_privileges": 1}), "change-settings=0") +
                 rights_line(user_fields("editor", **MANAGER)) +
                 rights_line(user_fields("elevated", "secret", elevate_privileges=1)) +
                 rights_line(user_fields("visitor", create_accounts=0), "change-settings=1"))
        server = self.start(users=users)
        for name, password, code in (("no", "secret", 516), ("editor", "secret", 516), ("elevated", "secret", 516),
                                     ("visitor", "", 516), ("guest", "", 516), ("manager", "secret", 0), ("admin", "secret", 0)):
            with self.subTest(name):
                connection = self.session(server, name, password)
                self.assertEqual(code, connection.run("SETTINGS").code)
                self.assertEqual(code, connection.run("SETSETTINGS", "idle-time=%d" % (600 if code else 700)).code)
                effective = connection.run("PRIVILEGES").messages[-1].attributes["effective"].split()
                self.assertEqual(code == 0, "change-settings" in effective)
        self.assertIn("idle time = 700\n", self.config(server))

    def test_capability(self):
        server = self.start()
        connection = self.extended(server, "admin", "secret", extension=client.TAGS_ONLY)
        self.assertEqual((501, 501), (connection.run("SETTINGS").code, connection.run("SETSETTINGS", "name=x").code))
        plain = self.plain(server, "admin", "secret")
        self.assertEqual([501], plain.codes("SETTINGS"))
        self.assertEqual([501], plain.codes("SETSETTINGS", "name=x"))

    def test_change(self):
        server = self.start()
        connection = self.session(server)
        self.assertEqual((0, {}, {"name": "New #1 = x", "total-downloads": "0", "attachments": "1", "connects-time": "unlimited"}),
                         self.change(connection, "name=  New #1 = x ", "total-downloads=000", "attachments=1",
                                     "connects-time=unlimited", "unknown=5", "Name=y", "x"))
        values = self.values(connection)
        self.assertEqual(("New #1 = x", "0", "1", "unlimited"),
                         tuple(values[name] for name in ("name", "total-downloads", "attachments", "connects-time")))
        config = self.config(server)
        for line in ("name = New #1 = x", "total downloads = 0", "attachments = yes", "connects time = unlimited"):
            self.assertIn("\n" + line + "\n", "\n" + config)
        server.restart()
        self.assertEqual(values, self.values(self.session(server)))

    def test_values(self):
        server = self.start(groups=account_line(group_fields("Members")))
        connection = self.session(server)
        for arguments, code in (
                (["name=" + "x" * 201], 542), (["name=a\nregister = yes"], 542), (["name=a\rb"], 542), (["name=a\x85b"], 542),
                (["name=a\u2028b"], 542), (["name=a\0\nregister = yes"], 542), (["name=x\x1dy"], 542), (["description=" + "x" * 1001, "idle-time=60"], 542),
                (["banner=x"], 542), (["banner=" + base64.b64encode(b"GIF89a" + b"x" * 30).decode()], 542),
                (["banner=" + base64.b64encode(b"\xff\xd8\xff" + b"x" * 30).decode()], 542),
                (["banner=" + base64.b64encode(PNG + b"\0" * 49152).decode()], 542),
                (["idle-time=59"], 542), (["idle-time=-1"], 542), (["idle-time=1e3"], 542), (["idle-time=0x100"], 542),
                (["idle-time=4294967296"], 542), (["idle-time=99999999999999999999999999"], 542), (["idle-time=100.5"], 542),
                (["ban-time=59"], 542), (["ban-time=2592001"], 542), (["new-accounts=yes"], 542), (["new-accounts=OPEN"], 542),
                (["new-accounts-group=missing"], 540), (["new-accounts-group=Members:x"], 540), (["new-accounts-group=a\nb"], 540),
                (["history-size=999999"], 542), (["history-size=9223372036854775808"], 542), (["connects-time=x"], 542),
                (["connects-time=1000001"], 542), (["connects-time=07"], 542), (["pictures=2"], 542), (["pictures=yes"], 542),
                (["picture-size=0"], 542), (["picture-size=100000001"], 542), (["message-pictures=17"], 542),
                (["picture-space=1"], 542), (["index-time=299"], 542), (["total-upload-speed=1023"], 542),
                (["port=2000"], 516), (["register=1"], 516), (["tracker="], 516)):
            with self.subTest(arguments[0][:40]):
                before = self.config(server)
                self.assert_refused(connection, code, *arguments, "url=x" if code == 516 else "total-uploads=3",
                                    setting=arguments[0].split("=")[0])
                self.assertEqual(before, self.config(server))
        self.assertEqual("20", self.values(connection)["total-uploads"])

    def test_paths_and_unknown_names_are_ignored(self):
        """The client can not tell that they exist."""
        server = self.start()
        connection = self.session(server)
        before = self.config(server)
        self.assertEqual((0, {}, {}), self.change(connection, "files=/", "certificate=x", "users=x", "banlist=x", "database=",
                                                  "ban time=99", "=", "", "control-cipher=NULL", "name"))
        self.assertEqual(before, self.config(server))

    def test_extremes(self):
        server = self.start()
        connection = self.session(server)
        values = {"history-size": "9223372036854775807", "picture-space": "9223372036854775807", "idle-time": "4294967295",
                  "ban-time": "2592000", "history-time": "4294967295", "connects-time": "1000000", "news-limit": "4294967295",
                  "index-time": "300", "total-download-speed": "4294967295", "description": "\u00e4" * 500, "name": "\U0001f600" * 50}
        self.assertEqual((0, {}, values), self.change(connection, *("%s=%s" % item for item in values.items())))
        self.assertEqual((0, {}, {"picture-space": "0", "index-time": "0", "total-download-speed": "0", "history-time": "0"}),
                         self.change(connection, "picture-space=0", "index-time=0", "total-download-speed=0", "history-time=0"))

    def test_default(self):
        """An empty value removes the setting from the file."""
        server = self.start({"idle time": 900, "news limit": 7, "picture space": 1000000})
        connection = self.session(server)
        code, attributes, changes = self.change(connection, "idle-time=", "news-limit= ", "name=", "description=", "attachments=",
                                                "picture-space=")
        self.assertEqual((0, {}, {"idle-time": "600", "news-limit": "0", "name": "Wired Server", "description": "Wired Server",
                                  "attachments": "1", "picture-space": "1000000000", "picture-size": "10000000"}),
                         (code, attributes, changes))
        for name in ("idle time", "news limit", "name", "description", "attachments", "picture space"):
            self.assertNotRegex(self.config(server), "(?m)^%s" % name)

    def test_file_keeps_everything_else(self):
        server = self.start(start=False)
        lines = self.config(server)
        lines = ("# My server\n\n#ban time = 5\n#idle time = 1800\n#  name = none\n" + lines.replace("idle time = 600\n", "")
                 .replace("ban time = 1800\n", " Ban Time=5\nban time = 1000\n\t# last\nBAN TIME =2000\n") + "# end")
        self.write_config(server, lines)
        os.chmod(server.config_path, 0o640)
        server.start()
        connection = self.session(server)
        self.assertEqual("2000", self.values(connection)["ban-time"])
        self.assertEqual(0, self.change(connection, "ban-time=3000", "idle-time=700", "news-limit=3")[0])
        expected = (lines.replace(" Ban Time=5\nban time = 1000\n\t# last\nBAN TIME =2000\n", "ban time = 3000\n\t# last\n")
                    .replace("#idle time = 1800\n", "#idle time = 1800\nidle time = 700\n") + "\nnews limit = 3\n")
        self.assertEqual(expected, self.config(server))
        self.assertEqual(lines, server.read(server.config_path + ".previous"))
        for path in (server.config_path, server.config_path + ".previous"):
            self.assertEqual(0o640, os.stat(path).st_mode & 0o7777)
        self.assertEqual([], [name for name in os.listdir(server.root) if re.search(r"conf\.(?!previous)", name)])

    def test_file_with_other_line_ends(self):
        server = self.start(start=False)
        self.write_config(server, self.config(server).replace("\n", "\r\n"))
        server.start()
        connection = self.session(server)
        self.assertEqual((0, {}, {"ban-time": "3000", "news-limit": "3"}), self.change(connection, "ban-time=3000", "news-limit=3"))
        self.assertNotRegex(self.config(server), r"[^\r]\n")

    def test_link(self):
        """The file that a link leads to is the one that changes."""
        server = self.start(start=False)
        os.mkdir(server.path("etc"))
        os.rename(server.config_path, server.path("etc", "real.conf"))
        os.symlink("etc/real.conf", server.config_path)
        server.start()
        self.assertEqual(0, self.change(self.session(server), "news-limit=3")[0])
        self.assertTrue(os.path.islink(server.config_path))
        self.assertIn("news limit = 3\n", server.read("etc/real.conf"))
        self.assertTrue(os.path.exists(server.path("etc", "real.conf.previous")))

    def test_others_are_told(self):
        """Only those who may read the settings, also after a reload."""
        server = self.start()
        admin, manager = self.session(server), self.session(server, "manager")
        others = [self.session(server, "guest", ""), self.plain(server, "admin", "secret"),
                  self.extended(server, "admin", "secret", extension=client.TAGS_ONLY)]
        self.assertEqual({"ban-time": "3000"}, self.change(admin, "ban-time=3000", "idle-time=600")[2])
        message = manager.wait_for(651)
        self.assertEqual((["ban-time", "3000"], {"default": "1800"}), (message.fields, message.attributes))
        self.reload(server, ban_time=4000, legacy_tls="yes")
        for connection in (admin, manager):
            self.assertEqual({"ban-time": "4000", "legacy-tls": "1"},
                             {message.fields[0]: message.fields[1] for message in connection.sync() if message.code == 651})
        for connection in others:
            self.assertEqual([], [message for message in connection.sync() if message.code in (650, 651)])

    def test_effect(self):
        """At once, for messages that other clients know as well."""
        server = self.start({"index": "index", "attachments": "yes"}, groups=account_line(group_fields("Members")))
        plain = self.plain(server)
        watcher = self.extended(server)
        watcher.sync()
        connection = self.session(server)
        result = connection.run("SETSETTINGS", "name=Other", "new-accounts=open", "new-accounts-group=Members", "history-time=60")
        self.assertEqual(0, result.code)
        self.assertEqual({200, 210, 651}, {message.code for message in result.messages})
        # The index that is ready causes one as well, also before the change.
        plain.wait_for(200, match=lambda message: message.fields[2] == "Other")
        parameters = watcher.wait_for(210).fields[1].split(" ")
        self.assertIn("register=open", parameters)
        self.assertIn("history=60", parameters)
        self.assertEqual([], [message for message in plain.sync() if message.code != 302 and message.fields[2:3] != ["Test Server"]])

    def test_limits_of_transfers(self):
        server = self.start({"client downloads": 1})
        guest = self.login(server)
        guest.request("GET", "/readme.txt", 0, reply=400)
        connection = self.session(server)
        guest.request("GET", "/folder/inner.txt", 0, reply=401)
        self.assertEqual(0, self.change(connection, "client-downloads=2")[0])
        self.assertEqual("/folder/inner.txt", guest.wait_for(400).fields[0])

    def test_too_many(self):
        """For all users together, but not for commands that fail before."""
        server = self.start()
        admin, manager, guest = self.session(server), self.session(server, "manager"), self.extended(server, extension=SETTINGS_ONLY)
        for _ in range(10):
            self.assertEqual(542, admin.run("SETSETTINGS", "idle-time=1").code)
            self.assertEqual(516, guest.run("SETSETTINGS", "idle-time=70").code)
        for number in range(6):
            self.assertEqual(0, self.change((admin, manager)[number % 2], "idle-time=%d" % (100 + number))[0])
        for connection in (admin, manager):
            result = connection.run("SETSETTINGS", "idle-time=200")
            self.assertEqual(541, result.code)
            self.assertTrue(0 < int(result.attributes["retry"]) <= 61)
        self.assertEqual("105", self.values(admin)["idle-time"])

    def test_does_not_affect_the_idle_time(self):
        server = self.start()
        connection = self.session(server)
        other = self.login(server, "admin")
        idle = other.info(connection.uid)["idle_time"]
        time.sleep(1.1)
        self.settings(connection)
        self.assertEqual(idle, other.info(connection.uid)["idle_time"])


class BannerTest(SettingsTestCase):
    def banner(self, connection):
        return connection.request("BANNER", reply=203).fields[0]

    def banners(self, server):
        return sorted(name for name in os.listdir(server.root) if "banner" in name)

    def test_banner(self):
        server = self.start(start=False)
        server.write("own.png", b"\x89PNG own")
        server.settings["banner"] = "own.png"
        server.write_config()
        server.start()
        connection, first, second = self.session(server), base64.b64encode(PNG).decode(), base64.b64encode(PNG + b"\1" * 3).decode()
        self.assertEqual({"banner": ""}, self.change(connection, "banner=" + first)[2])
        self.assertEqual(first, self.banner(self.login(server)))
        self.assertEqual({"banner": ""}, self.change(connection, "banner=" + second)[2])
        self.assertEqual(second, self.banner(self.login(server)))
        self.assertEqual(1, len(self.banners(server)))
        server.restart()
        connection = self.session(server)
        self.assertEqual(second, self.banner(connection))
        self.assertEqual({"banner": ""}, self.change(connection, "banner=")[2])
        self.assertEqual("", self.banner(connection))
        self.assertEqual([], self.banners(server))
        # Not one of the server.
        self.assertTrue(os.path.exists(server.path("own.png")))

    def test_banner_whose_file_is_missing(self):
        server = self.start()
        connection = self.session(server)
        banner = base64.b64encode(PNG).decode()
        self.change(connection, "banner=" + banner)
        os.remove(server.path(*self.banners(server)))
        self.assertEqual((0, {}, {"banner": ""}), self.change(connection, "banner=" + banner))
        self.assertEqual(banner, self.banner(connection))

    def test_refused_banner_is_not_kept(self):
        server = self.start()
        connection = self.session(server, "manager")
        self.assert_refused(connection, 540, "banner=" + base64.b64encode(PNG).decode(), "new-accounts-group=x", setting="new-accounts-group")
        self.assertEqual([], self.banners(server))


class NewAccountsTest(SettingsTestCase):
    def test_no_more_than_the_own_rights(self):
        groups = (account_line(group_fields("Members", download=1)) + account_line(group_fields("Uploaders", upload_anywhere=1)) +
                  rights_line(group_fields("Moderators"), "moderate=1"))
        for name, setting, group, refused in (
                ("manager", "open", "Members", False), ("manager", "invite", "Uploaders", True), ("manager", "off", "Uploaders", False),
                ("manager", "open", "Moderators", True), ("admin", "open", "Uploaders", False)):
            with self.subTest((name, setting, group)):
                server = self.start({"new accounts": "off", "new accounts group": group}, groups=groups)
                self.allow_download(server)
                connection = self.session(server, name)
                if refused:
                    self.assert_refused(connection, 516, "new-accounts=" + setting, "ban-time=70", setting="new-accounts")
                else:
                    self.assertEqual(0, self.change(connection, "new-accounts=" + setting, "ban-time=70")[0])

    def allow_download(self, server):
        admin = self.login(server, "admin")
        fields = user_fields("manager", **{**MANAGER, "download": 1})
        self.assertEqual([], admin.codes("EDITUSER", *fields))

    def test_group(self):
        groups = account_line(group_fields("Members")) + account_line(group_fields("Uploaders", upload_anywhere=1))
        server = self.start({"new accounts": "open", "new accounts group": "Uploaders"}, groups=groups)
        connection = self.session(server, "manager")
        # What was set before stays allowed.
        self.assertEqual(0, self.change(connection, "new-accounts=open", "new-accounts-group=Uploaders", "ban-time=70")[0])
        self.assert_refused(connection, 516, "new-accounts=invite", setting="new-accounts")
        self.assertEqual(0, self.change(connection, "new-accounts-group=Members")[0])
        self.assert_refused(connection, 516, "new-accounts=off", "new-accounts-group=Uploaders", setting="new-accounts-group")

    def test_group_while_nobody_can_register(self):
        """Somebody else can change that later without looking at the group."""
        groups = account_line(group_fields("Members")) + account_line(group_fields("Uploaders", upload_anywhere=1))
        server = self.start({"new accounts": "off", "new accounts group": "Members"}, groups=groups)
        connection = self.session(server, "manager")
        self.assert_refused(connection, 516, "new-accounts-group=Uploaders", setting="new-accounts-group")
        self.assertEqual(0, self.change(self.session(server), "new-accounts-group=Uploaders")[0])
        self.assertEqual(0, self.change(connection, "new-accounts=off", "ban-time=80")[0])
        self.assert_refused(connection, 516, "new-accounts=open", setting="new-accounts")


class FileTest(SettingsTestCase):
    def test_changed_by_hand(self):
        """Nothing that somebody has not finished takes effect."""
        server = self.start()
        connection = self.session(server)
        config = self.config(server)
        for contents in (config + "ban time = 7000\n", config + "# comment\n", config + "nonsense\n", ""):
            with self.subTest(contents[-20:]):
                self.write_config(server, contents)
                self.assertEqual("1800", self.values(connection)["ban-time"])
                self.assertEqual("changed", self.state)
                self.assert_refused(connection, 500, "idle-time=700", file="changed")
                self.assertEqual(contents, self.config(server))
                self.assertEqual("600", self.values(connection)["idle-time"])
        # Once it is read again, everything is as before.
        self.write_config(server, config + "ban time = 7000\n")
        server.restart()
        connection = self.session(server)
        self.assertEqual((0, {"idle-time": "700"}), self.change(connection, "idle-time=700")[::2])
        self.write_config(server, self.config(server) + "ban time = 8000\n")
        self.settings(connection)
        self.assertEqual("changed", self.state)
        server.send_signal(signal.SIGHUP)
        self.assertEqual("8000", connection.wait_for(651).fields[1])
        self.assertEqual((0, {"idle-time": "800"}), self.change(connection, "idle-time=800")[::2])
        self.assertEqual(("8000", "writable"), (self.values(connection)["ban-time"], self.state))

    def test_file_missing(self):
        server = self.start()
        connection = self.session(server)
        os.rename(server.config_path, server.path("away"))
        self.settings(connection)
        self.assertEqual("unwritable", self.state)
        self.assert_refused(connection, 500, "idle-time=700", file="unwritable")
        self.assertFalse(os.path.exists(server.config_path))

    def test_write_protected(self):
        server = self.start()
        connection = self.session(server)
        os.chmod(server.config_path, 0o444)
        self.settings(connection)
        self.assertEqual("unwritable", self.state)
        self.assert_refused(connection, 500, "idle-time=700", file="unwritable")
        os.chmod(server.config_path, 0o644)
        os.mkdir(server.path("etc"))
        os.rename(server.config_path, server.path("etc", "x.conf"))
        os.symlink("etc/x.conf", server.config_path)
        os.chmod(server.path("etc"), 0o500)
        self.addCleanup(os.chmod, server.path("etc"), 0o700)
        self.assert_refused(connection, 500, "idle-time=700", "banner=" + base64.b64encode(PNG).decode(), file="unwritable")
        os.chmod(server.path("etc"), 0o700)
        self.settings(connection)
        self.assertEqual("writable", self.state)
        self.assertEqual(0, self.change(connection, "idle-time=700")[0])

    def test_other_reasons(self):
        """If the server can't read the accounts, nobody is told that something is wrong with the file."""
        server = self.start({"new accounts": "open", "new accounts group": "Members"}, groups=account_line(group_fields("Members")))
        connection = self.session(server, "manager")
        os.rename(server.path("database"), server.path("away"))
        self.assertEqual((500, {}), self.change(connection, "new-accounts=invite")[:2])
        self.assertEqual("open", self.values(connection)["new-accounts"])

    def test_folder_is_locked(self):
        """Like Wired Classic Server.app does while it writes."""
        server = self.start()
        connection = self.session(server)
        descriptor = os.open(server.root, os.O_RDONLY)
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        tag = connection.send_tagged("SETSETTINGS", "idle-time=700")
        time.sleep(0.5)
        self.write_config(server, self.config(server) + "ban time = 7000\n")
        os.close(descriptor)
        result = connection.result(tag)
        self.assertEqual((500, {"file": "changed"}), (result.code, result.attributes))
        self.assertNotIn("700\n", self.config(server).replace("7000\n", ""))

    def test_at_the_same_time(self):
        """Commands, reloads and another program that follows the rules: nobody undoes what another one has changed."""
        server = self.start()
        connections = [self.session(server) for _ in range(6)]
        names = ("idle-time", "ban-time", "news-limit", "total-downloads", "client-uploads", "message-pictures")
        results = [None] * 6

        def change(number):
            for _ in range(200):
                result = connections[number].run("SETSETTINGS", "%s=%d" % (names[number], 60 + number if number < 2 else number))
                results[number] = result
                if result.code != 500:
                    return
                time.sleep(0.05)

        def write():
            descriptor = os.open(server.root, os.O_RDONLY)
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            self.write_config(server, self.config(server) + "bandwidth = 5000\n")
            os.close(descriptor)
            server.send_signal(signal.SIGHUP)

        threads = [threading.Thread(target=change, args=(number,)) for number in range(6)] + [threading.Thread(target=write)]
        random.shuffle(threads)
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        codes = [result.code for result in results]
        self.assertTrue(set(codes) <= {0, 541}, codes)
        config = self.config(server)
        self.assertIn("bandwidth = 5000\n", config)
        for number, code in enumerate(codes):
            line = "%s = %d\n" % (names[number].replace("-", " "), 60 + number if number < 2 else number)
            self.assertEqual(code == 0, line in config, line)
        wait_until(lambda: self.values(connections[0])["bandwidth"] == "5000" and self.state == "writable")
        self.assert_alive(server)

    def test_right_is_lost_meanwhile(self):
        server = self.start()
        os.mkdir(server.path("etc"))
        os.rename(server.config_path, server.path("etc", "x.conf"))
        os.symlink("etc/x.conf", server.config_path)
        connection = self.session(server, "manager")
        descriptor = os.open(server.path("etc"), os.O_RDONLY)
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        tag = connection.send_tagged("SETSETTINGS", "idle-time=700")
        time.sleep(0.3)
        self.assertEqual(0, self.session(server).run("EDITUSER", *user_fields("manager", **MANAGER), "rights=change-settings=0").code)
        os.close(descriptor)
        self.assertEqual(516, connection.result(tag).code)
        self.assertEqual("600", self.values(self.session(server))["idle-time"])

    def test_killed(self):
        """Whenever it happens, the file is the old one or the new one."""
        server = self.start()
        for number in range(12):
            connection = self.session(server)
            before = self.config(server)
            connection.send_tagged("SETSETTINGS", "idle-time=%d" % (1000 + number), "description=" + "x" * 1000)
            time.sleep(random.random() * 0.03)
            server.process.kill()
            server.process.wait()
            after = self.config(server)
            if after != before:
                self.assertIn("idle time = %d\n" % (1000 + number), after)
                self.assertEqual(len(before.splitlines()), len(after.splitlines()))
            server.start()
            self.assertEqual("writable", self.settings(self.session(server)) and self.state)
