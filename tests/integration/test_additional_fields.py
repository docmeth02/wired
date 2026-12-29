"""Fields at the end of a line in the users and groups files that only a newer version of the server knows."""

import client
from harness import ALL_PRIVILEGES, DaemonTestCase, PRIVILEGES, account_line, group_fields, user_fields

ADDITIONAL = ["marker=1a2b", "", "Grüße märker", "0", ""]
USER_FIELDS = 3 + len(PRIVILEGES) + 1       # the last one is the folder, which clients neither see nor have to send
GROUP_FIELDS = 1 + len(PRIVILEGES) + 1
PLACEHOLDER = "*" * 40
INJECTED = "marker=injected"


def lines(server, name):
    """The fields of the accounts in a file by name."""
    accounts = [line.split(":") for line in server.read_accounts(name).splitlines()]
    return {fields[0]: fields for fields in accounts}


class AdditionalFieldsTest(DaemonTestCase):
    def start(self):
        member = user_fields("member", "secret", "group", "/folder", download=1) + ADDITIONAL
        server = self.start_server(files={
            "users": self._default_users() + account_line(member),
            "groups": account_line(group_fields("group", download=1) + ["/folder"] + ADDITIONAL)})
        return server, self.login(server, "admin")

    def assert_kept(self, server, member=True, group=True):
        """Also that they are nowhere else."""
        users, groups = lines(server, "users"), lines(server, "groups")
        self.assertEqual({"admin": USER_FIELDS, "guest": USER_FIELDS},
                         {name: len(fields) for name, fields in users.items() if name != "member"})
        if member:
            self.assertEqual(ADDITIONAL, users["member"][USER_FIELDS:])
        if group:
            self.assertEqual(ADDITIONAL, groups["group"][GROUP_FIELDS:])
        self.assertNotIn(INJECTED, server.read("users") + server.read("groups"))

    # Changes

    def test_edit_user(self):
        server, admin = self.start()
        for number, fields in enumerate((
                user_fields("member", "other", "group", upload=1),
                user_fields("member", "", "", "/", upload=1),
                ["member", PLACEHOLDER],
                ["member"])):
            with self.subTest(number):
                self.assertEqual([], admin.exchange("EDITUSER", *fields))
                self.assert_kept(server)
        server.restart()
        self.assertEqual([], self.login(server, "admin").exchange("EDITUSER", *user_fields("member", download=1)))
        self.assert_kept(server)

    def test_edit_group(self):
        server, admin = self.start()
        for number, fields in enumerate((group_fields("group", upload=1), group_fields("group") + ["/"], ["group"])):
            with self.subTest(number):
                self.assertEqual([], admin.exchange("EDITGROUP", *fields))
                self.assert_kept(server)

    def test_password_is_converted(self):
        server, _ = self.start()
        self.login(server, "member", "secret")
        self.assertRegex(lines(server, "users")["member"][1], r"^\$pbkdf2")
        self.assert_kept(server)

    def test_group_is_deleted(self):
        server, admin = self.start()
        self.assertEqual([], admin.exchange("DELETEGROUP", "group"))
        self.assertEqual(("", ""), (server.read("groups"), lines(server, "users")["member"][2]))
        self.assert_kept(server, group=False)

    def test_other_accounts_change(self):
        server, admin = self.start()
        for command, arguments in (("CREATEUSER", user_fields("new")), ("EDITUSER", user_fields("new", download=1)),
                                   ("DELETEUSER", ["new"]), ("CREATEGROUP", group_fields("new")),
                                   ("EDITGROUP", group_fields("new", download=1)), ("DELETEGROUP", ["new"])):
            self.assertEqual([], admin.exchange(command, *arguments))
        self.assert_kept(server)

    def test_new_account_with_an_old_name(self):
        server, admin = self.start()
        self.assertEqual([], admin.exchange("DELETEUSER", "member"))
        self.assertEqual([], admin.exchange("DELETEGROUP", "group"))
        self.assertEqual([], admin.exchange("CREATEGROUP", *group_fields("group")))
        self.assertEqual([], admin.exchange("CREATEUSER", *user_fields("member", group="group")))
        self.assertEqual((USER_FIELDS, GROUP_FIELDS),
                         (len(lines(server, "users")["member"]), len(lines(server, "groups")["group"])))

    def test_short_lines(self):
        """Older versions didn't write all of the known fields."""
        complete = user_fields("complete", "secret", "group", "/folder") + ADDITIONAL
        server = self.start_server(files={
            "users": self._default_users() + "short::\n" + account_line(user_fields("shorter", "", "short")[:20])
                     + account_line(complete),
            "groups": "short:1\n" + account_line(group_fields("group")[:-1])})
        admin = self.login(server, "admin")
        for name in ("short", "shorter"):
            self.assertEqual([], admin.exchange("EDITUSER", *user_fields(name, download=1), "/folder", INJECTED))
            self.assertEqual(user_fields(name, files="/folder", download=1), lines(server, "users")[name])
        for name in ("short", "group"):
            self.assertEqual([], admin.exchange("EDITGROUP", *group_fields(name, download=1)))
            self.assertEqual(group_fields(name, download=1) + [""], lines(server, "groups")[name])
        self.assertEqual(complete, lines(server, "users")["complete"])

    # Commands

    def test_surplus_arguments(self):
        server, admin = self.start()
        surplus = ("/", INJECTED, "x:" + INJECTED, "x\n%s:\n" % INJECTED, "", "\r\n", ":" * 40)
        self.assertEqual([], admin.exchange("EDITUSER", *user_fields("member", upload=1), *surplus))
        self.assertEqual([], admin.exchange("EDITGROUP", *group_fields("group", upload=1), *surplus))
        self.assert_kept(server)
        self.assertEqual([], admin.exchange("CREATEUSER", *user_fields("new", upload=1), *surplus))
        self.assertEqual([], admin.exchange("CREATEGROUP", *group_fields("new", upload=1), *surplus))
        self.assertEqual(user_fields("new", files="/", upload=1), lines(server, "users")["new"])
        self.assertEqual(group_fields("new", upload=1) + ["/"], lines(server, "groups")["new"])
        self.assertEqual({"admin", "guest", "member", "new"}, set(lines(server, "users")))
        self.assertEqual({"group", "new"}, set(lines(server, "groups")))
        self.assertNotIn(INJECTED, server.read("users") + server.read("groups"))

    def test_separators_in_known_fields(self):
        """Whether the command is refused or not, nothing gets into the lines but their own fields."""
        server, admin = self.start()
        refusals = ([], [503], [513], [542]) if client.TAGGED else ([], [503], [513])
        for text in ("x:" + INJECTED, "x\n%s:" % INJECTED, "1:%s" % INJECTED, "1\n%s:" % INJECTED, "x\0:%s\n" % INJECTED,
                     "\n", ":", "\r"):
            for command, fields in (("EDITUSER", user_fields("member", files="/")),
                                    ("EDITGROUP", group_fields("group") + ["/"]),
                                    ("CREATEUSER", user_fields("new", files="/")),
                                    ("CREATEGROUP", group_fields("new") + ["/"])):
                for index in range(len(fields)):
                    with self.subTest(command, index=index, text=text):
                        self.assertIn(admin.codes(command, *fields[:index], text, *fields[index + 1:]), refusals)
                        users, groups = lines(server, "users"), lines(server, "groups")
                        self.assertLessEqual(set(users), {"admin", "guest", "member", "new"})
                        self.assertLessEqual(set(groups), {"group", "new"})
                        for accounts, count in ((users, USER_FIELDS), (groups, GROUP_FIELDS)):
                            self.assertEqual(count, len(accounts.get("new", [""] * count)))
                        self.assertEqual(ADDITIONAL, users["member"][USER_FIELDS:])
                        self.assertEqual(ADDITIONAL, groups["group"][GROUP_FIELDS:])
                        self.assertNotIn(INJECTED, server.read("users") + server.read("groups"))
                    if command.startswith("CREATE"):
                        admin.codes(command.replace("CREATE", "DELETE"), "new")

    # Messages

    def test_clients_never_see_them(self):
        server, admin = self.start()
        member = self.login(server, "member", "secret")
        account = user_fields("member", "", "group", download=1)
        self.assertEqual([account[:1] + [PLACEHOLDER] + account[2:]],
                         [message.fields for message in admin.exchange("READUSER", "member")])
        self.assertEqual([group_fields("group", download=1)],
                         [message.fields for message in admin.exchange("READGROUP", "group")])
        privileges = account[3:]
        self.assertEqual([client.Message(602, privileges)], member.exchange("PRIVILEGES"))
        # Also when they are sent unasked.
        admin.exchange("EDITGROUP", *group_fields("group", **ALL_PRIVILEGES))
        self.assertEqual(group_fields("group", **ALL_PRIVILEGES)[1:], member.wait_for(602).fields)
        admin.exchange("EDITUSER", *user_fields("member", upload=1))
        self.assertEqual(group_fields("", upload=1)[1:], member.wait_for(602).fields)
        self.assertEqual(["admin", "guest", "member"],
                         [item.fields[0] for item in admin.request_list("USERS", item=610, end=611)[0]])
        self.assertEqual([["group"]],
                         [item.fields for item in admin.request_list("GROUPS", item=620, end=621)[0]])
