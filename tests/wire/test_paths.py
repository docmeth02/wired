"""Which files a command means: wildcards, quotes, completion, depth and the working directory."""

import os
import threading
import time

import client
import harness
from test_hostile import DATE, HostileTestCase
from wiretest import WireTestCase


class WildcardTest(WireTestCase):
    def start(self, *names):
        server, wire = self.start_connected(files={"files/names/" + name: name for name in names})
        wire.command("/cd names")
        return server, wire

    def names(self, server):
        return sorted(os.listdir(server.file("names")))

    def remove(self, wire, argument):
        wire.command("/rm " + argument)
        # the reply comes after the files are gone
        wire.command("/ping")
        wire.expect("Ping reply")

    def test_exact_name_takes_precedence(self):
        server, wire = self.start("song1.mp3", "song[1].mp3")
        self.remove(wire, "song[1].mp3")
        self.assertEqual(["song1.mp3"], self.names(server))
        # Now it is a pattern.
        self.remove(wire, "song[1].mp3")
        self.assertEqual([], self.names(server))

    def test_exact_name_of_a_folder(self):
        server, wire = self.start("disc1/a", "disc[1]/a", "disc[1]/b")
        self.remove(wire, "disc[1]/*")
        self.assertEqual([], os.listdir(server.file("names", "disc[1]")))
        self.assertEqual(["a"], os.listdir(server.file("names", "disc1")))

    def test_quoted_wildcards_are_literal(self):
        for argument in ('"song[1].mp3"', "'song[1].mp3'", "song\\[1].mp3", 'song"["1].mp3', "'song'\\[1].mp3",
                         '"song*"', "song\\*", "'song?.mp3'", "/names/song\\?.mp3"):
            with self.subTest(argument=argument):
                server, wire = self.start("song1.mp3", "song2.mp3")
                self.remove(wire, argument)
                self.assertIn("File or directory not found", wire.output)
                self.assertEqual(["song1.mp3", "song2.mp3"], self.names(server))
                wire.quit()

    def test_quoted_and_other_wildcards_together(self):
        server, wire = self.start("a*1", "a*2", "ab1", "a\\1")
        self.remove(wire, "a\\**")
        self.assertEqual(["a\\1", "ab1"], self.names(server))
        self.remove(wire, "a\\\\*")
        self.assertEqual(["ab1"], self.names(server))

    def test_patterns(self):
        server, wire = self.start("a1", "a2", "b1", ".hidden", "x/one.txt", "y/one.txt", "y/two.txt")
        self.remove(wire, "a? */one.*")
        self.assertEqual([".hidden", "b1", "x", "y"], self.names(server))
        self.assertEqual(["two.txt"], os.listdir(server.file("names", "y")))
        self.remove(wire, "[!b]*")
        self.assertEqual([".hidden", "b1"], self.names(server))

    def test_other_commands(self):
        server, wire = self.start("n1", "n[1]", "folder1/y", "folder[1]/x")
        wire.command("/stat n[1]")
        wire.expect("Path:      /names/n[1]")
        wire.command("/comment n[1] 'a [comment]'")
        wire.command('/stat "n[1]"')
        wire.expect("Comment:   a [comment]")
        wire.command("/type folder[1] uploads")
        wire.command("/stat folder1")
        wire.expect("Kind:      Folder")
        wire.command("/stat folder[1]")
        wire.expect("Kind:      Uploads Folder")
        wire.transfer("/get n[1]", '"/names/n[1]" completed')
        self.assertEqual(["n[1]"], os.listdir(self.path("Downloads")))
        wire.command("/mv n[1] folder1/y folder[1]")
        harness.wait_until(lambda: {"n[1]", "x", "y"} <= set(os.listdir(server.file("names", "folder[1]"))))
        self.assertIn("n1", self.names(server))

    def test_completion(self):
        for start, name in (("song[", "song[1].mp3"), ('"song[', "song[1].mp3"), ("s\\*", "s*r.mp3"),
                            ('"q', 'q"uote.mp3'), ("'o", "o'k.mp3"), ('"i', "it's.mp3"), ("q", 'q"uote.mp3'), ("w", "what?.mp3"), ("'w", "what?.mp3")):
            with self.subTest(start=start):
                server, wire = self.start("song[1].mp3", "s*r.mp3", 'q"uote.mp3', "it's.mp3", "what?.mp3", "o'k.mp3",
                                          "song1.mp3", "star.mp3")
                wire.type("/rm " + start + "\t")
                wire.expect_screen(lambda lines: ".mp3" in lines[22])
                wire.type("\r")
                wire.command("/ping")
                wire.expect("Ping reply")
                names = self.names(server)
                self.assertNotIn(name, names)
                self.assertEqual(7, len(names), names)
                wire.quit()


class WildcardReplyTest(HostileTestCase):
    def test_nothing_is_deleted_without_a_listing(self):
        """The connection is too slow for the listing, or it is lost before the end."""
        def listing(arguments):
            server.send((410, "/song1.mp3", 0, 1, DATE, DATE))
            server.control.close()
            return []

        server, wire = self.start_connected(replies={"LIST": listing})
        wire.command("/rm song[1].mp3")
        wire.expect("Connection to 127.0.0.1 closed")
        wire.sync()
        self.assertEqual([], server.commands("DELETE"))

    def test_incomplete_listing_with_an_error(self):
        """An error after some entries, even if more follows, does not complete the listing."""
        for number, rest in enumerate(([], [(410, "/song[1].mp3", 0, 1, DATE, DATE), (411, "/", 0)])):
            for command in ("DELETE", "STAT"):
                with self.subTest(command=command, rest=rest):
                    server, wire = self.start_connected(replies={
                        "LIST": [(410, "/song1.mp3", 0, 1, DATE, DATE), (500, "Command failed")] + rest})
                    wire.command({"DELETE": "/rm", "STAT": "/get"}[command] + " song[1].mp3")
                    wire.expect("Command failed")
                    wire.expect("nothing done")
                    wire.type("/rm so\t\r")
                    self.assertEqual(["/so"], server.wait_command("DELETE"))
                    self.assertEqual(1, len(server.commands("DELETE")))
                    self.assertEqual([], server.commands("STAT"))
                    wire.quit()

    def test_error_of_another_request_does_not_end_the_wait(self):
        def stat(arguments):
            # wire waits for the listing by now
            time.sleep(1)
            return [(520, "File or directory not found")]

        server, wire = self.start_connected(replies={
            "STAT": stat, "LIST": [(410, "/song1.mp3", 0, 1, DATE, DATE), (411, "/", 0)]})
        wire.command("/get /missing")
        wire.command("/rm song[1].mp3")
        self.assertEqual(["/song1.mp3"], server.wait_command("DELETE"))
        self.assertIn("File or directory not found", wire.output)

    def test_no_transfers_remain_after_a_lost_connection(self):
        def listing(arguments):
            server.send((410, "/a.x", 0, 1, DATE, DATE))
            server.control.close()
            return []

        server, wire = self.start_connected(replies={"LIST": listing})
        wire.command("/get *.x")
        wire.expect("Connection to 127.0.0.1 closed")
        wire.sync()
        self.assertEqual("", wire.screen.lines()[1])


class ListingTest(HostileTestCase):
    def answered(self, wire):
        """Wait until the server has answered everything typed so far."""
        wire.command("/ping")
        wire.expect("Ping reply")

    def test_unrequested_entries(self):
        server, wire = self.start_connected()
        for number in range(3):
            server.send((410, "/unrequested", 0, 1, DATE, DATE))
            server.send((420, "/unrequested", 0, 1, DATE, DATE))
        server.send((411, "/", 0))
        server.send((421,))
        wire.command("/ls")
        self.answered(wire)
        self.assertNotIn("unrequested", wire.output)
        self.assertNotIn("Search results", wire.output)

    def test_endless_listing(self):
        def listing(arguments):
            entry = client.FS.join(map(client.encode, ("/" + "x" * 50000, 0, 1, DATE, DATE)))
            return [b"410 " + entry + client.EOT] * 6000

        server, wire = self.start_connected(replies={"LIST": listing})
        wire.command("/ls")
        wire.expect("The server sent a file listing that is too long", 300)
        wire.expect("Connection to 127.0.0.1 closed")

    def test_long_name_does_not_widen_the_other_lines(self):
        names = ["x" * 500000] + ["name%d" % number for number in range(200)]
        server, wire = self.start_connected(replies={
            "LIST": [(410, "/" + name, 0, 1, DATE, DATE) for name in names] + [(411, "/", 0)]})
        wire.command("/ls")
        self.answered(wire)
        self.assertIn("name199", wire.output)
        self.assertLess(len(wire.output), 5000000)

    def test_overlapping_listings(self):
        released = threading.Event()

        def listing(arguments):
            released.wait(10)
            name = arguments[0].strip("/")
            return [(410, "/%s/in-%s-%d" % (name, name, number), 0, 1, DATE, DATE) for number in range(3)] + \
                   [(411, "/" + name, 0)]

        server, wire = self.start_connected(replies={"LIST": listing, "SEARCH": [(420, "/found", 0, 1, DATE, DATE),
                                                                                (421,)]})
        for command in ("/ls first", "/ls second", "/search x"):
            wire.command(command)
        wire.sync()
        released.set()
        self.answered(wire)
        output = wire.output
        first, second, search = (output.index(text) for text in ("Listing of /first", "Listing of /second", "Search results"))
        self.assertLess(first, second)
        self.assertLess(second, search)
        for number in range(3):
            self.assertEqual(1, output.count("in-first-%d" % number))
            self.assertEqual(1, output.count("in-second-%d" % number))
            self.assertLess(output.index("in-first-%d" % number), second)
            self.assertLess(second, output.index("in-second-%d" % number))
            self.assertLess(output.index("in-second-%d" % number), search)

    def test_listing_of_a_stopped_transfer(self):
        released = threading.Event()

        def listing(arguments):
            server.send((410, "/folder/stale-1", 0, 1, DATE, DATE))
            released.wait(10)
            return [(410, "/folder/stale-2", 0, 1, DATE, DATE), (411, "/folder", 0)]

        replies = self.folder("/folder/a")
        replies.update({"LISTRECURSIVE": listing, "LIST": [(410, "/fresh", 0, 1, DATE, DATE), (411, "/", 0)]})
        server, wire = self.start_connected(replies=replies)
        wire.command("/get /folder")
        server.wait_command("LISTRECURSIVE")
        wire.command("/stop 1")
        wire.expect("Removing transfer")
        wire.command("/ls")
        wire.command("/rm st*")
        released.set()
        self.assertEqual(["/st*"], server.wait_command("DELETE"))
        self.sync(server, wire)
        self.assertEqual(1, wire.output.count("Listing of"))
        self.assertIn("fresh", wire.output)
        self.assertNotIn("stale", wire.output)

    def queued(self, **replies):
        """A server that accepts the first file, and refuses it later."""
        def get(arguments):
            return [(401, arguments[0], 1)] if arguments[0] == "/first" else [(400, arguments[0], 0, "key")]

        return self.start_connected(transfer=self.sender(b"data"), replies={
            "STAT": lambda arguments: [(402, arguments[0], 0, 4, DATE, DATE, "", "")], "GET": get, **replies})

    def test_refused_after_queueing(self):
        server, wire = self.queued(DELETE=[(500, "Command failed")])
        wire.command("/get /first")
        wire.command("/get /second")
        server.wait_command("GET")
        self.sync(server, wire)
        # An error of another command is not about the transfer.
        wire.command("/rm /x")
        wire.expect("Command failed")
        # Until the server has answered everything about that command, another error would be about it as well.
        wire.command("/ping")
        wire.expect("Ping reply")
        self.assertEqual(1, len(server.commands("GET")))
        server.send((500, "Command failed"))
        wire.expect('"/second" completed')


class DepthTest(WireTestCase):
    def deep(self, levels):
        return "/".join("d%d" % level for level in range(1, levels + 1))

    def test_deep_upload(self):
        server, wire = self.start_connected()
        self.write("deep/%s/kept" % self.deep(19), b"kept")          # level 20
        self.write("deep/%s/lost" % self.deep(20), b"lost")          # level 21
        wire.command("/cd /Uploads")
        wire.transfer("/put ~/deep", 'Finished directory upload of "/Uploads/deep", but 1 item was not transferred')
        self.assertIn("d20/lost, it is more", wire.output)
        with open(server.file("Uploads", "deep", self.deep(19), "kept"), "rb") as file:
            self.assertEqual(b"kept", file.read())

    def test_deep_download(self):
        _, wire = self.start_connected(files={"files/deep/%s/kept" % self.deep(19): "kept",
                                              "files/deep/%s/lost" % self.deep(20): "lost"})
        wire.transfer("/get /deep", 'd20", it is more than 20 folders deep',
                      'Finished directory download of "/deep", but 1 item was not transferred')
        self.assertEqual(b"kept", self.read("Downloads/deep", self.deep(19), "kept"))

    def test_complete_transfers_do_not_mention_anything(self):
        _, wire = self.start_connected()
        wire.transfer("/get folder", "Finished directory download")
        wire.transfer("/get folder", "Finished directory download")
        self.assertNotIn("not transferred", wire.output)


class WorkingDirectoryTest(WireTestCase):
    def reopen(self, wire, port):
        wire.command("/close")
        # Or the earlier messages may be displayed again.
        wire.command("/clear")
        wire.sync()
        self.open(wire, port)
        wire.expect("Users currently online:")

    def test_other_server(self):
        server, wire = self.start_connected()
        other = self.start_server()
        wire.command("/cd /folder/deep")
        self.reopen(wire, server.port)
        wire.command("/pwd")
        wire.expect("Current working directory: /folder/deep")
        self.reopen(wire, other.port)
        wire.command("/pwd")
        wire.expect("Current working directory: /")
        wire.sync()
        self.assertFalse(wire.output.rpartition("Current working directory: ")[2].startswith("/folder"))

    def test_in_a_bookmark(self):
        server = self.start_server()
        self.write(".wire/mark", b"open -l admin -p secret -P %d 127.0.0.1\ncd /folder\n" % server.port)
        wire = self.start_wire(arguments=["mark"])
        wire.expect("Logged in")
        wire.command("/pwd")
        wire.expect("Current working directory: /folder")
