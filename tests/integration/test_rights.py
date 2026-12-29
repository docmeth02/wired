"""Wired 1.2: rights of accounts and groups, and that nobody hands out more than they have (RFC 4, section 5.4)."""

import fcntl
import os
import re
import threading
import time
import unittest

import client
from harness import DaemonTestCase, account_line, group_fields, user_fields, wait_until
from test_extensions import ExtensionsTestCase
from test_identities import IdentityTestCase

RIGHTS_ONLY = "x1 draft=1 rights=1"
EVERYBODY = {"change-password", "page-sysop", "read-latest", "style-text", "read-boards", "react", "edit-profile"}
MEMBERS = {"read-history", "read-connects", "start-topics", "write-replies", "send-pictures"}
DERIVED = {
    "create_accounts": {"invite", "approve-accounts"},
    "edit_accounts": {"manage-boards"},
    "kick_users": {"answer-pages"},
    "ban_users": {"answer-pages"},
    "clear_news": {"moderate"},
}
# "hide-activity" follows from nothing.
RIGHTS = EVERYBODY | MEMBERS | set().union(*DERIVED.values())
# From the privileges to edit accounts and to elevate together.
ELEVATED = {"change-settings", "read-events"}
MANAGER = dict(password="secret", create_accounts=1, edit_accounts=1, delete_accounts=1)


def rights_line(fields, rights=None, files=""):
    """The line of an account with a setting of its rights."""
    return account_line(fields + [files] + (["rights=" + rights] if rights is not None else []))


class RightsTestCase(ExtensionsTestCase, IdentityTestCase):
    def start(self, users="", groups="", **options):
        """With "manager", who has the privileges for accounts, but can not elevate."""
        return self.start_server(files={
            "users": self._default_users() + account_line(user_fields("manager", **MANAGER)) + users,
            "groups": groups}, **options)

    def sessions(self, server, name="manager", password="secret"):
        """Plain and extended ones have to obey the same rules."""
        plain = self.login(server, name, password)
        yield "plain", lambda *command: next(iter(plain.codes(*command)), 0)
        with_tags = self.extended(server, name, password, extension=client.TAGS_ONLY)
        yield "without the capability", lambda *command: with_tags.run(*command).code
        extended = self.extended(server, name, password, extension=RIGHTS_ONLY)
        yield "extended", lambda *command: extended.run(*command).code

    def account(self, connection, name, command="READUSER"):
        """What was set of the rights, and what results."""
        result = connection.run(command, name)
        self.assertEqual(0, result.code)
        message, = [message for message in result.messages if message.code in (600, 601)]
        return message.attributes["rights"], set(message.attributes["effective"].split())

    def setting(self, server, account, name="users"):
        """The rights as they are stored."""
        found = re.search(r":rights=([^:]*)", self.line(server, account, name))
        return found and found[1]


class ProtocolTest(RightsTestCase):
    def test_effective(self):
        server = self.start(
            users=rights_line(user_fields("guests")) + rights_line(user_fields("set", "secret"), "invite=1 page-sysop=0"),
            groups=account_line(group_fields("group")) + rights_line(group_fields("editors", edit_accounts=1), "moderate=1"))
        manager = self.extended(server, "manager", "secret", extension=RIGHTS_ONLY)
        everybody = EVERYBODY | MEMBERS
        for command, name, expected in (
                ("READUSER", "guests", ("", EVERYBODY)),
                ("READUSER", "set", ("invite=1 page-sysop=0", everybody - {"page-sysop"} | {"invite"})),
                ("READUSER", "admin", ("", RIGHTS | ELEVATED)),
                ("READGROUP", "group", ("", everybody)),
                ("READGROUP", "editors", ("moderate=1", everybody | {"manage-boards", "moderate"}))):
            with self.subTest(name):
                self.assertEqual(expected, self.account(manager, name, command))
        for privilege, derived in DERIVED.items():
            with self.subTest(privilege):
                self.assertEqual([], self.login(server, "admin").codes("EDITUSER", *user_fields("guests", **{privilege: 1})))
                self.assertEqual(("", EVERYBODY | derived), self.account(manager, "guests"))

    def test_only_with_the_capability(self):
        server = self.start(groups=account_line(group_fields("group")))
        for extension in (client.TAGS_ONLY, "x1 draft=1 transfers=1 entries=1 style=1 change=1"):
            connection = self.extended(server, "manager", "secret", extension=extension)
            for command in (("READUSER", "manager"), ("READGROUP", "group")):
                with self.subTest(command, extension=extension):
                    self.assertEqual({}, connection.run(*command).messages[-1].attributes)
        plain = self.login(server, "manager", "secret")
        self.assertEqual((26, 24, 23), tuple(len(plain.request(*command, reply=reply).fields) for *command, reply in (
            ("READUSER", "manager", 600), ("READGROUP", "group", 601), ("PRIVILEGES", 602))))
        manager = self.extended(server, "manager", "secret", extension=RIGHTS_ONLY)
        message = manager.run("PRIVILEGES").messages[-1]
        self.assertEqual({"effective"}, set(message.attributes))
        self.assertEqual(RIGHTS - {"answer-pages", "moderate"}, set(message.attributes["effective"].split()))

    def test_set_and_derive_again(self):
        server = self.start(users=account_line(user_fields("target", "secret")), groups=account_line(group_fields("target")))
        admin = self.extended(server, "admin", "secret", extension=RIGHTS_ONLY)
        everybody = EVERYBODY | MEMBERS
        for kind, fields, read in (("USER", lambda name: user_fields(name, "secret"), "READUSER"),
                                   ("GROUP", group_fields, "READGROUP")):
            for changes, setting, effective in (
                    (None, "", everybody),
                    ("rights=", "", everybody),
                    ("rights=invite=1 style-text=0", "invite=1 style-text=0", everybody - {"style-text"} | {"invite"}),
                    (None, "invite=1 style-text=0", everybody - {"style-text"} | {"invite"}),
                    ("rights=", "invite=1 style-text=0", everybody - {"style-text"} | {"invite"}),
                    ("rights=moderate=1 later-version=1", "invite=1 style-text=0 moderate=1",
                     everybody - {"style-text"} | {"invite", "moderate"}),
                    ("rights=style-text= moderate=0", "invite=1 moderate=0", everybody | {"invite"}),
                    ("rights=invite= moderate=", "", everybody)):
                with self.subTest(kind, changes=changes):
                    result = admin.run("EDIT" + kind, *fields("target"), *([changes] if changes else []))
                    self.assertEqual(0, result.code)
                    self.assertEqual((setting, effective), self.account(admin, "target", read))
            self.assertEqual(0, admin.run("CREATE" + kind, *fields("new"), "rights=invite=1 later-version=1").code)
            self.assertEqual(("invite=1", everybody | {"invite"}), self.account(admin, "new", read))

    def test_malformed(self):
        server = self.start(users=account_line(user_fields("target")), groups=account_line(group_fields("target")))
        admin = self.extended(server, "admin", "secret", extension=RIGHTS_ONLY)
        before = server.read("users"), server.read("groups")
        for value in ("invite", "invite=2", "invite=1  moderate=1", " invite=1", "invite=1 ", "invite=1 invite=0", "=1",
                      "invite=1:x", "invite=1\nx", "Invite=1", " ".join("right%d=1" % number for number in range(400))):
            for kind, fields in (("USER", user_fields), ("GROUP", group_fields)):
                with self.subTest(value[:40], kind=kind):
                    self.assertEqual(542, admin.run("EDIT" + kind, *fields("target"), "rights=" + value).code)
                    self.assertEqual(542, admin.run("CREATE" + kind, *fields("new"), "rights=" + value).code)
        self.assertEqual(before, (server.read("users"), server.read("groups")))

    def test_other_attributes_are_no_folder(self):
        """Behind the fields, old programs can send the folder of an account. Here it would be an attribute."""
        server = self.start(users=rights_line(user_fields("target"), files="/folder"))
        admin = self.extended(server, "admin", "secret", extension=RIGHTS_ONLY)
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("target"), "later=1", "rights=invite=1").code)
        self.assertIn(":/folder:", self.line(server, "target"))
        self.assertEqual("invite=1", self.setting(server, "target"))
        # Without the capability, the attribute is none.
        plain = self.login(server, "admin")
        self.assertEqual([], plain.codes("EDITUSER", *user_fields("target"), "/folder", "rights=moderate=1"))
        self.assertEqual("invite=1", self.setting(server, "target"))

    def test_unknown_ones_are_kept(self):
        server = self.start(users=rights_line(user_fields("target"), "newer=1 bad later=0"))
        admin = self.extended(server, "admin", "secret", extension=RIGHTS_ONLY)
        self.assertEqual("newer=1 later=0", self.account(admin, "target")[0])
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("target"), "rights=newer=0 later= invite=1").code)
        self.assertEqual("newer=1 bad later=0 invite=1", self.setting(server, "target"))

    def test_changes_apply_at_once(self):
        server = self.start(users=account_line(user_fields("target", "secret", "group")),
                            groups=account_line(group_fields("group")))
        admin = self.extended(server, "admin", "secret", extension=RIGHTS_ONLY)
        target = self.extended(server, "target", "secret", extension=RIGHTS_ONLY)
        admin.run("EDITGROUP", *group_fields("group"), "rights=invite=1 page-sysop=0")
        effective = set(target.wait_for(602).attributes["effective"].split())
        self.assertEqual(EVERYBODY | MEMBERS | {"invite"} - {"page-sysop"}, effective | {"page-sysop"})
        self.assertNotIn("page-sysop", effective)


class HandingOutTest(RightsTestCase):
    """Every way to an account with more than the own one. "manager" has all rights but these two."""

    MISSING = {"answer-pages": "kick_users", "moderate": "clear_news"}

    def test_set_rights(self):
        server = self.start(users=account_line(user_fields("target")), groups=account_line(group_fields("target")))
        manager = self.extended(server, "manager", "secret", extension=RIGHTS_ONLY)
        before = server.read("users"), server.read("groups")
        for kind, fields in (("USER", user_fields), ("GROUP", group_fields)):
            for right in self.MISSING:
                with self.subTest(right, kind=kind):
                    self.assertEqual(516, manager.run("EDIT" + kind, *fields("target"), "rights=%s=1" % right).code)
                    self.assertEqual(516, manager.run("CREATE" + kind, *fields("new"), "rights=%s=1" % right).code)
        self.assertEqual(before, (server.read("users"), server.read("groups")))
        for right in RIGHTS - set(self.MISSING):
            self.assertEqual(0, manager.run("EDITUSER", *user_fields("target"), "rights=%s=1" % right).code)

    def test_own_account_and_group(self):
        server = self.start(users=account_line(user_fields("member", group="managers", **MANAGER)),
                            groups=account_line(group_fields("managers", create_accounts=1, edit_accounts=1)))
        for name in ("manager", "member"):
            connection = self.extended(server, name, "secret", extension=RIGHTS_ONLY)
            group = "managers" if name == "member" else ""
            with self.subTest(name):
                self.assertEqual(516, connection.run("EDITUSER", *user_fields(name, "secret", group, **{
                    key: value for key, value in MANAGER.items() if key != "password"}), "rights=moderate=1").code)
        member = self.extended(server, "member", "secret", extension=RIGHTS_ONLY)
        self.assertEqual(516, member.run("EDITGROUP", *group_fields("managers", create_accounts=1, edit_accounts=1),
                                         "rights=moderate=1").code)

    def test_password_of_a_stronger_account(self):
        """Whoever sets the password can log in with it."""
        server = self.start(
            users=rights_line(user_fields("moderator", "secret"), "moderate=1") +
            rights_line(user_fields("later", "secret"), "newer=1") +
            account_line(user_fields("kicker", "secret", kick_users=1)) +
            account_line(user_fields("grouped", "secret", "group")) +
            rights_line(user_fields("shadow", "secret", "weak"), "moderate=1") +
            rights_line(user_fields("folder", "secret"), files="") +
            rights_line(user_fields("denied", "secret"), "newer=0 moderate=0"),
            groups=rights_line(group_fields("group"), "moderate=1") + account_line(group_fields("weak")))
        for session, code in self.sessions(server):
            for name, group in (("moderator", ""), ("later", ""), ("grouped", "group"), ("shadow", "weak")):
                with self.subTest(session, name=name):
                    line = self.line(server, name)
                    self.assertEqual(516, code("EDITUSER", *user_fields(name, "other", group)))
                    self.assertEqual(line, self.line(server, name))
            with self.subTest(session, name="kicker"):
                self.assertEqual(516, code("EDITUSER", *user_fields("kicker", "other", kick_users=1)))
            for name in ("folder", "denied"):
                with self.subTest(session, name=name):
                    self.assertEqual(0, code("EDITUSER", *user_fields(name, "other")))
        self.login(server, "moderator", "secret")

    def test_right_can_be_removed_from_a_stronger_account(self):
        server = self.start(users=rights_line(user_fields("target", "secret"), "moderate=1") +
                            account_line(user_fields("kicker", "secret", kick_users=1)) +
                            account_line(user_fields("other", "secret", kick_users=1)))
        manager = self.extended(server, "manager", "secret", extension=RIGHTS_ONLY)
        self.assertEqual(0, manager.run("EDITUSER", *user_fields("target", "other"), "rights=moderate=0").code)
        self.assertEqual(516, manager.run("EDITUSER", *user_fields("kicker", kick_users=1), "rights=answer-pages=0").code)
        self.assertEqual(0, manager.run("EDITUSER", *user_fields("kicker", "other"), "rights=answer-pages=0").code)
        # The right goes with the privilege that it is derived from.
        self.assertEqual(0, manager.run("EDITUSER", *user_fields("other", "other")).code)
        self.assertEqual(("moderate=0", "answer-pages=0"), (self.setting(server, "target"), self.setting(server, "kicker")))

    def test_right_without_power(self):
        """Who edits accounts can give and take "hide-activity" without having it, but nothing else because of it."""
        server = self.start(
            users=account_line(user_fields("target", "secret")) +
            rights_line(user_fields("hidden", "secret"), "hide-activity=1") +
            rights_line(user_fields("moderator", "secret"), "hide-activity=1 moderate=1"),
            groups=rights_line(group_fields("hidden"), "hide-activity=1") + account_line(group_fields("group")))
        manager = self.extended(server, "manager", "secret", extension=RIGHTS_ONLY)
        for command, read, fields in (("EDITUSER", "READUSER", user_fields("target", "other")), ("EDITGROUP", "READGROUP", group_fields("group"))):
            for value in "10":
                self.assertEqual(0, manager.run(command, *fields, "rights=hide-activity=" + value).code)
                setting, effective = self.account(manager, fields[0], read)
                self.assertEqual(("hide-activity=" + value, value == "1"), (setting, "hide-activity" in effective))
            self.assertEqual(516, manager.run(command, *fields, "rights=hide-activity=1 moderate=1").code)
        self.assertEqual(0, manager.run("CREATEUSER", *user_fields("new", "secret"), "rights=hide-activity=1").code)
        self.assertEqual("hide-activity=1", self.setting(server, "new"))
        for session, code in self.sessions(server):
            with self.subTest(session):
                self.assertEqual(0, code("EDITUSER", *user_fields("hidden", "other")))
                self.assertEqual(0, code("EDITUSER", *user_fields("target", "other", "hidden")))
                self.assertEqual(0, code("EDITGROUP", *group_fields("hidden")))
                self.assertEqual(516, code("EDITUSER", *user_fields("moderator", "other")))
        self.assertEqual("hide-activity=1", self.setting(server, "hidden"))
        self.assertEqual("hide-activity=1", self.setting(server, "hidden", "groups"))

    def test_group_that_gives_more(self):
        server = self.start(
            users=account_line(user_fields("target")),
            groups=rights_line(group_fields("right"), "moderate=1") +
            rights_line(group_fields("later"), "newer=1") +
            rights_line(group_fields("derived", clear_news=1), "moderate=0") +
            account_line(group_fields("same")))
        for session, code in self.sessions(server):
            for group in ("right", "later", "derived"):
                with self.subTest(session, group=group):
                    self.assertEqual(516, code("CREATEUSER", *user_fields("new", "", group)))
                    self.assertEqual(516, code("EDITUSER", *user_fields("target", "", group)))
                    self.assertEqual(516, code("EDITGROUP", *group_fields(group, clear_news=group == "derived")))
            with self.subTest(session, group="same"):
                self.assertEqual(0, code("EDITUSER", *user_fields("target", "", "same")))
                self.assertEqual(0, code("EDITUSER", *user_fields("target")))

    def test_limited_group_with_member_rights(self):
        """A guest in a group does not get what only members have, but a password makes a member of it."""
        server = self.start(
            users=rights_line(user_fields("limited", **MANAGER), "read-history=0 start-topics=0") +
            account_line(user_fields("target", "", "group")),
            groups=account_line(group_fields("group")))
        for session, code in self.sessions(server, "limited"):
            with self.subTest(session):
                self.assertEqual(0, code("EDITUSER", *user_fields("target", "", "group")))
                self.assertEqual(516, code("EDITUSER", *user_fields("target", "other", "group")))
                self.assertEqual(516, code("CREATEUSER", *user_fields("new", "other", "group")))

    def test_removed_password(self):
        """The sessions of a member stay that, so they would get what members have from another group or from the own line."""
        privileges = dict(create_accounts=1, edit_accounts=1, delete_accounts=1)
        for index in range(3):
            server = self.start(
                users=account_line(user_fields("limited", "secret", "limited", **privileges)) +
                rights_line(user_fields("target", "secret", "limited"), "read-history=0 start-topics=0 write-replies=0"),
                groups=rights_line(group_fields("limited", **privileges), "read-history=0 start-topics=0 write-replies=0") +
                account_line(group_fields("open", **privileges)))
            session, code = list(self.sessions(server, "limited"))[index]
            with self.subTest(session), self.login(server, "target", "secret") as target:
                for group in ("open", "limited"):
                    self.assertEqual(516, code("EDITUSER", *user_fields("limited", "", group, **privileges)))
                self.assertEqual(516, code("EDITUSER", *user_fields("target", "", "open")))
                self.assertEqual(0, code("EDITUSER", *user_fields("target", "", "limited")))
                self.assertEqual(516, code("EDITUSER", *user_fields("target", "", "open")))
                target.close()
                wait_until(lambda: code("EDITUSER", *user_fields("target", "", "open")) == 0)
                # Somebody else has removed it.
                self.assertEqual([], self.login(server, "admin").codes("EDITUSER", *user_fields("limited", "", "limited", **privileges)))
                code("PRIVILEGES")        # the change has caused a 602
                self.assertEqual(516, code("DELETEGROUP", "limited"))
            server.stop()

    def test_missing_group(self):
        """Somebody can create it later, with whatever privileges. It has none now that could be compared."""
        server = self.start(users=account_line(user_fields("target")) + account_line(user_fields("orphan", "", "lost")))
        for session, code in self.sessions(server):
            with self.subTest(session):
                self.assertEqual(516, code("CREATEUSER", *user_fields("new", "", "missing")))
                self.assertEqual(516, code("EDITUSER", *user_fields("target", "", "missing")))
                self.assertEqual(516, code("EDITUSER", *user_fields("orphan", "", "missing")))
                self.assertEqual(0, code("EDITUSER", *user_fields("orphan", "", "lost")))
        self.assertEqual([], self.login(server, "admin").codes("EDITUSER", *user_fields("target", "", "missing")))

    def test_groups_can_not_be_read(self):
        server = self.start(users=account_line(user_fields("target", "", "group")), groups=account_line(group_fields("group")))
        sessions = list(self.sessions(server))
        os.rename(server.path("groups"), server.path("saved"))
        os.mkdir(server.path("groups"))
        for session, code in sessions:
            with self.subTest(session):
                self.assertEqual(500, code("EDITUSER", *user_fields("target", "", "group")))
                self.assertEqual(0, code("EDITUSER", *user_fields("target")))
                self.assertEqual(500, code("EDITUSER", *user_fields("target", "", "group")))

    def test_derived_rights_are_withheld(self):
        """A plain session can not name a right. So it is no error, and it is not given."""
        users = rights_line(user_fields("limited", **MANAGER), "invite=0 manage-boards=0 style-text=0 read-history=0")
        lost = {"invite", "manage-boards", "style-text", "read-history"}
        server = self.start(users=users, groups=account_line(group_fields("group")))
        admin = self.extended(server, "admin", "secret", extension=RIGHTS_ONLY)
        limited_privileges = {key: 1 for key in ("create_accounts", "edit_accounts")}
        for number, (session, code) in enumerate(self.sessions(server, "limited")):
            name = "new%d" % number
            with self.subTest(session):
                self.assertEqual(0, code("CREATEUSER", *user_fields(name, "secret", **limited_privileges)))
                self.assertEqual(0, code("CREATEGROUP", *group_fields(name, **limited_privileges)))
                for command in ("READUSER", "READGROUP"):
                    setting, effective = self.account(admin, name, command)
                    self.assertEqual({right + "=0" for right in lost}, set(setting.split()))
                    self.assertEqual(RIGHTS - lost - {"answer-pages", "moderate"}, effective)
                # Existing accounts, which get the privilege or a password now.
                admin.run("CREATEUSER", *user_fields(name + "x"), "rights=style-text=0")
                self.assertEqual(0, code("EDITUSER", *user_fields(name + "x", "secret", edit_accounts=1)))
                self.assertEqual({right + "=0" for right in lost - {"invite"}},
                                 set(self.account(admin, name + "x")[0].split()))
                # What the account had before is an error.
                admin.run("CREATEUSER", *user_fields(name + "y"))
                self.assertEqual(516, code("EDITUSER", *user_fields(name + "y", "secret")))
                self.assertEqual(516, code("EDITGROUP", *group_fields("group")))

    def test_deletion_of_a_group(self):
        """The members get back what is in their own lines."""
        server = self.start(
            users="".join(rights_line(user_fields(name, "secret", name, **privileges), rights)
                          for name, privileges, rights in (("right", {}, "moderate=1"), ("later", {}, "newer=1"),
                                                           ("privilege", {"kick_users": 1}, "answer-pages=0"))) +
            rights_line(user_fields("same", "secret", "same"), "invite=1"),
            groups="".join(account_line(group_fields(name)) for name in ("right", "later", "privilege", "same", "empty")))
        for session, code in self.sessions(server):
            for name in ("right", "later", "privilege"):
                with self.subTest(session, name=name):
                    self.assertEqual(516, code("DELETEGROUP", name))
                    self.assertEqual(516, code("EDITUSER", *user_fields(name, kick_users=name == "privilege")))
        plain = self.login(server, "manager", "secret")
        self.assertEqual(([], []), (plain.codes("DELETEGROUP", "same"), plain.codes("DELETEGROUP", "empty")))
        self.assertEqual({"right", "later", "privilege"}, set(server.identities("groups")))
        self.assertEqual([], self.login(server, "admin").codes("DELETEGROUP", "right"))

    def test_folder_of_a_group(self):
        """Without it, the members get back the folder in their own lines."""
        folders = {"outside": "", "inside": "/folder/x"}
        server = self.start(
            users=rights_line(user_fields("limited", **MANAGER), files="/folder") +
            "".join(rights_line(user_fields("in " + name, "", name), files=files) for name, files in folders.items()),
            groups="".join(rights_line(group_fields(name), files="/folder/group") for name in folders))
        limited = self.login(server, "limited", "secret")
        self.assert_error(516, limited, "EDITGROUP", *group_fields("outside"), "")
        self.assert_error(516, limited, "EDITGROUP", *group_fields("outside"), "/other")
        self.assertEqual([], limited.codes("EDITGROUP", *group_fields("outside"), "/folder"))
        self.assertEqual([], limited.codes("EDITGROUP", *group_fields("inside"), ""))

    def test_rights_of_the_group_count_for_the_user(self):
        """Not what is in the own line of the user."""
        server = self.start(
            users=rights_line(user_fields("weaker", group="weak", clear_news=1, **MANAGER), "moderate=1") +
            rights_line(user_fields("stronger", group="strong", **MANAGER), "moderate=0") +
            rights_line(user_fields("target"), "moderate=1"),
            groups=account_line(group_fields("weak", create_accounts=1, edit_accounts=1)) +
            rights_line(group_fields("strong", create_accounts=1, edit_accounts=1), "moderate=1"))
        for name, expected in (("weaker", 516), ("stronger", 0)):
            for session, code in self.sessions(server, name):
                with self.subTest(session, name=name):
                    self.assertEqual(expected, code("EDITUSER", *user_fields("target")))

    def test_without_the_database(self):
        """Nobody knows the access to boards then. Whoever can elevate needs no comparison."""
        server = self.start(users=account_line(user_fields("target")) + account_line(user_fields("other", "", "group")),
                            groups=account_line(group_fields("group")))
        server.stop()
        os.rename(server.path("database"), server.path("moved"))
        os.mkdir(server.path("database"))
        server.start()
        before = server.identities(), server.identities("groups")
        for session, code in self.sessions(server):
            with self.subTest(session):
                for command in (("CREATEUSER", *user_fields("new")), ("EDITUSER", *user_fields("target", "other")),
                                ("CREATEGROUP", *group_fields("new")), ("EDITGROUP", *group_fields("group")),
                                ("DELETEGROUP", "group")):
                    self.assertEqual(500, code(*command), command)
                self.assertEqual(516, code("EDITUSER", *user_fields("target", kick_users=1)))
                self.assertEqual(513, code("EDITUSER", *user_fields("missing")))
                self.assertEqual(514, code("CREATEUSER", *user_fields("target")))
        self.assertEqual(before, (server.identities(), server.identities("groups")))
        self.assertNotIn(client.password_hash("other"), server.read("users"))
        admin = self.login(server, "admin")
        for command in (("CREATEUSER", *user_fields("new")), ("EDITUSER", *user_fields("target")), ("DELETEGROUP", "group")):
            self.assertEqual([], admin.codes(*command))
        self.assertEqual(0, code("DELETEUSER", "new"))


class WithdrawnTest(RightsTestCase):
    """A right that is withdrawn while a command waits for its turn does not count any more."""

    def start_with_folders(self):
        """Users and groups in different folders, so that a test can lock one of them and change the other."""
        actors = ("creator", "editor", "deleter")
        server = self.start(start=False, users="".join(
            account_line(user_fields(name, "secret", "managers")) for name in actors) +
            account_line(user_fields("target")) + account_line(user_fields("victim")))
        for name in ("users", "groups"):
            os.mkdir(server.path("of " + name))
        server.write("groups", account_line(group_fields("managers", clear_news=1, **{
            name: 1 for name in MANAGER if name != "password"})) + account_line(group_fields("target")))
        for name in ("users", "groups"):
            os.rename(server.path(name), server.path("of %s/%s" % (name, name)))
            server.settings[name] = "of %s/%s" % (name, name)
        server.write_config()
        server.start()
        return server

    def check(self, server, folder, change, commands):
        """Withdraws the rights while the folder is locked, and sends the commands before this takes effect. The server
        waits 5 seconds for a folder. The reload goes on without it then, while the commands still wait."""
        connections = [(self.extended(server, name, "secret", extension=extension), command) for name, extension, command in commands]
        descriptor = os.open(server.path("of " + folder), os.O_RDONLY)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            change()
            time.sleep(2.5)
            tags = [(connection, connection.send_tagged(*command), command) for connection, command in connections]
            for connection, *_ in tags:
                connection.wait_for(602)
        finally:
            os.close(descriptor)
        before = {name: server.read("of %s/%s" % (name, name)) for name in ("users", "groups")}
        for connection, tag, command in tags:
            with self.subTest(command[0]):
                self.assertEqual(516, connection.result(tag).code)
        self.assertEqual(before, {name: server.read("of %s/%s" % (name, name)) for name in before})

    def withdraw(self, server):
        def change():
            self.edit(server, "of groups/groups", lambda text: re.sub(r"(?m)^managers:.*$", lambda match: account_line(
                group_fields("managers")).strip() + ":" + ":".join(match[0].split(":")[24:]), text))
            self.reload(server)
        return change

    def test_users(self):
        server = self.start_with_folders()
        self.check(server, "users", self.withdraw(server), [
            ("creator", client.TAGS_ONLY, ("CREATEUSER", *user_fields("new"))),
            ("editor", client.TAGS_ONLY, ("EDITUSER", *user_fields("target", "other"))),
            ("deleter", client.TAGS_ONLY, ("DELETEUSER", "victim")),
            ("deleter", client.TAGS_ONLY, ("DELETEGROUP", "target"))])

    def test_right_to_delete_entries(self):
        server = self.start_with_folders()

        def change():
            self.edit(server, "of groups/groups", lambda text: re.sub(r"(?m)^(managers:.*)$", r"\1:rights=moderate=0", text))
            self.reload(server)
        self.check(server, "users", change, [("deleter", client.EXTENSION, ("DELETEUSER", "victim", "entries=1"))])
        self.assertIn("victim", server.identities("of users/users"))

    def test_groups(self):
        server = self.start_with_folders()

        def change():
            for name in ("creator", "editor", "deleter"):
                self.edit(server, "of users/users", lambda text: text.replace(
                    ":".join(self.line(server, name, "of users/users").split(":")[:3]), "%s:%s:" % (
                        name, client.password_hash("secret"))))
            self.reload(server)
        self.check(server, "groups", change, [
            ("creator", client.TAGS_ONLY, ("CREATEGROUP", *group_fields("new"))),
            ("editor", client.TAGS_ONLY, ("EDITGROUP", *group_fields("target"))),
            ("deleter", client.TAGS_ONLY, ("DELETEGROUP", "target"))])

    def test_races(self):
        """Two users take each other's rights at the same time: one of them must fail."""
        privileges = dict(edit_accounts=1, elevate_privileges=1)
        server = self.start_server(first=dict(password="secret", **privileges), second=dict(password="secret", **privileges))
        admin = self.login(server, "admin")
        for number in range(25):
            connections = {name: self.extended(server, name, "secret", extension=client.TAGS_ONLY) for name in ("first", "second")}
            barrier, results = threading.Barrier(2), {}

            def take(name, other):
                barrier.wait()
                results[name] = connections[name].run("EDITUSER", *user_fields(other, "secret")).code

            threads = [threading.Thread(target=take, args=names) for names in (("first", "second"), ("second", "first"))]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join()
            self.assertEqual({0, 516}, set(results.values()), number)
            for name, connection in connections.items():
                connection.close()
                self.assertEqual([], admin.codes("EDITUSER", *user_fields(name, "secret", **privileges)))


if __name__ == "__main__":
    unittest.main()
