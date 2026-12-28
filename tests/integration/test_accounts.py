"""Users and groups: create, read, edit, delete, and how they are stored."""

import threading

from harness import (ALL_PRIVILEGES, DaemonTestCase, account_line, group_fields, privilege_fields, user_fields)

STORED_PASSWORD = r"^\$pbkdf2-sha256\$"


def without_password(fields):
    return fields[:1] + fields[2:]


def with_hidden_password(fields):
    """Clients only see that a password is set."""
    return fields[:1] + ["*" * 40] + fields[2:]


class AccountTest(DaemonTestCase):
    def names(self, connection, kind="USERS"):
        code = 610 if kind == "USERS" else 620
        return [item.fields[0] for item in connection.request_list(kind, item=code, end=code + 1)[0]]

    def assert_login_fails(self, server, *login):
        connection = self.connect(server)
        with self.assertRaisesRegex(Exception, "510"):
            connection.login(*login)

    def test_create_user(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        fields = user_fields("new", "pässword", post_news=1, download_speed=1000, upload_limit=4294967295)
        self.assertEqual([], admin.exchange("CREATEUSER", *fields))
        # The last field, the files folder of the user, is stored empty.
        stored = server.read_accounts("users").splitlines()[-1].split(":")
        self.assertRegex(stored[1], STORED_PASSWORD)
        self.assertEqual(without_password(fields + [""]), without_password(stored))
        self.assertEqual(with_hidden_password(fields), admin.request("READUSER", "new", reply=600).fields)
        self.assertEqual(["admin", "guest", "new"], self.names(admin))
        self.assertEqual(privilege_fields(dict(post_news=1, download_speed=1000, upload_limit=4294967295)),
                         self.login(server, "new", "pässword").request("PRIVILEGES", reply=602).fields)
        server.restart()
        self.login(server, "new", "pässword")

    def test_edit_user(self):
        server = self.start_server(target={"post_news": 1}, bystander={"post_news": 1})
        admin = self.login(server, "admin")
        before = server.read("users").splitlines()
        fields = user_fields("target", "changed", broadcast=1)
        self.assertEqual([], admin.exchange("EDITUSER", *fields))
        self.assertEqual(with_hidden_password(fields), admin.request("READUSER", "target", reply=600).fields)
        after = server.read("users").splitlines()
        self.assertEqual([line for line in before if not line.startswith("target:")],
                         [line for line in after if not line.startswith("target:")])
        self.assert_login_fails(server, "target")
        self.login(server, "target", "changed")

    def test_edit_keeps_files_folder(self):
        """Clients of protocol 1.1 do not know the last field, so an edit without it must not remove it."""
        server = self.start_server(target={"files": "/folder"})
        admin = self.login(server, "admin")
        admin.exchange("EDITUSER", *user_fields("target", download=1))
        self.assertTrue(server.read_accounts("users").splitlines()[-1].endswith(":/folder"))

    def test_delete_user(self):
        server = self.start_server(target={}, bystander={})
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("DELETEUSER", "target"))
        self.assertEqual(["admin", "guest", "bystander"], self.names(admin))
        self.assert_login_fails(server, "target")

    def test_groups(self):
        server = self.start_server(member={"group": "group"})
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("CREATEGROUP", *group_fields("group", broadcast=1)))
        self.assertEqual(account_line(group_fields("group", broadcast=1) + [""]), server.read_accounts("groups"))
        self.assertEqual(["group"], self.names(admin, "GROUPS"))
        member = self.login(server, "member")
        self.assertEqual("1", member.request("PRIVILEGES", reply=602).fields[1])

        fields = group_fields("group", post_news=1)
        self.assertEqual([], admin.exchange("EDITGROUP", *fields))
        self.assertEqual(fields, admin.request("READGROUP", "group", reply=601).fields)
        self.assertEqual(fields[1:], member.wait_for(602).fields)

        self.assertEqual([], admin.exchange("DELETEGROUP", "group"))
        self.assertEqual([], self.names(admin, "GROUPS"))
        self.assertEqual("", admin.request("READUSER", "member", reply=600).fields[2], "group of its members")

    def test_new_group_that_a_user_has_named_before(self):
        server = self.start_server(member={"group": "group"})
        admin, member = self.login(server, "admin"), self.login(server, "member")
        self.assertEqual("0", member.request("PRIVILEGES", reply=602).fields[1])
        self.assertEqual([], admin.exchange("CREATEGROUP", *group_fields("group", broadcast=1)))
        self.assertEqual("1", member.wait_for(602).fields[1])

    def test_errors(self):
        server = self.start_server(files={"groups": account_line(group_fields("group"))})
        admin = self.login(server, "admin")
        before = server.read("users"), server.read("groups")
        self.assert_error(514, admin, "CREATEUSER", *user_fields("guest"))
        self.assert_error(514, admin, "CREATEGROUP", *group_fields("group"))
        for command in ("READUSER", "READGROUP", "DELETEUSER", "DELETEGROUP"):
            self.assert_error(513, admin, command, "missing")
        self.assertEqual(before, (server.read("users"), server.read("groups")))

    def test_comments_in_files_are_kept(self):
        comments = "# users\n#\n\n#    name\n"
        server = self.start_server(files={"users": comments + account_line(
            user_fields("admin", "secret", **ALL_PRIVILEGES)) + "\n# end\n" + account_line(user_fields("old"))})
        admin = self.login(server, "admin")
        admin.exchange("CREATEUSER", *user_fields("new"))
        admin.exchange("EDITUSER", *user_fields("new", download=1))
        admin.exchange("DELETEUSER", "old")
        users = server.read("users")
        self.assertTrue(users.startswith(comments))
        self.assertIn("\n\n# end\n", users)
        self.assertEqual(["admin", "new"], self.names(admin))

    def test_concurrent_changes(self):
        """No account is lost when several administrators work at the same time."""
        server = self.start_server()
        errors = []

        def work(connection, prefix):
            try:
                for number in range(10):
                    name = "%s%d" % (prefix, number)
                    for command in ("CREATEUSER", "EDITUSER"):
                        self.assertEqual([], connection.exchange(command, *user_fields(name, download=1)))
                    if number % 2:
                        self.assertEqual([], connection.exchange("DELETEUSER", name))
            except Exception as error:
                errors.append(error)

        admins = [self.login(server, "admin") for _ in range(4)]
        for admin in admins:
            admin.sync()
        threads = [threading.Thread(target=work, args=(admin, "user%d-" % number))
                   for number, admin in enumerate(admins)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual([], errors)
        self.assertEqual({"admin", "guest"} | {"user%d-%d" % (admin, number)
                                               for admin in range(4) for number in range(0, 10, 2)},
                         set(self.names(admins[0])))

    def test_edit_missing_account_reports_an_error(self):
        """wd_accounts_edit_user (accounts.c) returns without any reply."""
        admin = self.login(self.start_server(), "admin")
        self.assert_error(513, admin, "EDITUSER", *user_fields("missing"))

    def test_newline_does_not_create_a_second_account(self):
        """wd_accounts_create_user (accounts.c) writes the name as is, so a newline bypasses the privilege check."""
        server = self.start_server(limited={"create_accounts": 1})
        injected = account_line(user_fields("root", **ALL_PRIVILEGES))
        self.login(server, "limited").exchange("CREATEUSER", *user_fields("x\n" + injected.strip() + "\ny"))
        self.assert_login_fails(server, "root")

    def test_colon_does_not_shift_fields(self):
        """wd_accounts_create_user (accounts.c) writes ':' as is, so a name can contain privileges."""
        server = self.start_server(limited={"create_accounts": 1})
        name = ":".join(user_fields("root", **ALL_PRIVILEGES))
        self.login(server, "limited").exchange("CREATEUSER", *user_fields(name))
        self.assert_login_fails(server, "root")
