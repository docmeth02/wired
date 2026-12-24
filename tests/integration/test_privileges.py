"""Every privilege of an account is enforced, on its own and through a group."""

import unittest

from harness import DaemonTestCase, PRIVILEGES, account_line, group_fields, user_fields

DENIED = 516

# Commands that need a privilege. {victim} and {own} are user ids.
COMMANDS = {
    "get_user_info": [("INFO", "{own}")],
    "broadcast": [("BROADCAST", "text")],
    "post_news": [("POST", "text")],
    "clear_news": [("CLEARNEWS",)],
    "download": [("GET", "/readme.txt", 0)],
    "upload": [("PUT", "/Uploads/new", 0, ""), ("PUT", "/Drop Box/new", 0, ""), ("FOLDER", "/Uploads/new folder")],
    "upload_anywhere": [("PUT", "/new", 0, "")],
    "create_folders": [("FOLDER", "/new folder")],
    "alter_files": [("COMMENT", "/readme.txt", "text"), ("TYPE", "/folder", 1)],
    "delete_files": [("DELETE", "/folder/inner.txt")],
    "create_accounts": [("CREATEUSER", "new", "", ""), ("CREATEGROUP", "new")],
    "edit_accounts": [("USERS",), ("GROUPS",), ("READUSER", "target"), ("READGROUP", "group"),
                      ("EDITUSER", "target", "", ""), ("EDITGROUP", "group")],
    "delete_accounts": [("DELETEUSER", "target"), ("DELETEGROUP", "group")],
    "kick_users": [("KICK", "{victim}", "text")],
    "ban_users": [("BAN", "{victim}", "text")],
    "set_topic": [("TOPIC", 1, "text")],
}


class PrivilegeTest(DaemonTestCase):
    def assert_enforced(self, privilege, allowed, denied):
        """`allowed` and `denied` are logged-in connections with and without the privilege."""
        for command in COMMANDS[privilege]:
            for connection, expected in ((denied, False), (allowed, True)):
                with self.subTest(privilege, command=command[0], allowed=expected):
                    victim = self.login(self.daemons[0], "target") if "{victim}" in command else None
                    arguments = [str(argument).format(own=connection.uid, victim=victim and victim.uid)
                                 for argument in command]
                    codes = connection.codes(*arguments)
                    if expected:
                        self.assertEqual([], [code for code in codes if 500 <= code < 600])
                    else:
                        self.assertIn(DENIED, codes)

    def check_privilege(self, privilege):
        others = {name: 1 for name in PRIVILEGES if name in COMMANDS and name != privilege}
        if privilege == "create_folders":
            del others["upload_anywhere"]       # implies the right to create folders
        server = self.start_server(files={"groups": account_line(group_fields("group"))},
                                   only={privilege: 1}, others=others, target={})
        self.assert_enforced(privilege, self.login(server, "only"), self.login(server, "others"))
        self.assert_alive(server) if privilege != "ban_users" else server.check()

    def test_group_overrides_user(self):
        groups = account_line(group_fields("writers", broadcast=1)) + account_line(group_fields("nothing"))
        users = (account_line(user_fields("allowed", group="writers", post_news=1))
                 + account_line(user_fields("denied", group="nothing", broadcast=1))
                 + account_line(user_fields("orphan", group="missing", broadcast=1)))
        server = self.start_server(files={"groups": groups, "users": users})
        self.assert_enforced("broadcast", self.login(server, "allowed"), self.login(server, "denied"))
        self.assert_error(DENIED, self.login(server, "allowed"), "POST", "text")
        self.assertEqual([309], self.login(server, "orphan").codes("BROADCAST", "text"))

    def test_view_dropboxes(self):
        server = self.start_server(blind={"download": 1, "alter_files": 1, "delete_files": 1},
                                   viewer={"download": 1, "alter_files": 1, "delete_files": 1, "view_dropboxes": 1})
        path = "/Drop Box/dropped.txt"
        blind, viewer = self.login(server, "blind"), self.login(server, "viewer")
        for command in (("STAT", path), ("GET", path, 0), ("DELETE", path), ("COMMENT", path, "x"), ("TYPE", path, 1),
                        ("MOVE", path, "/stolen.txt"), ("STAT", "//Drop Box//dropped.txt")):
            with self.subTest(command[0]):
                self.assert_error(520, blind, *command)
        self.assertEqual({}, blind.list("/Drop Box")[0])
        self.assertEqual("0", blind.stat("/Drop Box")["size"])
        self.assertEqual("8", viewer.stat(path)["size"])
        self.assertEqual([path], list(viewer.list("/Drop Box")[0]))
        self.assertEqual("1", viewer.stat("/Drop Box")["size"])

    def test_cannot_grant_missing_privileges(self):
        rights = {"create_accounts": 1, "edit_accounts": 1, "post_news": 1}
        server = self.start_server(limited=rights, elevated=dict(rights, elevate_privileges=1), target={})
        limited, elevated = self.login(server, "limited"), self.login(server, "elevated")
        for name in PRIVILEGES:
            if name.endswith(("speed", "limit")) or name in rights:
                continue
            with self.subTest(name):
                self.assert_error(DENIED, limited, "CREATEUSER", *user_fields("new", **{name: 1}))
                self.assert_error(DENIED, limited, "EDITUSER", *user_fields("target", **{name: 1}))
                self.assert_error(DENIED, limited, "CREATEGROUP", *group_fields("new", **{name: 1}))
        self.assertEqual([], limited.codes("CREATEUSER", *user_fields("new", post_news=1)))
        self.assertEqual([], elevated.codes("CREATEUSER", *user_fields("strong", delete_files=1)))

    def test_edit_applies_to_logged_in_users(self):
        server = self.start_server(target={"post_news": 1})
        admin, target = self.login(server, "admin"), self.login(server, "target")
        self.assertEqual([322], target.codes("POST", "text"))
        admin.sync()
        admin.exchange("EDITUSER", *user_fields("target", broadcast=1))
        self.assertEqual("0", target.wait_for(602).named(PRIVILEGES)["post_news"])
        self.assert_error(DENIED, target, "POST", "text")
        self.assertEqual([309], target.codes("BROADCAST", "text"))

    @unittest.expectedFailure
    def test_move_needs_alter_files(self):
        """wd_cmd_move (commands.c) never checks the "can move files" privilege."""
        server = self.start_server(others={name: 1 for name in COMMANDS if name != "alter_files"})
        self.assert_error(DENIED, self.login(server, "others"), "MOVE", "/readme.txt", "/moved.txt")

    @unittest.expectedFailure
    def test_folder_inside_drop_box_is_hidden(self):
        """wd_files_list_path (files.c) checks only the listed folder itself, not the drop box around it."""
        server = self.start_server(files={"files/Drop Box/sub/secret.txt": "secret"})
        self.assertEqual({}, self.login(server).list("/Drop Box/sub")[0])


def _privilege_test(privilege):
    def test(self):
        self.check_privilege(privilege)
    return test


for _privilege in COMMANDS:
    setattr(PrivilegeTest, "test_" + _privilege, _privilege_test(_privilege))
