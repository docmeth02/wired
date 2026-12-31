"""Wired 1.2: pictures in the chat, in messages and on boards, and the files behind them."""

import concurrent.futures
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest

import client
import system
from harness import account_line, group_fields, user_fields, wait_until
from test_boards import ADMIN, NEWS, BoardsTestCase, grants
from test_maintenance import MaintenanceTestCase
from test_rights import rights_line

GS, RS = "\x1d", "\x1e"
PICTURES = client.EXTENSION + " pictures=1"
FIXTURES = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "fixtures", "pictures")
FORMATS = {"picture.png": "png", "picture.jpeg": "jpeg", "picture.gif": "gif", "picture.heic": "heic", "lossy.webp": "webp",
           "lossless.webp": "webp", "extended.webp": "webp"}
FIELDS = ("id", "type", "size", "name", "path", "width", "height")
MARK = ".wired-pictures"


def fixture(name):
    with open(os.path.join(FIXTURES, name), "rb") as file:
        return file.read()


PNG = fixture("picture.png")


def png(size):
    """With as many bytes; what follows after the picture is not looked at."""
    return PNG + bytes(size - len(PNG))


class PicturesTestCase(BoardsTestCase):
    def start_pictures(self, config=None, users="", **accounts):
        """With "confined" as well, who can only reach a folder."""
        accounts = {"admin": dict(ADMIN, delete_files=1, alter_files=1, create_folders=1, upload=1, upload_anywhere=1, download=1,
                                  view_dropboxes=1),
                    "member": dict(password="secret", download=1, post_news=1), "other": dict(password="secret", download=1),
                    "guest": dict(download=1), **accounts}
        confined = account_line(user_fields("confined", "secret", files="/folder", download=1))
        return self.start_boards(users=confined + users, config={"attachments": "yes", **(config or {})}, **accounts)

    def pictures(self, server, name="member", password="secret"):
        """A session that knows pictures."""
        return self.extended(server, name, "" if name == "guest" else password, extension=PICTURES)

    def transfer(self, server, key):
        connection = client.TransferConnection(server.port + 1, key)
        self.addCleanup(connection.close)
        return connection

    def begin(self, connection, size, name="Sunset.png"):
        """The number and the key."""
        result = connection.run("ATTACH", name, size)
        self.assertEqual(0, result.code)
        message = next(message for message in result.messages if message.code == 403)
        connection.pending += [other for other in result.messages if other.code != 403]
        return message.fields

    def upload(self, server, connection, data=PNG, name="Sunset.png", code=0):
        """The 404 after the transfer."""
        number, key = self.begin(connection, len(data), name)
        with self.transfer(server, key) as transfer:
            transfer.write(data)
            transfer.wait_finished()
        message = connection.wait_for(404)
        self.assertEqual([number, str(code)], message.fields)
        return message

    def attach(self, server, connection, data=PNG, name="Sunset.png"):
        return self.upload(server, connection, data, name).fields[0]

    def fetch(self, server, connection, number, code=0):
        """The octets, or None after the expected error."""
        result = connection.run("PICTURE", number)
        self.assertEqual(code, result.code)
        connection.pending += [message for message in result.messages if message.code != 403]
        if code:
            return None
        message = next(message for message in result.messages if message.code == 403)
        with self.transfer(server, message.fields[1]) as transfer:
            data = transfer.read_all()
        self.assertEqual(str(len(data)), message.attributes["size"])
        return data

    def show(self, connection, *numbers, text="Look", code=0):
        """In the public chat; returns the number of the entry."""
        result = connection.run("SAY", 1, text, "pictures=" + GS.join(numbers))
        self.assertEqual(code, result.code)
        connection.pending += result.messages
        return result.attributes.get("id")

    @staticmethod
    def parse(attribute):
        return [dict(zip(FIELDS, item.split(RS))) for item in attribute.split(GS)]

    def stored(self, server):
        """The numbers of all pictures that are on the disk."""
        return sorted((name.removesuffix(".new") for name in os.listdir(server.path("pictures")) if name != MARK), key=int)

    def kept(self, server):
        """The files that no picture has."""
        return sorted(name for name in os.listdir(server.path("pictures.old")) if name != MARK)

    def attachments(self, server, folder="Attachments"):
        return sorted(os.path.relpath(os.path.join(path, name), server.file())
                      for path, _, names in os.walk(server.file(folder)) for name in names if ".wired" not in path)

    def wait_stored(self, server, *numbers):
        wait_until(lambda: self.stored(server) == list(numbers), message="the pictures are not " + repr(numbers))

    def wait_attachments(self, server, count):
        wait_until(lambda: len(self.attachments(server)) == count, message="there are not %d attachments" % count)

    def check_deletion_that_fails(self, server, folder, number, entry, files):
        """The database only forgets the picture when the file is gone, and the log doesn't repeat it."""
        if system.user_id() == 0:
            self.skipTest("root can write everywhere")
        if system.WINDOWS:
            self.skipTest("the owner of a file can delete it there, whatever the folder allows")
        member = self.pictures(server)
        system.chmod(folder, 0o500)
        self.addCleanup(lambda: os.path.isdir(folder) and system.chmod(folder, 0o700))
        self.assertEqual(0, member.run("DELETEENTRY", entry).code)
        server.wait_log("Could not delete 1 deleted pictures")
        for _ in range(3):
            self.reload(server)
            time.sleep(0.2)
        self.assertEqual(1, server.log().count("Could not delete"))
        self.assertEqual([(int(number),)], self.query(server, "SELECT number FROM pictures WHERE stored"))
        self.assertEqual(files, (self.stored(server), self.kept(server), self.attachments(server)))
        self.fetch(server, member, number, code=540)
        system.chmod(folder, 0o700)
        self.reload(server)
        wait_until(lambda: not self.query(server, "SELECT number FROM pictures WHERE stored"), message="the picture is still there")
        self.assertEqual(([], [], []), (self.stored(server), self.kept(server), self.attachments(server)))
        self.assertEqual(1, server.log().count("Could not delete"))


class SendingTest(PicturesTestCase):
    def test_negotiation(self):
        server = self.start_pictures()
        member = self.pictures(server)
        self.assertIn(" pictures=1", member.extension)
        self.assertEqual(("4", "10000000"), (member.parameters["pictures"], member.parameters["picture-size"]))
        old = self.member(server, "other")
        self.assertNotIn("pictures", old.extension)
        self.assertFalse({"pictures", "picture-size"} & set(old.parameters))
        for command in (("ATTACH", "a.png", 100), ("PICTURE", 1)):
            self.assertEqual(501, old.run(*command).code)
        self.assertNotIn("pictures", self.extended(server, extension="x1 draft=1 pictures=1").extension)
        self.assertEqual([503], member.codes("ATTACH", "a.png", 100))

    def test_switch(self):
        server = self.start_pictures({"pictures": "no"})
        self.assertNotIn("pictures", self.pictures(server).extension)
        self.reload(server, pictures="yes", message_pictures=2, picture_size=5000)
        member = self.pictures(server)
        self.assertEqual(("2", "5000"), (member.parameters["pictures"], member.parameters["picture-size"]))
        number = self.attach(server, member)
        self.reload(server, pictures="no")
        parameters = member.wait_for(210).fields[1].split(" ")
        self.assertIn("pictures=0", parameters)
        self.assertEqual(516, member.run("ATTACH", "a.png", 100).code)
        self.show(member, number, code=516)

    def test_formats(self):
        server = self.start_pictures()
        member = self.pictures(server)
        for name, kind in FORMATS.items():
            with self.subTest(name):
                data = fixture(name)
                # The name says nothing about the format.
                message = self.upload(server, member, data, "Sunset.txt")
                self.assertEqual({"type": kind, "width": "80", "height": "48"}, message.attributes)
                self.show(member, message.fields[0])
                self.assertEqual(data, self.fetch(server, member, message.fields[0]))
                time.sleep(0.1)

    def test_refused_content(self):
        server = self.start_pictures()
        member = self.pictures(server)
        width = PNG.index(b"IHDR") + 4
        for data in (b"Hello", b"<svg xmlns='http://www.w3.org/2000/svg'/>", PNG[:20], b"GIF89a", bytes(1000),
                     PNG[:width] + b"\x00\x01\x00\x00" + PNG[width + 4:]):
            with self.subTest(data[:30]):
                self.assertEqual({}, self.upload(server, member, data, code=542).attributes)
        self.assertEqual([], self.stored(server))

    def test_errors(self):
        server = self.start_pictures(users=rights_line(user_fields("silent", "secret"), "send-pictures=0"))
        member = self.pictures(server)
        self.assert_codes(member, (
            (542, "ATTACH", "", 100), (542, "ATTACH", "x" * 201, 100), (542, "ATTACH", "a\nb", 100), (542, "ATTACH", "a\tb", 100),
            (542, "ATTACH", "a.png", 0), (542, "ATTACH", "a.png", 10000001), (503, "ATTACH", "a.png", -1), (503, "ATTACH", "a.png", "x"),
            (503, "ATTACH", "a.png"), (540, "PICTURE", 1), (540, "PICTURE", 999999), (503, "PICTURE", "x"), (540, "PICTURE", 2 ** 64)))
        for name in ("silent", "guest"):
            self.assertEqual(516, self.pictures(server, name).run("ATTACH", "a.png", 100).code)
        self.show(member, self.attach(server, member, name="x" * 200))
        self.assertEqual("x" * 200, self.parse(member.wait_for(300).attributes["pictures"])[0]["name"])

    def test_lost_connection(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number, key = self.begin(member, 1000)
        self.show(member, number, code=540)
        with self.transfer(server, key) as transfer:
            transfer.write(PNG[:50])
            wait_until(lambda: self.stored(server) == [number])
            # A key is only good for a single connection.
            with self.transfer(server, key) as other:
                self.assertEqual(b"", other.read_all())
        self.assertEqual([number, "500"], member.wait_for(404).fields)
        self.show(member, number, code=540)
        self.assertEqual([], self.stored(server))

    def test_unused_key(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number, key = self.begin(member, len(PNG))
        self.assertEqual([number, "500"], member.wait_for(404).fields)
        with self.transfer(server, key) as transfer:
            self.assertEqual(b"", transfer.read_all())

    def test_chunks_and_surplus(self):
        server = self.start_pictures()
        member = self.pictures(server)
        data = png(100000)
        number, key = self.begin(member, len(data))
        with self.transfer(server, key) as transfer:
            transfer.write(data[:10], chunk=1)
            transfer.write(data[10:] + b"more than was announced", chunk=777)
            self.assertEqual([number, "0"], member.wait_for(404).fields)
        self.show(member, number)
        self.assertEqual(data, self.fetch(server, member, number))

    def test_use(self):
        """Only the sender, only once, and only as often as the server says; a command that fails uses nothing."""
        server = self.start_pictures()
        member, other = self.pictures(server), self.pictures(server, "other")
        numbers = [self.attach(server, member) for _ in range(5)]
        self.show(other, numbers[0], code=540)
        self.show(member, *numbers, code=542)
        self.show(member, numbers[0], numbers[0], code=542)
        self.show(member, numbers[0], "999999", code=540)
        self.show(member, "", code=542)
        self.show(member, "x", code=542)
        for command in (("SAY", 1), ("MSG", other.uid)):
            for number, code, text in (("999999", 540, "Not Found"), ("x", 542, "Content Refused")):
                member.send(*command, "text", "pictures=" + number)
                self.assertEqual([text], member.wait_for(code).fields)
        self.assertEqual(540, member.run("WRITE", "b99", "text", "pictures=" + numbers[0]).code)
        self.assertEqual(540, member.run("SAY", 99, "text", "pictures=" + numbers[0]).code)
        self.assertEqual(542, member.run("SAY", 1, "text", "style=x", "pictures=" + numbers[0]).code)
        self.assertEqual(542, member.run("SAY", 1, "").code)
        self.assertEqual(542, member.run("ME", 1, "", "pictures=" + numbers[0]).code)
        self.assertEqual([], self.attachments(server))
        self.show(member, *numbers[:4], text="")
        self.assertEqual(numbers[:4], [picture["id"] for picture in self.parse(member.wait_for(300).attributes["pictures"])])
        for number in numbers[:4]:
            self.show(member, number, code=540)
        self.show(member, numbers[4])
        self.assertEqual(5, len(self.attachments(server)))

    def test_same_picture_twice(self):
        server = self.start_pictures()
        member = self.pictures(server)
        first, second = self.attach(server, member), self.attach(server, member)
        self.assertNotEqual(first, second)
        entry = self.show(member, first)
        self.show(member, second)
        self.assertEqual(0, member.run("DELETEENTRY", entry).code)
        self.wait_stored(server, second)
        self.assertEqual(PNG, self.fetch(server, member, second))

    def test_end_of_the_session(self):
        server = self.start_pictures()
        member = self.pictures(server)
        self.attach(server, member)
        number, key = self.begin(member, 1000)
        transfer = self.transfer(server, key)
        transfer.write(PNG[:50])
        wait_until(lambda: len(self.stored(server)) == 2)
        member.close()
        self.wait_stored(server)
        self.assertEqual(b"", transfer.read_all())

    def test_limits(self):
        server = self.start_pictures({"picture size": 100000000, "picture space": 0})
        member, other = self.pictures(server), self.pictures(server, "other")
        for _ in range(4):
            self.begin(member, 1000)
        for connection in member, self.pictures(server):
            self.assertEqual((541, {}), connection.run("ATTACH", "a.png", 1000)[:2])
        self.begin(other, 90000000)
        self.begin(other, 90000000)
        result = other.run("ATTACH", "a.png", 90000000)
        self.assertEqual(541, result.code)
        self.assertGreater(int(result.attributes["retry"]), 3600)
        for _ in range(5):
            result = member.run("ATTACH", "a.png", 1000)
        self.assertIn(int(member.run("ATTACH", "a.png", 1000).attributes["retry"]), range(1, 61))

    def test_slow_upload(self):
        """A client that always sends a little must not keep its place."""
        server = self.start_pictures()
        member = self.pictures(server)
        number, key = self.begin(member, 100000)
        start = time.monotonic()
        with self.transfer(server, key) as transfer, self.assertRaises(OSError):
            for byte in PNG[:60]:
                transfer.write(bytes([byte]))
                time.sleep(1)
        self.assertIn(round(time.monotonic() - start), range(34, 42))
        self.assertEqual([number, "500"], member.wait_for(404).fields)
        server.wait_log("which was too slow")

    def test_names(self):
        server = self.start_pictures()
        member = self.pictures(server)
        for sent, name in (("photo\u202egpj.exe", "photogpj.exe"), ("\u2066a\u200b\u00ad.png\u2069", "a.png"),
                           ("\u05d0\U0001f469\u200d\U0001f4bb.png", "\u05d0\U0001f469\u200d\U0001f4bb.png")):
            number = self.attach(server, member, name=sent)
            self.show(member, number)
            self.assertEqual([name], [message.attributes["name"] for message in member.run("PICTURE", number).messages if message.code == 403])
        self.assertEqual(542, member.run("ATTACH", "\u202e\u200f", 1000).code)

    def test_idle_time(self):
        """Clients get pictures by themselves, also for somebody who is away."""
        server = self.start_pictures(member=dict(password="secret", download=1, get_user_info=1))
        member, watcher = self.pictures(server), self.pictures(server)
        number = self.attach(server, member)
        self.show(member, number)
        for command, active in ((("PICTURE", number), False), (("ENTRIES", "c1"), True)):
            before = watcher.info(member.uid)["idle_time"]
            time.sleep(1.1)
            self.assertEqual(0, member.run(*command).code)
            self.assertEqual(active, before != watcher.info(member.uid)["idle_time"], command)

    def test_downloads_at_the_same_time(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        self.show(member, number)
        keys = []
        for _ in range(4):
            result = member.run("PICTURE", number)
            keys += [message.fields[1] for message in result.messages if message.code == 403]
        for connection in member, self.pictures(server):
            self.fetch(server, connection, number, code=541)
        self.fetch(server, self.pictures(server, "other"), number)
        for key in keys:
            with self.transfer(server, key) as transfer:
                self.assertEqual(PNG, transfer.read_all())
        wait_until(lambda: member.run("PICTURE", number).code == 0)


class ChatTest(PicturesTestCase):
    def test_public_chat(self):
        server = self.start_pictures()
        member, guest, confined = self.pictures(server), self.pictures(server, "guest"), self.pictures(server, "confined")
        old, plain, narrow = self.member(server, "other"), self.plain(server), self.plain(server, "confined", "secret")
        number = self.attach(server, member)
        self.assertEqual([number], self.stored(server))
        for connection in (guest, old, plain):
            connection.sync()
        entry = self.show(member, number)
        path = "/Attachments/%s/%s-Sunset.png" % (time.strftime("%Y-%m"), number)
        attribute = dict(zip(FIELDS, (number, "png", str(len(PNG)), "Sunset.png", path, "80", "48")))
        for connection in (member, guest):
            message = connection.wait_for(300)
            self.assertEqual(("Look", [attribute]), (message.fields[2], self.parse(message.attributes["pictures"])))
        self.assertEqual([{**attribute, "path": ""}], self.parse(confined.wait_for(300).attributes["pictures"]))
        message = old.wait_for(300)
        self.assertEqual(("Look\n[Picture] " + path, {"id", "time"}), (message.fields[2], set(message.attributes)))
        self.assertEqual([(3, "Look"), (3, "[Picture] " + path)], [(len(message.fields), message.fields[2]) for message in (
            plain.wait_for(300), plain.wait_for(300))])
        self.assertEqual(["Look", "[Picture] Sunset.png"], [narrow.wait_for(300).fields[2] for _ in range(2)])
        # The same in the history.
        self.assertEqual([attribute], self.parse(self.entries(member)[0][0]["pictures"]))
        self.assertEqual("Look\n[Picture] " + path, self.entries(old)[0][0]["text"])
        self.assertNotIn("pictures", self.entries(old)[0][0])
        for connection in (member, guest, confined):
            self.assertEqual(PNG, self.fetch(server, connection, number))
        self.assertIn(path, plain.list("/Attachments", recursive=True)[0])
        self.assertEqual(PNG, plain.download(path))
        self.assertEqual([(entry,)], [(str(row[0]),) for row in self.query(server, "SELECT entry FROM pictures")])

    def test_without_text(self):
        server = self.start_pictures()
        member, plain = self.pictures(server), self.plain(server)
        self.show(member, self.attach(server, member), self.attach(server, member), text="")
        self.assertEqual("", member.wait_for(300).fields[2])
        texts = [plain.wait_for(300).fields[2] for _ in range(2)]
        self.assertTrue(all(text.startswith("[Picture] /Attachments/") for text in texts), texts)
        self.assertEqual([], [message for message in plain.sync() if message.code == 300])

    def test_edit_and_delete(self):
        server = self.start_pictures()
        member, guest = self.pictures(server), self.pictures(server, "guest")
        number = self.attach(server, member)
        entry = self.show(member, number)
        self.assertEqual(0, member.run("EDIT", entry, "").code)
        message = guest.wait_for(353)
        self.assertEqual(("", number), (message.fields[6], self.parse(message.attributes["pictures"])[0]["id"]))
        words = self.say(member, "words")
        self.assertEqual(542, member.run("EDIT", words, "").code)
        self.assertEqual(0, member.run("DELETEENTRY", entry).code)
        self.fetch(server, guest, number, code=540)
        self.wait_stored(server)
        self.wait_attachments(server, 0)
        wait_until(lambda: self.query(server, "SELECT COUNT(*) FROM pictures") == [(0,)])

    def test_edit_after_the_file_was_deleted(self):
        server = self.start_pictures()
        member = self.pictures(server)
        entry = self.show(member, self.attach(server, member))
        for path in self.attachments(server):
            os.unlink(server.path("files", path))
        self.assertEqual(542, member.run("EDIT", entry, "").code)
        message, = member.run("EDIT", entry, "words").messages
        self.assertEqual((353, "words"), (message.code, message.fields[6]))
        self.assertNotIn("pictures", message.attributes)
        self.wait_stored(server)

    def test_answers_and_reactions(self):
        """The place that an entry with pictures leaves for its answers has none, and nobody can get them any more."""
        server = self.start_pictures()
        member, other, old = self.pictures(server), self.pictures(server, "other"), self.member(server, "other")
        first, second = self.attach(server, member), self.attach(server, member)
        question = self.show(member, first, text="one\ntwo")
        result = member.run("SAY", 1, "", "reply=" + question, "pictures=" + second)
        self.assertEqual(0, result.code)
        answer = result.attributes["id"]
        message = other.wait_for(300, match=lambda message: "reply" in message.attributes)
        self.assertEqual((question, second), (message.attributes["reply"], self.parse(message.attributes["pictures"])[0]["id"]))
        self.assertEqual(0, other.run("REACT", question, "\U0001f600", 1).code)
        self.assertEqual(0, member.run("EDIT", question, "one\n\nthree").code)
        message = other.wait_for(353)
        self.assertEqual(("one\n\nthree", first), (message.fields[6], self.parse(message.attributes["pictures"])[0]["id"]))
        path = self.parse(message.attributes["pictures"])[0]["path"]
        self.assertEqual("one\n\nthree\n[Picture] " + path, old.wait_for(353).fields[6])
        self.assertEqual(0, member.run("DELETEENTRY", question).code)
        for connection in (other, old):
            message = connection.wait_for(353)
            self.assertEqual(("", "1"), (message.fields[6], message.attributes["deleted"]))
            self.assertNotIn("pictures", message.attributes)
        self.assertEqual([None, second], [self.parse(entry["pictures"])[0]["id"] if "pictures" in entry else None
                                          for entry in self.entries(other)[0]])
        self.fetch(server, other, first, code=540)
        self.wait_stored(server, second)
        self.wait_attachments(server, 1)
        self.assertEqual(0, member.run("DELETEENTRY", answer).code)
        self.wait_stored(server)
        self.wait_attachments(server, 0)

    def test_answer_that_is_refused(self):
        """The pictures can still be used, also without the entry that was answered."""
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        self.assertEqual(540, member.run("SAY", 1, "Look", "reply=99", "pictures=" + number).code)
        self.assertEqual([], self.attachments(server))
        self.show(member, number)
        self.assertEqual(PNG, self.fetch(server, member, number))

    def test_deletion_of_the_account(self):
        """The pictures stay or go with the entries."""
        server = self.start_pictures()
        admin, member, other = self.pictures(server, "admin"), self.pictures(server), self.pictures(server, "other")
        board = admin.run("CREATEBOARD", "board").attributes["id"]
        numbers = [self.attach(server, member) for _ in range(3)]
        entry = self.show(member, numbers[0])
        self.show(member, numbers[1])
        self.assertEqual(0, member.run("WRITE", "b" + board, "Look", "title=Look", "pictures=" + numbers[2]).code)
        self.assertEqual(0, other.run("SAY", 1, "answer", "reply=" + entry).code)
        kept = self.attach(server, other)
        kept_entry = self.show(other, kept)
        self.assertEqual(0, other.run("SAY", 1, "answer", "reply=" + kept_entry).code)
        self.wait_attachments(server, 4)
        self.assertEqual(0, admin.run("DELETEUSER", "member", "entries=1").code)
        self.wait_stored(server, kept)
        self.wait_attachments(server, 1)
        for number in numbers:
            self.fetch(server, other, number, code=540)
        self.assertEqual(["", "answer", "Look", "answer"], [entry["text"] for entry in self.entries(other)[0]])
        self.assertEqual(0, admin.run("DELETEUSER", "other").code)
        self.assertEqual(PNG, self.fetch(server, admin, kept))
        self.assertEqual([kept], self.stored(server))

    def test_older_entries(self):
        """Who may not read an entry gets the same answer as for a picture that never was."""
        server = self.start_pictures(users=rights_line(user_fields("newcomer", "secret"), "read-history=0 read-latest=0"))
        member = self.pictures(server)
        number = self.attach(server, member)
        self.show(member, number)
        newcomer = self.pictures(server, "newcomer")
        self.fetch(server, newcomer, number, code=540)
        number = self.attach(server, member)
        self.show(member, number)
        self.assertEqual(PNG, self.fetch(server, newcomer, number))

    def test_private_chat(self):
        server = self.start_pictures()
        member, other, admin, plain = (self.pictures(server), self.pictures(server, "other"), self.pictures(server, "admin"),
                                       self.plain(server))
        chat = member.run("PRIVCHAT").messages[-1].fields[0]
        for connection in (other, plain):
            member.run("INVITE", connection.uid, chat)
            connection.send("JOIN", chat)
            connection.sync()
        number = self.attach(server, member)
        self.assertEqual(0, member.run("SAY", chat, "Secret", "pictures=" + number).code)
        self.assertEqual("", self.parse(other.wait_for(300).attributes["pictures"])[0]["path"])
        self.assertEqual(["Secret", "[Picture] Sunset.png"], [plain.wait_for(300).fields[2] for _ in range(2)])
        self.assertEqual([], self.attachments(server))
        self.assertEqual([(0,)], self.query(server, "SELECT COUNT(*) FROM pictures"))
        self.assertEqual(PNG, self.fetch(server, other, number))
        self.assertEqual(PNG, self.fetch(server, self.pictures(server), number))     # another session of the sender
        self.fetch(server, admin, number, code=540)
        # Somebody who joins later has not received it.
        member.run("INVITE", admin.uid, chat)
        admin.run("JOIN", chat)
        self.fetch(server, admin, number, code=540)
        member.close()
        other.run("LEAVE", chat)
        admin.run("LEAVE", chat)
        self.assertEqual([number], self.stored(server))
        plain.send("LEAVE", chat)
        self.wait_stored(server)

    def test_private_messages(self):
        server = self.start_pictures()
        member, guest, other_guest = self.pictures(server), self.pictures(server, "guest"), self.pictures(server, "guest")
        plain = self.plain(server)
        number = self.attach(server, member)
        self.assertEqual(0, member.run("MSG", guest.uid, "", "pictures=" + number).code)
        message = guest.wait_for(305)
        self.assertEqual(("", ""), (message.fields[1], self.parse(message.attributes["pictures"])[0]["path"]))
        for connection in (guest, member):
            self.assertEqual(PNG, self.fetch(server, connection, number))
        self.fetch(server, other_guest, number, code=540)
        number = self.attach(server, member)
        self.assertEqual(0, member.run("MSG", plain.uid, "Look", "pictures=" + number).code)
        self.assertEqual([str(member.uid), "Look\n[Picture] Sunset.png"], plain.wait_for(305).fields)
        self.assertEqual(512, member.run("MSG", 9999, "x", "pictures=" + self.attach(server, member)).code)
        # Nobody knows any more who has received them.
        server.restart()
        self.assertEqual([], self.stored(server))

    def test_without_history(self):
        server = self.start_pictures({"history time": 0})
        member, guest = self.pictures(server), self.pictures(server, "guest")
        number = self.attach(server, member)
        self.show(member, number)
        self.assertIn("/Attachments/", self.parse(guest.wait_for(300).attributes["pictures"])[0]["path"])
        self.assertEqual(PNG, self.fetch(server, guest, number))
        self.fetch(server, self.pictures(server, "other"), number, code=540)
        self.assertEqual(1, len(self.attachments(server)))
        server.restart()
        self.assertEqual(([], []), (self.stored(server), self.attachments(server)))


class BoardPicturesTest(PicturesTestCase):
    def test_public_board(self):
        server = self.start_pictures()
        admin, member, guest, old = (self.pictures(server, "admin"), self.pictures(server), self.pictures(server, "guest"),
                                     self.member(server, "other"))
        board = self.create(admin)
        self.assertEqual("1", self.boards(member)[board]["public"])
        self.assertNotIn("public", self.boards(old)[board])
        topic = self.write(member, "b" + board, "", "pictures=" + self.attach(server, member))
        number = self.attach(server, member)
        self.write(member, "t" + topic, "Me too", "pictures=" + number)
        messages = [guest.wait_for(352) for _ in range(2)]
        self.assertTrue(all("/Attachments/" in message.attributes["pictures"] for message in messages))
        self.assertIn("Me too\n[Picture] /Attachments/", [old.wait_for(352) for _ in range(2)][1].fields[6])
        self.assertEqual(number, self.parse(self.listed(guest, "t" + topic)[1]["pictures"])[0]["id"])
        self.assertEqual(PNG, self.fetch(server, guest, number))
        self.assertEqual((0, 542), (member.run("EDIT", topic, "").code, member.run("EDIT", self.write(member, "b" + board), "").code))
        self.assertEqual(0, admin.run("DELETEBOARD", board).code)
        self.assertEqual([], self.attachments(server))
        self.fetch(server, guest, number, code=540)
        wait_until(lambda: not self.stored(server), 150)

    def test_restricted_board(self):
        server = self.start_pictures()
        admin, member, other = self.pictures(server, "admin"), self.pictures(server), self.pictures(server, "other")
        board = self.create(admin, "Closed", "closed=1", grants(("user", "member", 1, 1, 1)))
        self.assertNotIn("public", self.boards(member)[board])
        number = self.attach(server, member)
        topic = self.write(member, "b" + board, "text", "pictures=" + number)
        self.assertEqual("", self.parse(self.listed(member, "t" + topic)[0]["pictures"])[0]["path"])
        self.assertEqual([], self.attachments(server))
        self.assertEqual(PNG, self.fetch(server, admin, number))
        self.fetch(server, other, number, code=540)
        self.assertEqual(0, admin.run("EDITBOARD", board, grants(("user", "member", 0, None, None))).code)
        self.fetch(server, member, number, code=540)

    def test_board_that_is_no_longer_public(self):
        server = self.start_pictures()
        admin, member, guest = self.pictures(server, "admin"), self.pictures(server), self.pictures(server, "guest")
        board = self.create(admin)
        number = self.attach(server, member)
        self.write(member, "b" + board, "text", "pictures=" + number)
        self.show(member, self.attach(server, member))
        self.assertEqual(2, len(self.attachments(server)))
        member.sync()
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1", grants(("user", "member", 1, 1, 1))).code)
        self.assertNotIn("public", member.wait_for(361).attributes)
        self.assertEqual(1, len(self.attachments(server)))
        self.assertEqual("", self.parse(self.listed(member, "b" + board)[0]["pictures"])[0]["path"])
        self.assertEqual(PNG, self.fetch(server, member, number))
        self.fetch(server, guest, number, code=540)
        # It is public again, but what was written when it was not stays where it is.
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=0", grants(("user", "member", None, None, None))).code)
        self.assertEqual("1", self.boards(guest)[board]["public"])
        self.assertEqual(1, len(self.attachments(server)))

    def start_with_a_public_picture(self):
        """The board, the picture, and a function that locks and unlocks the folder with its file."""
        if system.user_id() == 0:
            self.skipTest("root can write everywhere")
        server = self.start_pictures()
        admin, member = self.pictures(server, "admin"), self.pictures(server)
        board = self.create(admin)
        number = self.attach(server, member)
        self.write(member, "b" + board, "text", "pictures=" + number)
        path, = self.attachments(server)
        folder = os.path.dirname(server.file(path))

        def set_writable(writable):
            if os.path.isdir(folder):
                system.chmod(folder, 0o700 if writable else 0o500)

        self.addCleanup(set_writable, True)
        set_writable(False)
        member.sync()
        return server, admin, member, board, number, path, set_writable

    def paths(self, connection, board):
        return [picture["path"] for entry in self.listed(connection, "b" + board) for picture in self.parse(entry["pictures"])]

    def test_closing_with_a_file_that_can_not_be_deleted(self):
        """The board stays open, and nothing has changed. Later it works."""
        server, admin, member, board, number, path, set_writable = self.start_with_a_public_picture()
        guest = self.pictures(server, "guest")
        for change in ("closed=1", grants(("user", "guest", 0, None, None))):
            self.assertEqual(500, admin.run("EDITBOARD", board, "name=Other", change).code)
            for connection in (admin, guest):
                attributes = self.boards(connection)[board]
                self.assertEqual(("Board", "1"), (attributes["name"], attributes["public"]))
                self.assertNotEqual("1", attributes.get("closed"))
            self.assertEqual(["/" + path], self.paths(guest, board))
        self.assertEqual([path], self.attachments(server))
        self.assertEqual(2, server.log().count("Could not delete"))
        self.assertEqual(0, admin.run("EDITBOARD", board, "name=Other").code)
        set_writable(True)
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1", grants(("user", "member", 1, 1, 1))).code)
        self.assertEqual([], self.attachments(server))
        self.assertEqual([""], self.paths(member, board))
        self.assertEqual(PNG, self.fetch(server, member, number))

    @unittest.skipUnless(hasattr(os, "chflags"), "files can't be locked here")
    def test_closing_with_a_locked_file(self):
        """None of the others is deleted either. A file that is only protected is no obstacle."""
        server, admin, member, board, _, path, set_writable = self.start_with_a_public_picture()
        set_writable(True)
        self.write(member, "b" + board, "text", "pictures=" + self.attach(server, member))
        first, second = self.attachments(server)
        os.chmod(server.file(first), 0o400)
        os.chflags(server.file(second), stat.UF_IMMUTABLE)
        self.addCleanup(lambda: os.path.exists(server.file(second)) and os.chflags(server.file(second), 0))
        self.assertEqual(500, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual([first, second], self.attachments(server))
        self.assertEqual(["/" + first, "/" + second], sorted(self.paths(member, board)))
        os.chflags(server.file(second), 0)
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual([], self.attachments(server))

    def test_account_that_closes_a_board_with_a_file_that_can_not_be_deleted(self):
        """The server doesn't forget the file, says where it is as long as it is there, and tries it again."""
        server, admin, member, board, _, path, set_writable = self.start_with_a_public_picture()
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("excluded", "secret"), "rights=read-boards=0").code)
        self.assertNotIn("public", member.wait_for(361).attributes)
        for _ in range(3):
            self.reload(server)
            time.sleep(0.2)
        self.assertEqual(["/" + path], self.paths(member, board))
        self.assertEqual([path], self.attachments(server))
        self.assertIn(server.log().count("Could not delete"), (1, 2))
        set_writable(True)
        self.reload(server)
        self.wait_attachments(server, 0)
        wait_until(lambda: self.paths(member, board) == [""])

    def test_deleted_board_with_a_file_that_can_not_be_deleted(self):
        server, admin, member, board, number, path, set_writable = self.start_with_a_public_picture()
        self.assertEqual(0, admin.run("DELETEBOARD", board).code)
        self.assertEqual([path], self.attachments(server))
        self.fetch(server, member, number, code=540)
        set_writable(True)
        self.reload(server)
        self.wait_attachments(server, 0)
        self.wait_stored(server)

    def test_search_after_closing(self):
        """The index still has the files that the server has deleted."""
        server = self.start_pictures(config={"index": "files.index", "search method": "index"})
        admin, member, guest = self.pictures(server, "admin"), self.pictures(server), self.pictures(server, "guest")
        board = self.create(admin)
        self.write(member, "b" + board, "text", "pictures=" + self.attach(server, member, name="Secret.png"))
        self.show(member, self.attach(server, member, name="Secret.png"))
        self.wait_attachments(server, 2)
        server.write("files/1-Secret.txt", "text")
        count = server.log().count("Indexed")
        server.send_signal(signal.SIGUSR2)
        server.wait_log("Indexed", count + 1, timeout=120)
        self.assertEqual(3, len(guest.search("Secret")))
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual(["/1-Secret.txt"] + ["/" + path for path in self.attachments(server)], sorted(guest.search("Secret")))

    def test_changes_of_accounts(self):
        server = self.start_pictures()
        admin, member = self.pictures(server, "admin"), self.pictures(server)
        board = self.create(admin)
        self.write(member, "b" + board, "text", "pictures=" + self.attach(server, member))
        topic = self.write(member, "b" + NEWS, "text", "pictures=" + self.attach(server, member))
        member.sync()
        self.assertEqual(0, admin.run("CREATEUSER", *user_fields("excluded", "secret"), "rights=read-boards=0").code)
        message = member.wait_for(361)
        self.assertEqual(([board, "Board"], None), (message.fields, message.attributes.get("public")))
        # Everybody can read the news in any case.
        self.assertEqual(["Attachments"], [path.split("/")[0] for path in self.attachments(server)])
        self.assertIn("/Attachments/", self.listed(member, "t" + topic)[0]["pictures"])
        self.assertEqual(0, admin.run("DELETEUSER", "excluded").code)
        self.assertEqual("1", member.wait_for(361).attributes["public"])

    def test_accounts_that_can_not_read_it(self):
        """A single one is enough, whatever its password and wherever this was set."""
        server = self.start_pictures(users=account_line(user_fields("open", group="group")), groups=account_line(group_fields("group")))
        admin = self.pictures(server, "admin")
        board = self.create(admin)
        self.assertEqual("1", self.boards(admin)[board]["public"])
        for command, public in ((("EDITBOARD", board, grants(("user", "open", 0, None, None))), None),
                                (("EDITBOARD", board, grants(("user", "open", None, None, None))), "1"),
                                (("EDITBOARD", board, grants(("group", "group", 0, None, None))), None),
                                (("EDITBOARD", board, grants(("user", "open", 1, None, None))), "1"),
                                (("EDITBOARD", board, "closed=1"), None),
                                (("EDITBOARD", board, "closed=0"), "1"),
                                (("EDITBOARD", board, grants(("user", "open", None, None, None))), None),
                                (("EDITUSER", *user_fields("open")), "1"),
                                (("EDITUSER", *user_fields("open"), "rights=read-boards=0"), None),
                                (("EDITUSER", *user_fields("open", "secret")), None),
                                (("EDITUSER", *user_fields("open"), "rights=read-boards="), "1")):
            with self.subTest(command):
                self.assertEqual(0, admin.run(*command).code)
                self.assertEqual(public, self.boards(admin)[board].get("public"))

    @unittest.skipUnless(hasattr(os, "wait4"), "only wait4() tells how much memory a program needed")
    def test_memory_with_many_accounts(self):
        """What each account can do is found out once for all boards, and without a copy of all sessions."""
        server = self.start_pictures(users="".join(account_line(user_fields("user%d" % number)) for number in range(500)))

        def peak():
            server.restart()
            for _ in range(20):
                self.login(server)
            self.reload(server)
            return server.stop_with_peak_memory()

        before = peak()
        server.start()
        admin = self.pictures(server, "admin")
        for number in range(40):
            self.create(admin, "Board %d" % number)
        self.assertLess(peak() - before, 100 << 20)

    def test_news(self):
        server = self.start_pictures()
        member, plain, narrow = self.pictures(server), self.plain(server), self.plain(server, "confined", "secret")
        entry = self.write(member, "b" + NEWS, "Look", "title=Holiday", "pictures=" + self.attach(server, member))
        path = "/" + self.attachments(server)[0]
        text = "Holiday\nLook\n[Picture] "
        self.assertEqual(text + path, plain.wait_for(322).fields[2])
        self.assertEqual(text + "Sunset.png", narrow.wait_for(322).fields[2])
        for connection, name in ((plain, path), (narrow, "Sunset.png")):
            items, _ = connection.request_list("NEWS", item=320, end=321)
            self.assertEqual([text + name], [item.fields[2] for item in items])
        self.assertIn(path, server.read("news"))
        # Whoever deletes the file deletes the picture.
        os.unlink(server.file(path[1:]))
        self.reload(server)
        wait_until(lambda: path not in server.read("news"))
        self.assertIn("[Picture] Sunset.png", server.read("news"))
        self.assertEqual(entry, self.listed(member, "b" + NEWS)[0]["id"])
        self.assertEqual(1, len(self.listed(member, "b" + NEWS)))


class AttachmentsTest(PicturesTestCase):
    def test_folder_is_there_from_the_start(self):
        """Nobody else can take its name before the first picture."""
        server = self.start_pictures({"attachments": "no"}, uploader=dict(password="secret", upload=1, upload_anywhere=1, create_folders=1))
        self.assertNotIn("Attachments", os.listdir(server.file()))
        self.reload(server, attachments="yes")
        wait_until(lambda: os.path.isdir(server.file("Attachments")))
        uploader = self.extended(server, "uploader", "secret")
        self.assertEqual([516], uploader.codes("PUT", "/Attachments/x", 1, "0" * 40))
        server = self.start_pictures()
        self.assertIn("Attachments", os.listdir(server.file()))
        server.stop()
        os.rename(server.file("Attachments"), server.file("Other"))
        os.mkdir(server.file("Attachments"))
        server.start()
        server.wait_log("was not created by this server")
        self.assertEqual([], os.listdir(server.file("Attachments")))

    def test_paths_that_lead_elsewhere(self):
        """The database can be from somebody else. Files that this server has not created are neither deleted nor replaced."""
        server = self.start_pictures()
        member = self.pictures(server)
        paths = ("Attachments/../../precious.txt", "Attachments/../readme.txt", "../precious.txt", "Attachments/\0/../../precious.txt")
        for _ in paths:
            self.show(member, self.attach(server, member))
        member.sync()
        server.stop()
        server.write("precious.txt", "precious")
        numbers = [number for number, in self.query(server, "SELECT number FROM pictures ORDER BY number")]
        self.assertEqual(len(paths), len(numbers))
        for number, path in zip(numbers, paths):
            self.query(server, "UPDATE pictures SET file = ?, deleted = 1 WHERE number = ?", path, number)
        server.start()
        self.reload(server)
        wait_until(lambda: not self.query(server, "SELECT number FROM pictures WHERE stored"), message="the pictures are still there")
        self.assertEqual("precious", server.read("precious.txt"))
        self.assertTrue(os.path.exists(server.file("readme.txt")))

    def test_names(self):
        server = self.start_pictures()
        member = self.pictures(server)
        for name, expected in (("a/b:c.png", "a_b_c.png"), (".hidden", "_hidden.png"), ("Photo.PNG", "Photo.png"), ("x.jpg", "x.jpg.png"),
                               (".png", "Picture.png"), ("..", "_..png"), ("ü" * 100, "ü" * 55 + ".png"), ("a.exe", "a.exe.png")):
            with self.subTest(name):
                number = self.attach(server, member, name=name)
                self.show(member, number)
                picture = self.parse(member.wait_for(300).attributes["pictures"])[0]
                self.assertEqual((name, "%s-%s" % (number, expected)), (picture["name"], picture["path"].split("/")[-1]))
                self.assertTrue(os.path.exists(server.file(picture["path"][1:])))

    def test_reserved_folder(self):
        server = self.start_pictures()
        member, admin = self.pictures(server), self.pictures(server, "admin")
        self.show(member, self.attach(server, member))
        path = "/" + self.attachments(server)[0]
        month = os.path.dirname(path)
        os.symlink(server.file("Attachments"), server.file("link"))
        insensitive = os.path.exists(server.file("attachments"))
        places = [path, month, "/Attachments", "/link" + path[len("/Attachments"):]] + ["/attachments"] * insensitive
        for place in places:
            for command in (("TYPE", place, 1), ("COMMENT", place, "x"), ("MOVE", place, "/elsewhere"), ("MOVE", "/readme.txt", place + "/x")):
                self.assertEqual(516, admin.run(*command).code, command)
        for command in (("PUT", month + "/x", 5, client.file_checksum(b"12345")), ("PUT", "/link/x", 5, client.file_checksum(b"12345")),
                        ("FOLDER", "/Attachments/x"), ("FOLDER", "/link/x/y"), ("DELETE", "/Attachments")):
            self.assertEqual(516, admin.run(*command).code, command)
        # The link itself is nothing special.
        self.assertEqual(0, admin.run("MOVE", "/link", "/link2").code)
        self.assertEqual(0, admin.run("DELETE", "/link2").code)
        self.assertEqual(1, len(self.attachments(server)))
        self.assertEqual(0, admin.run("FOLDER", "/Attachments 2").code)

    def test_deletion_by_users(self):
        server = self.start_pictures()
        member, admin = self.pictures(server), self.pictures(server, "admin")
        numbers = [self.attach(server, member) for _ in range(3)]
        for number in numbers:
            self.show(member, number)
        paths = ["/" + path for path in self.attachments(server)]
        self.assertEqual(0, admin.run("DELETE", paths[0]).code)
        self.fetch(server, member, numbers[0], code=540)
        self.wait_stored(server, *numbers[1:])
        picture = self.parse(self.entries(member)[0][0]["pictures"])[0]
        self.assertEqual((numbers[0], "Sunset.png", ""), (picture["id"], picture["name"], picture["path"]))
        self.assertEqual(0, admin.run("DELETE", os.path.dirname(paths[1])).code)
        self.wait_stored(server)
        self.assertEqual(3, len(self.entries(member)[0]))
        # An entry that is changed forgets them.
        self.assertEqual(0, member.run("EDIT", self.entries(member)[0][0]["id"], "x").code)
        self.assertNotIn("pictures", self.entries(member)[0][0])
        self.show(member, self.attach(server, member))
        self.assertEqual(1, len(self.attachments(server)))

    def test_new_files(self):
        """Attachments are not among them, wherever the folder is and whoever asks."""
        server = self.start_pictures(config={"index": "files.index"})
        server.wait_log("Indexed", timeout=120)
        since = "1970-01-02T00:00:00+00:00"
        admin, member, confined = (self.pictures(server, name) for name in ("admin", "member", "confined"))
        self.show(member, self.attach(server, member))
        self.wait_attachments(server, 1)
        admin.upload("/folder/new", b"new")
        os.symlink(server.file("Attachments"), server.file("folder", "link"))

        def new(connection):
            result = connection.run("NEWFILES", since)
            self.assertEqual((0, {"more": "0"}), result[:2])
            return [message.fields[0] for message in result.messages if message.code == 420]

        for _ in range(2):
            self.assertEqual([["/folder/new"], ["/folder/new"], ["/new"]], [new(connection) for connection in (admin, member, confined)])
            count = server.log().count("Indexed")
            server.send_signal(signal.SIGUSR2)
            server.wait_log("Indexed", count + 1, timeout=120)
        self.assertEqual(self.attachments(server), sorted(path.lstrip("/") for path in member.search("Sunset") if "/link/" not in path))

    def test_folder_of_somebody_else(self):
        server = self.start_pictures()
        server.stop()
        shutil.rmtree(server.file("Attachments"))
        server.write("files/Attachments/1-mine.png", "mine")
        server.start()
        member, plain = self.pictures(server), self.plain(server)
        number = self.attach(server, member)
        self.show(member, number)
        self.assertEqual("", self.parse(member.wait_for(300).attributes["pictures"])[0]["path"])
        self.assertEqual(["Look", "[Picture] Sunset.png"], [plain.wait_for(300).fields[2] for _ in range(2)])
        self.assertEqual(PNG, self.fetch(server, member, number))
        server.wait_log("was not created by this server")
        self.reload(server, attachments_folder="Shared Pictures")
        self.show(member, self.attach(server, member))
        self.assertEqual(1, len(self.attachments(server, "Shared Pictures")))
        server.restart()
        self.assertEqual(["Attachments/1-mine.png"], self.attachments(server))

    def test_setting(self):
        server = self.start_pictures()
        member, plain = self.pictures(server), self.plain(server)
        number = self.attach(server, member)
        self.show(member, number)
        self.write(member, "b" + NEWS, "text", "pictures=" + self.attach(server, member))
        self.wait_attachments(server, 2)
        plain.sync()
        self.reload(server, attachments="no")
        self.wait_attachments(server, 0)
        self.assertEqual("", self.parse(self.entries(member)[0][0]["pictures"])[0]["path"])
        self.assertEqual(PNG, self.fetch(server, member, number))
        wait_until(lambda: "[Picture] Sunset.png" in server.read("news"))
        self.show(member, self.attach(server, member))
        self.assertEqual(["Look", "[Picture] Sunset.png"], [plain.wait_for(300).fields[2] for _ in range(2)])
        self.assertEqual([], self.attachments(server))
        # Only new pictures get a file again.
        self.reload(server, attachments="yes")
        self.show(member, self.attach(server, member))
        self.assertEqual(1, len(self.attachments(server)))
        self.assertEqual(["", "", "/" + self.attachments(server)[0]],
                         [self.parse(entry["pictures"])[0]["path"] for entry in self.entries(member)[0]])

    def test_setting_changed_by_a_client(self):
        """The files go at once here as well."""
        server = self.start_pictures()
        member, admin = self.pictures(server), self.extended(server, "admin", "secret")
        self.show(member, self.attach(server, member))
        self.wait_attachments(server, 1)
        self.assertEqual(0, admin.run("SETSETTINGS", "attachments=0").code)
        self.wait_attachments(server, 0)


class StorageTest(PicturesTestCase):
    def test_large_space(self):
        server = self.start_pictures({"picture space": 5000000000000, "history size": 5000000000000})
        self.attach(server, self.pictures(server))
    def test_folder(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        self.assertTrue(system.is_private(server.path("pictures")))
        self.assertTrue(system.is_private(server.path("pictures", number + ".new")))
        self.show(member, number)
        self.assertEqual([number], [name for name in os.listdir(server.path("pictures")) if name != MARK])
        self.assertNotIn("pictures", " ".join(member.list("/")[0]))

    def test_oldest_go_first(self):
        server = self.start_pictures({"picture space": 100000})
        member, other = self.pictures(server), self.pictures(server, "other")
        numbers = []
        for connection, size in ((other, 20000), (member, 30000), (member, 30000)):
            numbers.append(self.attach(server, connection, png(size)))
            self.show(connection, numbers[-1])
        # More than a half belongs to one member, so its own ones go.
        numbers.append(self.attach(server, member, png(30000)))
        self.show(member, numbers[-1])
        self.wait_stored(server, numbers[0], *numbers[2:])
        self.fetch(server, other, numbers[1], code=540)
        self.assertEqual(4, len(self.entries(member)[0]))
        self.assertEqual("", self.parse(self.entries(member)[0][1]["pictures"])[0]["path"])
        self.wait_attachments(server, 3)
        self.assertEqual(542, member.run("ATTACH", "a.png", 100001).code)
        # Without a limit, everything stays.
        self.reload(server, picture_space=0)
        numbers.append(self.attach(server, member, png(90000)))
        self.show(member, numbers[-1])
        server.restart()
        self.assertEqual(4, len(self.stored(server)))
        self.reload(server, picture_space=60000)
        self.wait_stored(server, numbers[0])

    def test_private_pictures_count_for_their_sender(self):
        server = self.start_pictures({"picture space": 100000})
        member, other = self.pictures(server), self.pictures(server, "other")
        public = self.attach(server, other, png(30000))
        self.show(other, public)
        self.wait_stored(server, public)
        numbers = []
        for _ in range(3):
            numbers.append(self.attach(server, member, png(30000)))
            self.assertEqual(0, member.run("MSG", member.uid, "x", "pictures=" + numbers[-1]).code)
        self.wait_stored(server, public, *numbers[1:])
        self.fetch(server, member, numbers[0], code=540)
        self.fetch(server, member, numbers[1])

    def test_files_without_a_picture(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        self.show(member, number)
        self.wait_attachments(server, 1)
        # As if the volume had been missing while the picture was deleted.
        server.write("files/Attachments/2020-01/99999-x.png", "x")
        server.write("files/Attachments/2020-01/%s-notes.txt" % number, "x" * len(PNG))
        self.reload(server, picture_space=0)
        self.wait_attachments(server, 1)
        self.assertEqual([number + "-notes.txt", "99999-x.png"], self.kept(server))

    def test_unused_pictures_have_half_of_the_space(self):
        server = self.start_pictures({"picture space": 100000}, third=dict(password="secret"))
        member, other = self.pictures(server), self.pictures(server, "other")
        number = self.attach(server, member, png(40000))
        self.assertEqual(541, self.pictures(server).run("ATTACH", "a.png", 1000).code, "of the same account")
        self.begin(other, 5000)
        self.assertEqual(541, other.run("ATTACH", "a.png", 6000).code, "all together")
        self.assertEqual(541, self.pictures(server, "third").run("ATTACH", "a.png", 60000).code)
        self.show(member, number)
        self.assertEqual(541, other.run("ATTACH", "a.png", 8000).code, "more than its share")
        self.begin(other, 7000)

    def test_restart(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number, unused = self.attach(server, member), self.attach(server, member)
        self.show(member, number)
        for name in ("pictures/99998.new", "files/Attachments/2020-01/99998-x.png", "files/Attachments/2020-01/mine.txt"):
            server.write(name, "x")
        self.assertEqual([number, unused, "99998"], self.stored(server))
        self.assertTrue(os.path.exists(server.path("pictures", unused + ".new")), "nobody has used it")
        server.restart()
        self.assertEqual([number], self.stored(server))
        self.assertFalse(os.path.exists(server.path("pictures.old")))
        self.assertEqual(["Attachments/2020-01/mine.txt", "Attachments/%s/%s-Sunset.png" % (time.strftime("%Y-%m"), number)],
                         self.attachments(server))
        self.assertEqual(PNG, self.fetch(server, self.pictures(server), number))

    def test_folder_among_the_files(self):
        for folder in ("files", "files/pictures"):
            server = self.start_pictures({"picture folder": folder})
            self.assertNotIn("pictures", self.pictures(server).extension)
            server.wait_log("is among the files that users can see")
            self.assertFalse({"pictures", ".wired-pictures"} & set(os.listdir(server.path("files"))))

    def test_missing_files(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        self.show(member, number)
        os.truncate(server.path("pictures", number), 10)
        self.fetch(server, member, number, code=540)
        os.unlink(server.path("pictures", number))
        self.fetch(server, member, number, code=540)
        self.assertEqual(1, len(self.entries(member)[0]))

    def test_folder_of_another_database(self):
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        self.show(member, number)
        server.stop()
        system.move_database(server.path("database"), server.path("moved"))
        server.start()
        member = self.pictures(server)
        self.assertNotIn("pictures", member.extension)
        self.assertEqual([number], self.stored(server))
        self.assertEqual(1, len(self.attachments(server)))
        server.wait_log("does not belong to this database")
        os.rename(server.path("pictures"), server.path("old pictures"))
        self.assertIn("pictures", self.pictures(server).extension)

    def test_without_the_database(self):
        server = self.start_pictures()
        member, plain = self.pictures(server), self.plain(server)
        number, second = self.attach(server, member), self.attach(server, member)
        self.show(member, number)
        system.move_database(server.path("database"), server.path("moved"))
        os.mkdir(server.path("database"))
        self.assertEqual(500, member.run("ATTACH", "a.png", 100).code)
        self.assertNotIn("pictures", self.pictures(server).extension)
        # It is said without a number, and those who have received it can see it for a while.
        self.assertIsNone(self.show(member, second))
        self.assertEqual(PNG, self.fetch(server, member, second))
        self.assertEqual(4, len([plain.wait_for(300) for _ in range(4)]))
        self.assertEqual([number, second], self.stored(server))

    def test_kill(self):
        """After a crash, each entry has its pictures, and there is nothing else."""
        server = self.start_pictures()
        for round_ in range(3):
            sessions = [self.pictures(server) for _ in range(2)]

            def send(session):
                try:
                    while True:
                        number = self.attach(server, session)
                        entry = self.show(session, number)
                        if int(number) % 3 == 0:
                            session.run("DELETEENTRY", entry)
                except (OSError, client.ProtocolError, AssertionError):
                    pass

            with concurrent.futures.ThreadPoolExecutor() as executor:
                futures = [executor.submit(send, session) for session in sessions]
                time.sleep(0.5 + round_ * 0.1)
                server.stop(signal.SIGKILL)
                for future in futures:
                    future.result()
            server.start()
            rows = self.query(server, "SELECT number, file FROM pictures ORDER BY number")
            self.assertEqual([str(row[0]) for row in rows], self.stored(server))
            self.assertEqual(sorted(row[1] for row in rows if row[1]), self.attachments(server))
            self.assertTrue(all(os.path.getsize(server.path("pictures", number)) == len(PNG) for number in self.stored(server)))


class OtherDatabaseTest(PicturesTestCase, MaintenanceTestCase):
    def test_older_database(self):
        """No picture is lost if an older copy of the database is used for a while."""
        server = self.start_pictures()
        member, admin = self.pictures(server), self.extended(server, "admin", "secret")
        first, deleted = self.attach(server, member), self.attach(server, member)
        self.show(member, first)
        entry = self.show(member, deleted)
        self.command(server, "backup-database", "copy")
        later = self.attach(server, member, png(5000), "Later.png")
        self.show(member, later)
        self.assertEqual(0, admin.run("DELETEENTRY", entry).code)
        self.wait_stored(server, first, later)
        self.wait_attachments(server, 2)
        server.stop()
        self.assertIn("pictures.old", self.command(server, "restore-database", "copy"))
        server.start()
        server.wait_log("Moved 1 pictures that the database doesn't know")
        self.assertEqual(([first], [later]), (self.stored(server), self.kept(server)))
        self.assertTrue(system.is_private(server.path("pictures.old")))
        self.assertEqual(1, len(self.attachments(server)))
        member = self.pictures(server)
        self.assertEqual(PNG, self.fetch(server, member, first))
        interim = self.attach(server, member, png(5000), "Interim.png")
        self.assertGreater(int(interim), int(later), "a number of the other database")
        self.show(member, interim)
        server.stop()
        os.rename(server.path("database.old"), server.path("newer"))
        self.command(server, "restore-database", "newer")
        server.start()
        server.wait_log("Got 1 pictures that the database knows back")
        self.assertEqual(([first, later], [interim]), (self.stored(server), self.kept(server)))
        member = self.pictures(server)
        self.assertEqual((PNG, png(5000)), (self.fetch(server, member, first), self.fetch(server, member, later)))
        self.assertEqual([later + "-Later.png", first + "-Sunset.png"], [os.path.basename(path) for path in reversed(self.attachments(server))])
        server.restart()
        self.assertEqual([interim], self.kept(server))
        server.wait_log("has 1 files that the database doesn't know")

    def start_with_a_picture_to_take_back(self):
        """A stopped server whose database knows a public picture that is in the other folder, without its public file."""
        server = self.start_pictures()
        member = self.pictures(server)
        self.command(server, "backup-database", "copy")
        number = self.attach(server, member)
        self.show(member, number)
        self.wait_stored(server, number)
        path, = self.attachments(server)
        server.stop()
        self.command(server, "restore-database", "copy")
        server.start()
        server.wait_log("Moved 1 pictures that the database doesn't know")
        self.assertEqual(([], [number], []), (self.stored(server), self.kept(server), self.attachments(server)))
        server.stop()
        os.rename(server.path("database.old"), server.path("newer"))
        self.command(server, "restore-database", "newer")
        return server, number, path

    def check_taken_back(self, server, number, path, kept=()):
        self.assertEqual(([number], list(kept), [path]), (self.stored(server), self.kept(server), self.attachments(server)))
        with open(server.file(path), "rb") as file:
            self.assertEqual(PNG, file.read())
        member = self.pictures(server)
        self.assertEqual(PNG, self.fetch(server, member, number))
        self.assertEqual("/" + path, self.parse(self.entries(member)[0][-1]["pictures"])[0]["path"])

    def test_public_file_can_not_be_created(self):
        """The picture waits, and is not taken for one whose file somebody has deleted."""
        if system.user_id() == 0:
            self.skipTest("root can write everywhere")
        server, number, path = self.start_with_a_picture_to_take_back()
        folder = os.path.dirname(server.file(path))
        # The server would remove a month that is empty.
        os.makedirs(os.path.join(folder, "other"))
        system.chmod(folder, 0o500)
        self.addCleanup(lambda: os.path.isdir(folder) and system.chmod(folder, 0o700))
        server.start()
        server.wait_log("Picture %s stays in" % number)
        for _ in range(2):
            self.reload(server)
            self.fetch(server, self.pictures(server), number, code=540)
            self.assertEqual(([], [number]), (self.stored(server), self.kept(server)))
        server.stop()
        system.chmod(folder, 0o700)
        server.start()
        server.wait_log("Got 1 pictures that the database knows back")
        self.check_taken_back(server, number, path)

    def test_interrupted_with_the_public_file(self):
        """The server was stopped before the picture had its place again, but its public file is there."""
        for data, kept in ((PNG, False), (PNG[:40], True), (b"x" * len(PNG), True)):
            with self.subTest(length=len(data)):
                server, number, path = self.start_with_a_picture_to_take_back()
                os.makedirs(os.path.dirname(server.file(path)), exist_ok=True)
                with open(server.file(path), "wb") as file:
                    file.write(data)
                server.start()
                server.wait_log("Got 1 pictures that the database knows back")
                self.check_taken_back(server, number, path, [os.path.basename(path)] if kept else [])
                server.restart()
                self.check_taken_back(server, number, path, [os.path.basename(path)] if kept else [])

    def test_older_files(self):
        """Pictures stay if their public files are missing when the server starts."""
        server = self.start_pictures()
        member = self.pictures(server)
        number, second = self.attach(server, member), self.attach(server, member)
        self.show(member, number, second)
        shutil.rmtree(server.file("Attachments", time.strftime("%Y-%m")))
        server.restart()
        member = self.pictures(server)
        self.assertEqual([PNG, PNG], [self.fetch(server, member, one) for one in (number, second)])
        self.assertEqual(["", ""], [picture["path"] for picture in self.parse(self.entries(member)[0][-1]["pictures"])])

    def test_older_files_without_the_database(self):
        """Nobody has deleted what was missing before the server could look for it."""
        server = self.start_pictures()
        member = self.pictures(server)
        numbers = [self.attach(server, member) for _ in range(2)]
        entries = [self.show(member, number) for number in numbers]
        server.stop()
        shutil.rmtree(server.file("Attachments", time.strftime("%Y-%m")))
        system.move_database(server.path("database"), server.path("moved"))
        os.mkdir(server.path("database"))
        server.start()
        os.rmdir(server.path("database"))
        os.rename(server.path("moved"), server.path("database"))
        # The server only tries it again after a while.
        wait_until(lambda: "pictures" in self.pictures(server).extension)
        member = self.pictures(server)
        self.assertEqual(0, member.run("EDIT", entries[0], "Changed").code)
        self.assertEqual([PNG, PNG], [self.fetch(server, member, number) for number in numbers])
        server.wait_log("but no user has deleted it", 2)
        self.check_without_files(server, numbers)

    def test_files_that_are_away(self):
        """The volume of the files is missing at the start, and has older ones later."""
        server = self.start_pictures()
        member = self.pictures(server)
        number = self.attach(server, member)
        entry = self.show(member, number)
        server.stop()
        shutil.rmtree(server.file("Attachments", time.strftime("%Y-%m")))
        os.rename(server.file(), server.path("volume"))
        server.start()
        member = self.pictures(server)
        os.rename(server.path("volume"), server.file())
        self.assertEqual(0, member.run("EDIT", entry, "Changed").code)
        self.assertEqual(PNG, self.fetch(server, member, number))
        self.reload(server)
        server.wait_log("but no user has deleted it")
        self.check_without_files(server, [number])

    def test_folder_that_was_removed(self):
        """The server creates a new one while it runs, in which the files of the older pictures are missing."""
        for sends in (True, False):
            with self.subTest(sends=sends):
                server = self.start_pictures()
                member = self.pictures(server)
                number = self.attach(server, member)
                entry = self.show(member, number)
                shutil.rmtree(server.file("Attachments"))
                if sends:
                    self.show(member, self.attach(server, member))
                    self.assertEqual(1, len(self.attachments(server)))
                    self.assertEqual(0, member.run("EDIT", entry, "Changed").code)
                    self.assertEqual(PNG, self.fetch(server, member, number))
                self.reload(server)
                wait_until(lambda: self.parse(self.entries(member)[0][0]["pictures"])[0]["path"] == "")
                self.assertEqual(PNG, self.fetch(server, member, number))
                # From now on, a missing file is one that somebody has deleted.
                last = self.attach(server, member)
                self.show(member, last)
                os.unlink(server.file("Attachments", time.strftime("%Y-%m"), last + "-Sunset.png"))
                self.fetch(server, member, last, code=540)
                self.assertEqual(PNG, self.fetch(server, member, number))

    def check_without_files(self, server, numbers):
        member = self.pictures(server)
        self.assertEqual(numbers, self.stored(server))
        self.assertEqual([PNG] * len(numbers), [self.fetch(server, member, number) for number in numbers])
        self.assertEqual([""] * len(numbers), [self.parse(entry["pictures"])[0]["path"] for entry in self.entries(member)[0]])

    def test_deletion_before_the_end(self):
        """What a user has deleted is not taken for what was missing at the start."""
        server = self.start_pictures()
        member, admin = self.pictures(server), self.extended(server, "admin", "secret")
        number = self.attach(server, member)
        self.show(member, number)
        admin.send("DELETE", "/" + self.attachments(server)[0])
        admin.sync()
        server.stop(signal.SIGKILL)
        server.start()
        self.assertEqual([], self.stored(server))
        self.fetch(server, self.pictures(server), number, code=540)

    def test_deletion_while_it_waits(self):
        """A deleted picture is gone even if it was still in the other folder, but nothing else there is."""
        if system.user_id() == 0:
            self.skipTest("root can write everywhere")
        for surplus in (b"", b"x"):
            with self.subTest(surplus=surplus):
                server, number, path = self.start_with_a_picture_to_take_back()
                folder = os.path.dirname(server.file(path))
                os.makedirs(os.path.join(folder, "other"))
                system.chmod(folder, 0o500)
                self.addCleanup(lambda folder=folder: os.path.isdir(folder) and system.chmod(folder, 0o700))
                unknown = str(int(number) + 1)
                shutil.copy(server.path("pictures.old", number), server.path("pictures.old", unknown))
                server.start()
                server.wait_log("Picture %s stays in" % number)
                with open(server.path("pictures.old", number), "ab") as file:
                    file.write(surplus)
                admin = self.extended(server, "admin", "secret")
                entry = self.entries(admin)[0][-1]["id"]
                self.assertEqual(0, admin.run("DELETEENTRY", entry).code)
                # With another size it is a picture of another database.
                expected = [number, unknown] if surplus else [unknown]
                wait_until(lambda: self.kept(server) == expected, message="the picture is still there")
                server.restart()
                self.assertEqual(([], expected), (self.stored(server), self.kept(server)))

    def test_waiting_file_that_can_not_be_deleted(self):
        server, number, path = self.start_with_a_picture_to_take_back()
        folder = os.path.dirname(server.file(path))
        os.makedirs(os.path.join(folder, "other"))
        system.chmod(folder, 0o500)
        try:
            server.start()
            server.wait_log("Picture %s stays in" % number)
        finally:
            system.chmod(folder, 0o700)
        entry = self.entries(self.pictures(server))[0][-1]["id"]
        self.check_deletion_that_fails(server, server.path("pictures.old"), number, entry, ([], [number], []))

    def test_old_folder_of_somebody_else(self):
        server = self.start_pictures()
        server.stop()
        server.write("pictures.old/mine", "x")
        server.write("pictures/99999", "x")
        server.start()
        server.wait_log("is not the folder of this server")
        self.assertEqual((["99999"], ["mine"]), (self.stored(server), self.kept(server)))
        self.assertGreater(int(self.attach(server, self.pictures(server))), 99999)


class DiskTest(PicturesTestCase):
    def start_with_a_picture(self):
        server = self.start_pictures()
        os.mkdir(server.path("pictures.old"))
        member = self.pictures(server)
        number = self.attach(server, member)
        return server, number, self.show(member, number)

    def test_file_that_can_not_be_deleted(self):
        server, number, entry = self.start_with_a_picture()
        self.check_deletion_that_fails(server, server.path("pictures"), number, entry, ([number], [], []))

    def test_public_file_that_can_not_be_deleted(self):
        server, number, entry = self.start_with_a_picture()
        path, = self.attachments(server)
        self.check_deletion_that_fails(server, os.path.dirname(server.file(path)), number, entry, ([], [], [path]))

    def test_missing_folder(self):
        """A file that is on a missing volume is not gone."""
        server, number, entry = self.start_with_a_picture()
        os.rename(server.path("pictures"), server.path("away"))
        self.assertEqual(0, self.pictures(server).run("DELETEENTRY", entry).code)
        for _ in range(3):
            self.reload(server)
            time.sleep(0.2)
        self.assertEqual([(int(number),)], self.query(server, "SELECT number FROM pictures WHERE stored"))
        os.rename(server.path("away"), server.path("pictures"))
        self.reload(server)
        self.wait_stored(server)

    @unittest.skipUnless(hasattr(os, "chflags"), "files can't be locked here")
    def test_locked_file_makes_no_room(self):
        """It does not cost others their place, and does not keep them from being deleted."""
        server = self.start_pictures({"picture space": 100000})
        member = self.pictures(server)
        numbers = []
        for index in range(4):
            numbers.append(self.attach(server, member, png(40000)))
            self.show(member, numbers[-1])
            if index == 0:
                path = server.path("pictures", numbers[0])
                self.wait_stored(server, numbers[0])
                os.chflags(path, stat.UF_IMMUTABLE)
                self.addCleanup(lambda: os.path.exists(path) and os.chflags(path, 0))
        self.wait_stored(server, numbers[0], *numbers[2:])
        self.assertEqual(1, server.log().count("Could not delete"))
        os.chflags(path, 0)
        self.reload(server)
        self.wait_stored(server, *numbers[2:])

    def volume(self):
        """A folder on another volume, with room for about a megabyte."""
        if sys.platform != "darwin":
            if not os.path.isdir("/dev/shm") or os.stat("/dev/shm").st_dev == os.stat(tempfile.gettempdir()).st_dev:
                self.skipTest("there is no other volume")
            folder = tempfile.mkdtemp(dir="/dev/shm")
            self.addCleanup(shutil.rmtree, folder)
            return folder
        folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, folder)
        image, mount = os.path.join(folder, "volume.dmg"), os.path.join(folder, "volume")
        os.mkdir(mount)
        for command in (("create", "-size", "2m", "-fs", "HFS+", "-volname", "Wired Test", image),
                        ("attach", image, "-nobrowse", "-mountpoint", mount)):
            subprocess.run(("hdiutil", *command), check=True, capture_output=True)
        self.addCleanup(subprocess.run, ("hdiutil", "detach", "-force", mount), check=True, capture_output=True)
        return mount

    def test_unknown_file_on_another_volume(self):
        """It is copied completely before it is deleted, or stays. A crash in between leaves nothing for ever."""
        folder = self.volume()
        server = self.start_pictures()
        member = self.pictures(server)
        self.show(member, self.attach(server, member))
        month = os.path.dirname(server.file(self.attachments(server)[0]))
        contents = {"900-small.png": png(300000), "901-large.png": png(5000000)}
        for name, data in contents.items():
            with open(os.path.join(month, name), "wb") as file:
                file.write(data)
        server.stop()
        server.settings["picture folder"] = os.path.join(folder, "pictures")
        server.write_config()
        server.start()
        old = os.path.join(folder, "pictures.old")
        with open(os.path.join(old, "900-small.png"), "rb") as file:
            self.assertEqual(contents["900-small.png"], file.read())
        self.assertFalse(os.path.exists(os.path.join(month, "900-small.png")))
        if sys.platform == "darwin":
            server.wait_log("901-large.png to ")
            self.assertEqual(5000000, os.path.getsize(os.path.join(month, "901-large.png")))
            self.assertFalse(os.path.exists(os.path.join(old, "901-large.png")))
        server.stop()
        for path in (os.path.join(month, "902-copied.png"), os.path.join(old, "902-copied.png"), os.path.join(month, "903-half.png")):
            with open(path, "wb") as file:
                file.write(PNG)
        with open(os.path.join(old, ".903-half.png"), "wb") as file:
            file.write(PNG[:50])
        server.start()
        for name in ("902-copied.png", "903-half.png"):
            self.assertFalse(os.path.exists(os.path.join(month, name)))
            with open(os.path.join(old, name), "rb") as file:
                self.assertEqual(PNG, file.read())
        self.assertFalse(os.path.exists(os.path.join(old, ".903-half.png")))
        server.stop()


class RacesTest(PicturesTestCase):
    def test_sending_and_leaving(self):
        """Sessions end while their pictures are transferred, checked and used."""
        server = self.start_pictures()

        def run(index):
            for round_ in range(4):
                session = self.pictures(server, ("member", "other")[index % 2])
                number, key = self.begin(session, len(PNG))
                transfer = self.transfer(server, key)
                transfer.write(PNG[:60 if round_ % 2 else len(PNG)])
                if round_ % 4 == 0:
                    session.send_tagged("SAY", 1, "x", "pictures=" + number)
                session.reset()
                transfer.close()

        with concurrent.futures.ThreadPoolExecutor() as executor:
            list(executor.map(run, range(4)))
        wait_until(lambda: len(self.stored(server)) == self.query(server, "SELECT COUNT(*) FROM pictures")[0][0])
        self.assert_alive(server)

    def test_writing_while_the_board_is_closed(self):
        """There is never a file of a picture on a board that is not public, and no picture is lost with its file."""
        server = self.start_pictures()
        admin, member = self.pictures(server, "admin"), self.pictures(server)
        board = self.create(admin, "Board", grants(("user", "member", 1, 1, 1)))
        numbers = [self.attach(server, member) for _ in range(8)]

        def write():
            entries = [self.write(member, "b" + board, "x", "pictures=" + number) for number in numbers]
            for entry in entries * 3:
                self.assertEqual(0, member.run("EDIT", entry, "").code)

        with concurrent.futures.ThreadPoolExecutor() as executor:
            future = executor.submit(write)
            for index in range(20):
                self.assertEqual(0, admin.run("EDITBOARD", board, "closed=%d" % (1 - index % 2)).code)
                if index % 2 == 0:
                    self.assertEqual([], self.query(server, "SELECT number FROM pictures WHERE file IS NOT NULL"))
            future.result()
        self.assertEqual(0, admin.run("EDITBOARD", board, "closed=1").code)
        self.assertEqual([], self.attachments(server))
        self.assertEqual(sorted(numbers, key=int), self.stored(server))
        self.assertEqual([(8,)], self.query(server, "SELECT COUNT(*) FROM pictures WHERE NOT deleted"))

    def test_fetching_while_entries_are_deleted(self):
        server = self.start_pictures()
        member, other = self.pictures(server), self.pictures(server, "other")
        pairs = []
        for _ in range(8):
            number = self.attach(server, member, png(200000))
            pairs.append((number, self.show(member, number)))

        def fetch():
            for number, _ in pairs:
                for message in other.run("PICTURE", number).messages:
                    if message.code == 403:
                        with self.transfer(server, message.fields[1]) as transfer:
                            self.assertIn(len(transfer.read_all()), (0, 200000))

        with concurrent.futures.ThreadPoolExecutor() as executor:
            future = executor.submit(fetch)
            for _, entry in reversed(pairs):
                self.assertEqual(0, member.run("DELETEENTRY", entry).code)
            future.result()
        self.wait_stored(server)
        self.assert_alive(server)
