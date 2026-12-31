"""Wired 1.2: the files that are new since a certain time."""

import os
import shutil
import signal
import time

import client
import system
from harness import DROPBOX, FOLDER, user_fields, wait_until
from test_boards import BoardsTestCase
from test_profiles import seconds

ALL = dict(password="secret", download=1, upload=1, upload_anywhere=1, create_folders=1, alter_files=1, delete_files=1)
BEGINNING = "1970-01-02T00:00:00+00:00"


class NewFilesTestCase(BoardsTestCase):
    def start_indexed(self, config=None, **accounts):
        server = self.start_boards(config={"index": "files.index", **(config or {})}, uploader=ALL, viewer={**ALL, "view_dropboxes": 1}, **accounts)
        server.wait_log("Indexed", timeout=120)
        return server

    def index(self, server):
        count = server.log().count("Indexed")
        server.send_signal(signal.SIGUSR2)
        server.wait_log("Indexed", count + 1, timeout=120)

    def restart(self, server, **settings):
        """With other settings. After an upload, macOS adds threads to the server that must not get the signal of reload()."""
        server.settings.update(settings)
        server.write_config()
        server.restart()

    def new(self, connection, *attributes, since=BEGINNING, more=False):
        """The paths of the files, with the highest number first."""
        return [message.fields[0] for message in self.messages(connection, *attributes, since=since, more=more)]

    def messages(self, connection, *attributes, since=BEGINNING, more=False):
        result = connection.run("NEWFILES", since, *attributes)
        self.assertEqual((0, {"more": str(int(more))}), result[:2])
        messages = [message for message in result.messages if message.code in (420, 421)]
        self.assertEqual({420}, {420} | {message.code for message in messages})
        numbers = [int(message.attributes["id"]) for message in messages]
        self.assertEqual(sorted(numbers, reverse=True), numbers)
        return messages

    def put(self, server, *components, text="text"):
        path = server.file(*components)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as file:
            file.write(text)
        return path


class NewFilesTest(NewFilesTestCase):
    def test_paths_that_lead_elsewhere(self):
        """The database can be from somebody else. Not even whether another file exists is told."""
        server = self.start_indexed({"show dot files": "yes"})
        uploader = self.member(server, "uploader")
        uploader.upload("/new.txt", b"text")
        self.assertEqual(["/new.txt"], self.new(uploader))
        server.stop()
        server.write("precious.txt", "precious")
        self.query(server, "UPDATE files SET path = '/../precious.txt' WHERE path = '/new.txt'")
        server.settings["index"] = None
        server.write_config()
        server.start()
        self.assertEqual([], self.new(self.member(server, "uploader")))

    def test_uploads(self):
        server = self.start_indexed()
        uploader, guest = self.member(server, "uploader"), self.extended(server)
        self.assertEqual([], self.new(uploader), "nothing that was there before is new")
        start = time.time()
        uploader.upload("/folder/new one", b"12345")
        uploader.upload("/second", b"")
        last, first = self.messages(guest)
        self.assertEqual((["/second", "0", "0"], ["/folder/new one", "0", "5"]), (last.fields[:3], first.fields[:3]))
        self.assertEqual({"id", "found"}, set(first.attributes))
        self.assertAlmostEqual(start, seconds(first.attributes["found"]), delta=60)
        stat = uploader.stat("/folder/new one")
        self.assertEqual([stat["created"], stat["modified"]], first.fields[3:])
        self.index(server)
        self.assertEqual(["/second", "/folder/new one"], self.new(guest))
        self.assertEqual(first.attributes, self.messages(guest)[1].attributes, "the numbers stay")
        server.restart()
        self.assertEqual(["/second", "/folder/new one"], self.new(self.extended(server)))

    def test_upload_that_is_not_complete(self):
        server = self.start_indexed()
        uploader = self.member(server, "uploader")
        transfer, _ = uploader.start_upload("/half", b"x" * 1000)
        transfer.write(b"x" * 500)
        wait_until(lambda: [name for name in os.listdir(server.file()) if name.startswith("half")])
        self.index(server)
        self.assertEqual([], self.new(uploader))
        transfer.write(b"x" * 500)
        transfer.wait_finished()
        wait_until(lambda: self.new(uploader) == ["/half"])
        transfer.close()

    def test_without_an_index(self):
        """Then only the uploads are known, and what was there is not new when there is an index later."""
        server = self.start_boards(uploader=ALL)
        uploader = self.member(server, "uploader")
        uploader.upload("/uploaded", b"x")
        self.assertEqual(["/uploaded"], self.new(uploader))
        self.restart(server, index="files.index")
        server.wait_log("Indexed", timeout=120)
        uploader = self.member(server, "uploader")
        self.assertEqual(["/uploaded"], self.new(uploader))
        self.put(server, "found")
        self.index(server)
        self.assertEqual(["/found", "/uploaded"], self.new(uploader))

    def test_found_by_the_index(self):
        """No matter how old the dates of the file are."""
        server = self.start_indexed()
        guest = self.extended(server)
        path = self.put(server, "folder", "deep", "down", "old")
        os.utime(path, (100000, 100000))
        os.link(path, server.file("folder", "again"))
        os.symlink(path, server.file("link"))
        self.put(server, ".wired", "comments")
        self.put(server, ".hidden")
        self.index(server)
        self.assertEqual(1, len(self.new(guest)), "the same file, by whatever name")
        self.index(server)
        self.assertEqual(1, len(self.new(guest)))
        name = "caf\u00e9 % ' \N{THUMBS UP SIGN}"
        self.put(server, name)
        self.index(server)
        self.assertEqual("/" + name, self.new(guest)[0])

    def test_moves(self):
        server = self.start_indexed()
        uploader, viewer = self.member(server, "uploader"), self.member(server, "viewer")
        uploader.upload("/folder/new", b"x")
        number = self.messages(uploader)[0].attributes
        for source, target in (("/folder/new", "/renamed"), ("/renamed", "/folder/RENAMED"), ("/folder/RENAMED", "/folder/Renamed"),
                               ("/folder", "/other folder"), ("/readme.txt", "/other name")):
            self.assertEqual(0, uploader.run("MOVE", source, target).code)
        self.assertEqual([("/other folder/Renamed", number)], [(message.fields[0], message.attributes) for message in self.messages(uploader)])
        self.index(server)
        self.assertEqual([("/other folder/Renamed", number)], [(message.fields[0], message.attributes) for message in self.messages(uploader)])
        # another program, and the index finds out
        os.rename(server.file("other folder"), server.file("third folder"))
        self.index(server)
        self.assertEqual([("/third folder/Renamed", number)], [(message.fields[0], message.attributes) for message in self.messages(uploader)])
        # into a drop box and out of it
        self.assertEqual(0, uploader.run("MOVE", "/third folder/Renamed", "/Drop Box/x").code)
        for _ in range(2):
            self.assertEqual([], self.new(uploader))
            self.assertEqual([], self.new(viewer))
            self.index(server)
        self.assertEqual(0, viewer.run("MOVE", "/Drop Box/x", "/x").code)
        message, = self.messages(uploader)
        self.assertEqual("/x", message.fields[0])
        self.assertGreater(int(message.attributes["id"]), int(number["id"]))
        self.assertEqual(0, viewer.run("FOLDER", "/Drop Box/several").code)
        self.put(server, "Drop Box", "several", "one")
        self.assertEqual(0, viewer.run("MOVE", "/Drop Box/several", "/several").code)
        self.index(server)
        self.assertEqual(["/x"], self.new(uploader), "it still is a drop box itself")
        self.assertEqual(0, viewer.run("TYPE", "/several", FOLDER).code)
        self.index(server)
        self.assertEqual(["/several/one", "/x"], self.new(uploader))

    def test_folder_out_of_a_drop_box(self):
        """Without an index, too. What is still in a drop box or not complete stays hidden."""
        server = self.start_boards(uploader=ALL, viewer={**ALL, "view_dropboxes": 1})
        uploader, viewer = self.member(server, "uploader"), self.member(server, "viewer")
        for name in ("one", "deeper/two", "deeper/.hidden", "deeper/three.WiredTransfer", "secret/four"):
            self.put(server, "Drop Box", "several", *name.split("/"))
        self.assertEqual(0, viewer.run("TYPE", "/Drop Box/several/secret", DROPBOX).code)
        self.assertEqual(0, viewer.run("MOVE", "/Drop Box/several", "/several").code)
        self.assertEqual({"/several/one", "/several/deeper/two"}, set(self.new(uploader)))
        self.assertEqual(0, viewer.run("TYPE", "/several/secret", FOLDER).code)
        self.assertEqual({"/several/one", "/several/deeper/two", "/several/secret/four"}, set(self.new(uploader)))
        # one that becomes a drop box and a folder again is like one that comes out of another
        uploader.upload("/several/five", b"x")
        numbers = lambda: {message.fields[0]: int(message.attributes["id"]) for message in self.messages(uploader)}
        before = numbers()
        self.assertEqual(0, viewer.run("TYPE", "/several", DROPBOX).code)
        self.assertEqual({}, numbers())
        self.assertEqual(0, viewer.run("TYPE", "/several", FOLDER).code)
        self.assertEqual(set(before), set(numbers()))
        self.assertGreater(min(numbers().values()), max(before.values()))

    def test_hidden_files(self):
        """What the settings leave out of other lists is not in this one either."""
        server = self.start_boards(config={"ignore expression": "/secret/"}, uploader=ALL)
        uploader = self.member(server, "uploader")
        for folder in ("/.folder", "/folder/deeper"):
            uploader.run("FOLDER", folder)
        for path in ("/.dot", "/.folder/one", "/folder/secrets", "/folder/deeper/two"):
            uploader.upload(path, b"x")
        self.assertEqual(["/folder/deeper/two"], self.new(uploader))
        self.restart(server, **{"show dot files": "yes"})
        self.assertEqual(["/folder/deeper/two", "/.folder/one", "/.dot"], self.new(self.member(server, "uploader")))

    def test_deletion(self):
        server = self.start_indexed()
        uploader = self.member(server, "uploader")
        for path in ("/folder/new", "/new"):
            uploader.upload(path, b"x")
        first = {message.fields[0]: int(message.attributes["id"]) for message in self.messages(uploader)}
        self.assertEqual(0, uploader.run("DELETE", "/folder").code)
        self.assertEqual(["/new"], self.new(uploader))
        os.remove(server.file("new"))
        self.assertEqual([], self.new(uploader), "also before the index knows it")
        self.put(server, "folder", "new")
        uploader.upload("/new", b"y")
        self.index(server)
        self.assertEqual(["/folder/new", "/new"], self.new(uploader))
        self.assertGreater(min(int(message.attributes["id"]) for message in self.messages(uploader)), max(first.values()))

    def test_volume_that_comes_back(self):
        server = self.start_indexed()
        guest = self.extended(server)
        self.put(server, "volume", "new")
        self.index(server)
        shutil.move(server.file("volume"), server.path("away"))
        self.index(server)
        self.assertEqual([], self.new(guest))
        shutil.move(server.path("away"), server.file("volume"))
        self.index(server)
        self.assertEqual(["/volume/new"], self.new(guest))
        self.assertEqual([], self.new(guest, since="2100-01-01T00:00:00Z"))
        os.rename(server.file(), server.path("files.away"))
        count = server.log().count("Could not index")
        server.send_signal(signal.SIGUSR2)
        server.wait_log("Could not index", count + 1)
        os.rename(server.path("files.away"), server.file())
        self.assertEqual(["/volume/new"], self.new(guest))

    def test_what_a_user_can_see(self):
        server = self.start_indexed(inside={**ALL, "files": "/folder"})
        uploader, inside = self.member(server, "uploader"), self.member(server, "inside")
        uploader.upload("/outside", b"x")
        uploader.upload("/folder/from outside", b"x")
        inside.upload("/from inside", b"x")
        self.put(server, "folder2", "x")
        self.index(server)
        self.assertEqual(["/from inside", "/from outside"], self.new(inside))
        self.assertEqual(["/folder2/x", "/folder/from inside", "/folder/from outside", "/outside"], self.new(uploader))
        self.assertEqual(0, inside.run("MOVE", "/from inside", "/moved").code)
        self.assertEqual(["/moved", "/from outside"], self.new(inside))
        # a folder that becomes a drop box hides its files at once
        self.assertEqual(0, uploader.run("TYPE", "/folder2", DROPBOX).code)
        self.assertNotIn("/folder2/x", self.new(uploader))
        self.assertNotIn("/folder2/x", self.new(self.member(server, "viewer")))
        uploader.upload("/Drop Box/secret", b"x")
        self.index(server)
        self.assertEqual(["/folder/moved", "/folder/from outside", "/outside"], self.new(uploader))

    def test_pages(self):
        server = self.start_indexed(inside={**ALL, "files": "/folder"})
        uploader, inside = self.member(server, "uploader"), self.member(server, "inside")
        for number in range(1200):
            self.put(server, "many", str(number))
        self.put(server, "folder", "hers")
        self.index(server)
        names, before = [], []
        while True:
            messages = self.messages(uploader, "limit=500", *before, more=len(names) < 1000)
            names += [message.fields[0] for message in messages]
            before = ["before=" + messages[-1].attributes["id"]]
            if len(messages) < 500:
                break
        self.assertEqual(1201, len(names))
        self.assertEqual({"/folder/hers", *("/many/%d" % number for number in range(1200))}, set(names))
        self.assertEqual(200, len(self.new(uploader, more=True)))
        self.assertEqual(["/hers"], self.new(inside, "limit=1"))
        self.assertEqual([], self.new(uploader, "before=1"))

    def test_since(self):
        server = self.start_indexed()
        uploader = self.member(server, "uploader")
        for name in ("a", "b"):
            uploader.upload("/" + name, b"x")
        self.query(server, "UPDATE files SET found = 86400 WHERE path = '/a'")
        self.query(server, "UPDATE files SET found = 86500 WHERE path = '/b'")
        for since, expected in (("1970-01-02T00:00:00Z", ["/b", "/a"]), ("1970-01-02T01:00:00+01:00", ["/b", "/a"]), ("1970-01-02T00:00:01Z", ["/b"]),
                                ("1970-01-02T00:01:40Z", ["/b"]), ("1970-01-02T00:01:41Z", []), ("1960-01-01T00:00:00Z", ["/b", "/a"])):
            self.assertEqual(expected, self.new(uploader, since=since), since)

    def test_errors(self):
        server = self.start_indexed()
        guest = self.extended(server)
        for code, *command in ((503, "NEWFILES"), (503, "NEWFILES", ""), (503, "NEWFILES", "yesterday"), (542, "NEWFILES", BEGINNING, "limit=0"),
                               (542, "NEWFILES", BEGINNING, "limit=1001"), (542, "NEWFILES", BEGINNING, "before=x")):
            self.assertEqual(code, guest.run(*command).code, command)
        self.assertEqual(501, self.extended(server, extension=client.TAGS_ONLY).run("NEWFILES", BEGINNING).code)
        system.move_database(server.path("database"), server.path("moved"))
        self.assertEqual(500, guest.run("NEWFILES", BEGINNING).code)

    def test_index_without_the_store(self):
        """The index works as ever, and later nothing seems to be gone or new that was there."""
        server = self.start_indexed()
        uploader = self.member(server, "uploader")
        uploader.upload("/new", b"x")
        system.move_database(server.path("database"), server.path("moved"))
        self.index(server)
        os.rename(server.path("moved"), server.path("database"))
        server.restart()
        self.index(server)
        self.assertEqual(["/new"], self.new(self.extended(server)))

    def test_another_folder(self):
        server = self.start_indexed()
        uploader = self.member(server, "uploader")
        uploader.upload("/new", b"x")
        shutil.copytree(server.file(), server.path("others"))
        self.restart(server, files="others")
        self.index(server)
        uploader = self.member(server, "uploader")
        self.assertEqual([], self.new(uploader))
        uploader.upload("/newer", b"x")
        self.assertEqual(["/newer"], self.new(uploader))
