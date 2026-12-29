"""Searching, live and in the index, and maintaining the index."""

import os
import signal
import time
import unicodedata

import client
from harness import DROPBOX, DaemonTestCase, FILE, FOLDER, wait_until


class SearchTest(DaemonTestCase):
    """The tests run with both search methods."""

    def start_indexed(self, config=None, **options):
        server = self.start_server(dict({"index": "files.index", "search method": "index"}, **(config or {})),
                                   **options)
        server.wait_log("Indexed", timeout=120)    # it gives way to everything else on a busy machine
        return server

    def both_methods(self, **options):
        for start in (self.start_server, self.start_indexed):
            yield start(**options)

    def test_search(self):
        for server in self.both_methods(files={"files/folder/Grüße.TXT": "12345"}):
            guest = self.login(server)
            found = guest.search("INNER")
            self.assertEqual(["/folder/inner.txt"], list(found))
            self.assertEqual((str(FILE), "6"), (found["/folder/inner.txt"]["type"], found["/folder/inner.txt"]["size"]))
            self.assertEqual(guest.stat("/folder/inner.txt")["modified"], found["/folder/inner.txt"]["modified"])
            self.assertEqual({"/folder": str(FOLDER)},
                             {path: entry["type"] for path, entry in guest.search("folder").items()})
            self.assertEqual({"/folder/inner.txt", "/folder/deep/deeper.txt", "/readme.txt"},
                             {path for path in guest.search(".txt") if "Gr" not in path})
            self.assertEqual(1, len(guest.search("grüße")))
            self.assertEqual({}, guest.search("nothing like this"))
            self.assert_alive(server)

    def test_names_in_unicode(self):
        """Neither upper and lower case nor the way in which a program composes letters make a difference."""
        name = unicodedata.normalize("NFD", "Überfüllt.txt")
        for server in self.both_methods(files={"files/folder/" + name: "", "files/folder/ubel.txt": ""}):
            guest = self.login(server)
            for query in ("über", "ÜBERFÜLLT"):
                self.assertEqual(["/folder/" + name], list(guest.search(query)), query)

    def test_drop_box_content_is_not_found(self):
        for server in self.both_methods():
            guest = self.login(server)
            self.assertEqual({}, guest.search("dropped"))
            self.assertEqual({"/Drop Box": str(DROPBOX)},
                             {path: entry["type"] for path, entry in guest.search("drop box").items()})

    def test_empty_and_odd_queries(self):
        for server in self.both_methods():
            guest = self.login(server)
            for query in ("", " ", "/", "*", "%s%n%@", "[", "x" * 10000):
                with self.subTest(query[:10]):
                    guest.search(query)
            self.assert_alive(server)

    def test_reindex(self):
        """USR2 rebuilds the index and announces the new totals."""
        server = self.start_indexed()
        guest = self.login(server)
        with self.connect(server) as other:
            fields = other.hello().fields
        self.assertEqual(["3", str(len("Hello, Wired\n" "inner\n" "deeper\n"))], fields[5:])

        server.write("files/added.bin", "x" * 1000)
        self.assertEqual({}, guest.search("added"))
        server.send_signal(signal.SIGUSR2)
        # The announcement of the first index can still arrive.
        guest.wait_for(200, match=lambda message: message.fields[5:] == ["4", "1026"])
        self.assertEqual(["/added.bin"], list(guest.search("added")))
        os.unlink(server.file("added.bin"))
        guest.pending.clear()   # the late announcement has the same number of files as the next one
        server.send_signal(signal.SIGUSR2)
        guest.wait_for(200, match=lambda message: message.fields[5] == "3")
        self.assertEqual({}, guest.search("added"))
        self.assertFalse(os.path.exists(server.path("files.index~")))

    def test_request_while_indexing_is_not_lost(self):
        """A change that the running indexer may have passed already is found by one more run."""
        server = self.start_indexed(files={"files/many/%04d.dat" % number: "" for number in range(1500)})
        guest = self.login(server)
        for number in range(10):
            server.write("files/added%d.bin" % number, "")
            server.send_signal(signal.SIGUSR2)
            time.sleep(0.01)
        guest.wait_for(200, match=lambda message: message.fields[5] == "1513")

    def test_search_while_indexing(self):
        server = self.start_indexed(files={"files/many/%04d.dat" % number: "" for number in range(1500)})
        guest = self.login(server)
        for _ in range(5):
            server.send_signal(signal.SIGUSR2)
            self.assertEqual(1500, len(guest.search(".dat")))
        self.assert_alive(server)

    def test_periodic_index(self):
        server = self.start_indexed({"index time": 1})
        server.write("files/added.bin", "x")
        guest = self.login(server)
        wait_until(lambda: "/added.bin" in guest.search("added"), 5)

    def test_usr2_without_index(self):
        server = self.start_server()
        server.send_signal(signal.SIGUSR2)
        server.wait_log("USR2 ignored")
        self.assert_alive(server)

    def test_missing_index_file(self):
        server = self.start_indexed()
        os.unlink(server.path("files.index"))
        # the error is in the result of a tagged command, which comes last
        self.assertEqual([421, 520] if client.TAGGED else [520, 421], self.login(server).codes("SEARCH", "readme"))

    def test_existing_index_is_reused(self):
        """After a restart the server does not index again and still knows the totals."""
        files = {"files/many/%04d.dat" % number: "x" for number in range(100)}
        server = self.start_indexed({"index time": 3600}, files=files)
        with server.connect() as connection:
            before = connection.hello().fields[5:]
        server.restart()
        server.wait_log("Reusing existing index")
        with server.connect() as connection:
            self.assertEqual(before, connection.hello().fields[5:])
        self.assertEqual(["/readme.txt"], list(self.login(server).search("readme")))

    def test_small_index_is_reused(self):
        """wd_files_update_index_size (files.c) seeks to offset - 1024, which fails for a file below 1 KB."""
        server = self.start_indexed({"index time": 3600})
        server.restart()
        server.wait_log("Reusing existing index")
        with server.connect() as connection:
            self.assertEqual(["3", "26"], connection.hello().fields[5:])

    def test_large_total_size_is_kept(self):
        """wd_files_update_index_size (files.c) parses the total size as 32 bits; from 4 GB on it becomes 0."""
        size = 5 * 1024 ** 3
        files = {"files/many/%04d.dat" % number: "" for number in range(100)}
        server = self.start_server({"index": "files.index", "index time": 3600}, start=False, files=files)
        with open(server.file("sparse"), "wb") as file:
            file.truncate(size)
        server.start()
        server.wait_log("Indexed")
        server.restart()
        server.wait_log("Reusing existing index")
        with server.connect() as connection:
            self.assertEqual(str(size + 26), connection.hello().fields[6])

    def test_index_respects_account_folder(self):
        """wd_files_search_index (files.c) also sends files outside the folder of the account."""
        server = self.start_indexed(limited={"files": "/folder"})
        limited = self.login(server, "limited")
        self.assertEqual(["/inner.txt"], list(limited.search("inner")))
        self.assertEqual([421], limited.codes("SEARCH", "readme"))
