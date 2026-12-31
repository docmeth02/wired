"""Listing, information, folders, moving, deleting, comments, types and drop boxes."""

import datetime
import os
import sys
import unicodedata
import unittest

import client
from client import file_checksum
from harness import DROPBOX, FILE, FOLDER, UPLOADS, DaemonTestCase, account_line, group_fields

UNICODE = "Grüße 你好 \U0001f600.txt"

LONGEST_COMMENT = 65536

ALL_FILES = {name: 1 for name in ("download", "upload", "upload_anywhere", "create_folders", "alter_files",
                                  "delete_files", "view_dropboxes")}


class FilesTest(DaemonTestCase):
    def comments(self, server, *folder):
        """The comments file of a folder as {name: comment}."""
        path = server.file(*folder, ".wired", "comments")
        if not os.path.exists(path):
            return {}
        records = server.read(path).split("\x1d")
        self.assertEqual("", records.pop(), "every record ends with GS")
        return dict(record.split("\x1c") for record in records)

    # Listing

    def test_list(self):
        server = self.start_server(files={"files/.hidden": "x", "files/" + UNICODE: "12345"})
        files, free = self.login(server).list("/")
        self.assertEqual({"/Drop Box": (DROPBOX, 0), "/folder": (FOLDER, 2), "/readme.txt": (FILE, 13),
                          "/Uploads": (UPLOADS, 0), "/" + UNICODE: (FILE, 5)},
                         {unicodedata.normalize("NFC", path): (int(entry["type"]), int(entry["size"]))
                          for path, entry in files.items()})
        self.assertEqual(["/Drop Box", "/folder", "/readme.txt", "/Uploads"],
                         [path for path in files if path.isascii()], "sorted without regard to case")
        self.assertEqual(0, free, "guests cannot upload to /")
        modified = datetime.datetime.fromisoformat(files["/readme.txt"]["modified"]).timestamp()
        self.assertAlmostEqual(os.stat(server.file("readme.txt")).st_mtime, modified, delta=2)

    def test_free_space(self):
        server = self.start_server()
        self.assertGreater(self.login(server).list("/Uploads")[1], 0)
        self.assertGreater(self.login(server, "admin").list("/")[1], 0)

    def test_list_recursive(self):
        server = self.start_server()
        expected = ["/Drop Box", "/folder", "/folder/deep", "/folder/deep/deeper.txt", "/folder/inner.txt",
                    "/readme.txt", "/Uploads"]
        self.assertEqual(expected, list(self.login(server).list("/", recursive=True)[0]))
        self.assertEqual(sorted(expected + ["/Drop Box/dropped.txt"]),
                         sorted(self.login(server, "admin").list("/", recursive=True)[0]))
        self.assertEqual(["/folder/deep/deeper.txt"],
                         list(self.login(server).list("/folder/deep", recursive=True)[0]))

    def test_large_folder(self):
        server = self.start_server(files={"files/many/%04d" % number: "" for number in range(1500)})
        files = self.login(server).list("/many")[0]
        self.assertEqual(["/many/%04d" % number for number in range(1500)], list(files))

    def test_hidden_and_ignored_files(self):
        files = {"files/.dot": "", "files/ignored.tmp": ""}
        shown = self.login(self.start_server({"show dot files": "yes"}, files=files)).list("/")[0]
        self.assertIn("/.dot", shown)
        shown = self.login(self.start_server({"ignore expression": "/\\.TMP$/i"}, files=files)).list("/")[0]
        self.assertIn("/readme.txt", shown)
        self.assertNotIn("/.dot", shown)
        self.assertNotIn("/ignored.tmp", shown)

    def test_missing_paths(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        for command in ("LIST", "LISTRECURSIVE", "STAT", "DELETE"):
            with self.subTest(command):
                self.assert_error(520, admin, command, "/missing")
        self.assert_error(520, admin, "MOVE", "/missing", "/new")
        self.assert_error(520, admin, "FOLDER", "/missing/new")
        self.assert_alive(server)

    def test_stat(self):
        big = os.urandom(1024 * 1024 + 1000)
        server = self.start_server(files={"files/big": big, "files/" + UNICODE: "x"})
        guest = self.login(server)
        info = guest.stat("/big")
        self.assertEqual(("/big", str(FILE), str(len(big)), file_checksum(big), ""),
                         tuple(info[name] for name in ("path", "type", "size", "checksum", "comment")))
        self.assertEqual(file_checksum(b"Hello, Wired\n"), guest.stat("/readme.txt")["checksum"])
        self.assertEqual("1", guest.stat("/" + UNICODE)["size"])
        info = guest.stat("/folder")
        self.assertEqual((str(FOLDER), "2", ""), (info["type"], info["size"], info["checksum"]))

    # Changes

    def test_folder(self):
        server = self.start_server()
        admin, guest = self.login(server, "admin"), self.login(server)
        self.assertEqual([], admin.exchange("FOLDER", "/" + UNICODE))
        self.assertTrue(os.path.isdir(server.file(UNICODE)))
        self.assert_error(521, admin, "FOLDER", "/folder")
        # A folder in an upload folder gets the same type, so that uploads into it work.
        for connection, parent, kind in ((guest, "Uploads", UPLOADS), (admin, "Drop Box", DROPBOX)):
            self.assertEqual([], connection.exchange("FOLDER", "/%s/new" % parent))
            self.assertEqual("%d\n" % kind, server.read(server.file(parent, "new", ".wired", "type")))

    def test_move(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("MOVE", "/readme.txt", "/folder/" + UNICODE))
        self.assertEqual("Hello, Wired\n", server.read(server.file("folder", UNICODE)))
        self.assertFalse(os.path.exists(server.file("readme.txt")))
        self.assertEqual([], admin.exchange("MOVE", "/folder", "/renamed"))
        self.assertTrue(os.path.exists(server.file("renamed", "deep", "deeper.txt")))
        self.assert_error(521, admin, "MOVE", "/renamed", "/Uploads")
        self.assert_error(500, admin, "MOVE", "/renamed", "/renamed/deep/impossible")
        self.assertTrue(os.path.exists(server.file("renamed", "deep", "deeper.txt")))

    def test_move_changes_only_case(self):
        server = self.start_server()
        self.assertEqual([], self.login(server, "admin").exchange("MOVE", "/readme.txt", "/README.txt"))
        self.assertIn("README.txt", os.listdir(server.file()))
        self.assertNotIn("readme.txt", os.listdir(server.file()))

    def test_delete(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("DELETE", "/readme.txt"))
        self.assertFalse(os.path.exists(server.file("readme.txt")))
        self.assertEqual([], admin.exchange("DELETE", "/folder"))
        self.assertFalse(os.path.exists(server.file("folder")))
        self.assertEqual({"/Uploads", "/Drop Box"}, set(admin.list("/")[0]))

    # Comments and types

    def test_comments(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        self.assertEqual([], admin.exchange("COMMENT", "/readme.txt", "first"))
        self.assertEqual([], admin.exchange("COMMENT", "/folder", "Grüße\nline 2"))
        self.assertEqual({"readme.txt": "first", "folder": "Grüße\nline 2"}, self.comments(server))
        self.assertEqual([], admin.exchange("COMMENT", "/readme.txt", "changed"))
        self.assertEqual("changed", admin.stat("/readme.txt")["comment"])
        self.assertEqual("Grüße\nline 2", admin.stat("/folder")["comment"])
        server.restart()
        admin = self.login(server, "admin")
        self.assertEqual("changed", admin.stat("/readme.txt")["comment"])
        self.assertEqual([], admin.exchange("COMMENT", "/readme.txt", ""))
        self.assertEqual("", admin.stat("/readme.txt")["comment"])
        self.assertEqual({"folder": "Grüße\nline 2"}, self.comments(server))
        self.assert_alive(server)

    def test_long_comments(self):
        """Clients drop messages of more than 131072 octets, and with it the information about the file. RFC 2 knows no error
        for a comment, so what is too long is cut off, at the end of a character."""
        server = self.start_server()
        admin = self.login(server, "admin")
        for comment, length in (("x" * LONGEST_COMMENT, LONGEST_COMMENT), ("x" * (LONGEST_COMMENT + 1), LONGEST_COMMENT),
                                ("x" + "ü" * 100000, LONGEST_COMMENT - 1), ("ü" * 130000, LONGEST_COMMENT)):
            with self.subTest(comment[:2], length=len(comment)):
                if client.TAGGED and len(comment.encode()) > LONGEST_COMMENT:
                    self.assertEqual([], admin.exchange("COMMENT", "/readme.txt", "before"))
                    self.assert_error(542, admin, "COMMENT", "/readme.txt", comment)
                    self.assertEqual("before", self.comments(server)["readme.txt"])
                else:
                    self.assertEqual([], admin.exchange("COMMENT", "/readme.txt", comment))
                    expected = comment.encode()[:length].decode()
                    self.assertTrue(expected == admin.stat("/readme.txt")["comment"])
                    self.assertTrue(expected == self.comments(server)["readme.txt"])

    def test_long_comments_of_older_versions(self):
        """They stay as they are in the file, also when it is moved, and are only cut for the answer."""
        server = self.start_server(files={"files/.wired/comments": b"readme.txt\x1c" + "ü".encode() * 100000 + b"\x1d" +
                                                                   b"folder\x1c" + b"\xff" * 100000 + b"\x1d"})
        for user in ("admin", "guest"):
            session = self.login(server, user)
            self.assertTrue("ü" * (LONGEST_COMMENT // 2) == session.stat("/readme.txt")["comment"])
            self.assertTrue("\ufffd" * (LONGEST_COMMENT // 3) == session.stat("/folder")["comment"])
        self.assertEqual([], self.login(server, "admin").exchange("MOVE", "/readme.txt", "/folder/moved.txt"))
        self.assertTrue("ü" * 100000 == self.comments(server, "folder")["moved.txt"])

    def test_comments_for_impossible_names(self):
        """It succeeds for a file that does not exist, but its name has to be one that the file system allows."""
        server = self.start_server()
        admin = self.login(server, "admin")
        longest = "ü" * (255 if sys.platform == "darwin" else 127)
        self.assertEqual([], admin.exchange("COMMENT", "/" + longest, "text"))
        for name in (longest + "ü", "x" * 1000, "x" * 200000):
            for comment in ("text", ""):
                self.assert_error(520, admin, "COMMENT", "/" + name, comment)
        self.assertEqual({longest: "text"}, self.comments(server))

    def test_long_names_in_the_log(self):
        """Whoever has no privilege can't fill the log with a few commands."""
        server = self.start_server()
        guest = self.login(server)
        for name in ("x" * 250000, "\x01" * 60000, "ä" * 100000):
            for command in ("STAT", "LIST"):
                self.assertIn(guest.exchange(command, "/" + name)[0].code, (500, 520))
        self.assertIn(" bytes left out ...] ", server.log())
        self.assertLess(max(map(len, server.log().split("\n"))), 4300)
        self.assertLess(len(server.log()), 50000)

    def test_comment_follows_its_file(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        admin.exchange("COMMENT", "/readme.txt", "text")
        self.assertEqual([], admin.exchange("MOVE", "/readme.txt", "/folder/moved.txt"))
        self.assertEqual("text", admin.stat("/folder/moved.txt")["comment"])
        self.assertEqual({}, self.comments(server))
        self.assertEqual([], admin.exchange("DELETE", "/folder/moved.txt"))
        self.assertEqual({}, self.comments(server, "folder"))
        self.assert_alive(server)

    def test_types(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        for kind in (UPLOADS, DROPBOX):
            self.assertEqual([], admin.exchange("TYPE", "/folder", kind))
            self.assertEqual(str(kind), admin.stat("/folder")["type"])
            self.assertEqual("%d\n" % kind, server.read(server.file("folder", ".wired", "type")))
        self.assertEqual([], admin.exchange("TYPE", "/folder", FOLDER))
        self.assertEqual(str(FOLDER), admin.stat("/folder")["type"])
        self.assertFalse(os.path.exists(server.file("folder", ".wired")))

    def test_separator_does_not_damage_other_comments(self):
        """wd_files_set_comment (files.c) stores a GS from the client; reading stops there."""
        server = self.start_server()
        admin = self.login(server, "admin")
        admin.exchange("COMMENT", "/folder", "keep")
        admin.exchange("COMMENT", "/readme.txt", "one\x1dtwo")
        self.assertEqual("keep", admin.stat("/folder")["comment"])

    # Drop box

    def test_drop_box(self):
        server = self.start_server()
        guest, admin = self.login(server), self.login(server, "admin")
        self.assertEqual({}, guest.list("/Drop Box")[0])
        self.assertGreater(guest.list("/Drop Box")[1], 0, "free space, because guests can upload here")
        self.assertEqual(0, guest.upload("/Drop Box/gift.txt", b"for the admin"))
        self.assertEqual({}, guest.list("/Drop Box")[0])
        self.assert_error(520, guest, "GET", "/Drop Box/gift.txt", 0)
        self.assertEqual(b"for the admin", admin.download("/Drop Box/gift.txt"))
        self.assertNotIn("/Drop Box/gift.txt", guest.list("/", recursive=True)[0])

    # Accounts with their own folder

    def test_account_folder(self):
        rights = dict(ALL_FILES, files="/folder")
        server = self.start_server(limited=rights)
        limited = self.login(server, "limited")
        self.assertEqual(["/deep", "/deep/deeper.txt", "/inner.txt"], list(limited.list("/", recursive=True)[0]))
        self.assertEqual(b"inner\n", limited.download("/inner.txt"))
        self.assertEqual({"/inner.txt"}, set(limited.search("inner")))
        for path in ("/../readme.txt", "/readme.txt", "../readme.txt"):
            self.assert_error(520, limited, "STAT", path)
        self.assertEqual([], limited.exchange("FOLDER", "/new"))
        self.assertTrue(os.path.isdir(server.file("folder", "new")))

    def test_account_folder_outside(self):
        """Nobody can give an account such a folder, but the files can be from somebody else."""
        for folder, expected in (("..", "/readme.txt"), ("../outside", None), ("/../../outside", None), ("folder/../../outside", None),
                                 ("..\0/outside", "/readme.txt"), ("folder\0/x", "/inner.txt"), ("deep/../folder/.", "/inner.txt")):
            for is_group in (False, True):
                with self.subTest(folder, group=is_group):
                    group = group_fields("group", **ALL_FILES)[:24] + [folder]
                    server = self.start_server(files={"outside/precious.txt": "precious", "groups": account_line(group)},
                                               limited=dict(ALL_FILES, **({"group": "group"} if is_group else {"files": folder})))
                    limited = self.login(server, "limited")
                    if expected:
                        paths = list(limited.list("/", recursive=True)[0])
                        self.assertIn(expected, paths)
                        self.assertFalse([path for path in paths if "precious" in path], paths)
                        self.assertEqual({}, limited.search("precious"))
                    else:
                        self.assert_error(520, limited, "LIST", "/")
                    limited.exchange("FOLDER", "/new")
                    self.assertFalse(os.path.exists(server.path("new")))
                    self.assertFalse(os.path.exists(server.path("outside", "new")))
                    self.assert_error(520, limited, "GET", "/precious.txt", 0)


class SeparatorTest(DaemonTestCase):
    """Windows stores a character that names can not contain as another one, which a client can send itself."""

    NAMES = ("folder\uf004300 1\uf01cadmin\uf01cfake\uf004", "\uf01d\uf01e\uf00d\uf00a", "Icon\uf00d\uf004", "\uf07f\uf001")

    def test_names_with_characters_for_separators(self):
        server = self.start_server()
        admin = self.login(server, "admin", "secret")
        other = self.login(server, "admin", "secret", nick="other")
        for name in self.NAMES:
            self.assertEqual([], admin.exchange("FOLDER", "/" + name))
        for name in self.NAMES:
            self.assertEqual([], admin.exchange("FOLDER", "/%s/%s" % (name, name)))
        for recursive in (False, True):
            files, _ = other.list("/", recursive=recursive)
            for name in self.NAMES:
                self.assertIn("/" + name, files)
                self.assertEqual("/" + name, other.stat("/" + name)["path"])
        self.assertEqual(["/%s/%s" % (self.NAMES[0], self.NAMES[0])], list(other.list("/" + self.NAMES[0])[0]))
        for name in self.NAMES:
            self.assertEqual([], admin.exchange("DELETE", "/" + name))
        self.assertFalse(set("/" + name for name in self.NAMES) & set(other.list("/")[0]))


class SymlinkTest(DaemonTestCase):
    """Users cannot create links. The administrator can; the server follows them on purpose."""

    def start(self, links):
        server = self.start_server(start=False, files={"outside/precious.txt": "precious"})
        for name, target in links.items():
            os.symlink(target.format(root=server.root), server.file(name))
        return server.start()

    def test_links_are_followed(self):
        server = self.start({"folder link": "{root}/outside", "file link": "{root}/outside/precious.txt"})
        guest = self.login(server)
        self.assertIn("/folder link/precious.txt", guest.list("/", recursive=True)[0])
        self.assertEqual(b"precious", guest.download("/folder link/precious.txt"))
        self.assertEqual("8", guest.stat("/file link")["size"])
        self.assertIn("/folder link/precious.txt", guest.search("precious"))
        self.assert_alive(server)

    def test_loops_and_dangling_links(self):
        server = self.start({"loop": "{root}/files", "self": "self", "dangling": "{root}/missing"})
        guest = self.login(server)
        self.assertIn("/readme.txt", guest.list("/", recursive=True)[0])
        guest.search("readme")
        for name in ("self", "dangling"):
            guest.exchange("STAT", "/" + name)
            self.assertIn(guest.codes("GET", "/" + name, 0)[0], (500, 520))
        self.assert_alive(server)

    def test_deleting_a_link_keeps_its_target(self):
        server = self.start({"folder link": "{root}/outside", "file link": "{root}/outside/precious.txt"})
        admin = self.login(server, "admin")
        for name in ("folder link", "file link"):
            self.assertEqual([], admin.exchange("DELETE", "/" + name))
            self.assertFalse(os.path.lexists(server.file(name)))
        self.assertEqual("precious", server.read("outside/precious.txt"))

    def test_deleting_a_folder_keeps_targets_of_links_in_it(self):
        """_wi_fs_delete_directory (wi-fs.c) walks with WI_FTS_LOGICAL and deletes what links point to."""
        server = self.start({"folder/link": "{root}/outside"})
        self.login(server, "admin").exchange("DELETE", "/folder")
        self.assertEqual("precious", server.read("outside/precious.txt"))
