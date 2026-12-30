"""Downloads and uploads, against a real server."""

import hashlib
import os
import random

import harness
from wiretest import WireTestCase

MEGABYTE = 1024 * 1024


def content(size, seed=1):
    return random.Random(seed).randbytes(size)


class DownloadTest(WireTestCase):
    def test_sizes(self):
        files = {"files/%d.bin" % size: content(size) for size in (0, 1, 8192, 3 * MEGABYTE + 7)}
        _, wire = self.start_connected(files=files)
        wire.transfer("/get *.bin", *('"/%s" completed' % name[len("files/"):] for name in files))
        wire.sync()
        for name, data in files.items():
            self.assertEqual(data, self.read("Downloads", name[len("files/"):]), name)
        self.assertEqual(len(files), len(os.listdir(self.path("Downloads"))))

    def test_folder(self):
        _, wire = self.start_connected()
        wire.transfer("/get folder", "Finished directory download")
        self.assertEqual(b"inner\n", self.read("Downloads/folder/inner.txt"))
        self.assertEqual(b"deeper\n", self.read("Downloads/folder/deep/deeper.txt"))
        # Existing files are left alone.
        self.write("Downloads/folder/inner.txt", b"mine")
        os.remove(self.path("Downloads/folder/deep/deeper.txt"))
        wire.transfer("/get folder", "Finished directory download")
        self.assertEqual(b"mine", self.read("Downloads/folder/inner.txt"))
        self.assertEqual(b"deeper\n", self.read("Downloads/folder/deep/deeper.txt"))
        wire.transfer("/get /", "Finished directory download")
        self.assertEqual(b"inner\n", self.read("Downloads/127.0.0.1/folder/inner.txt"))

    def test_resume(self):
        data = content(5 * MEGABYTE)
        server, wire = self.start_connected(files={"files/big.bin": data})
        self.write("Downloads/big.bin.WiredTransfer", data[:3 * MEGABYTE + 5])
        wire.transfer("/get big.bin", "completed")
        self.assertEqual(data, self.read("Downloads/big.bin"))
        self.assertLess(server.status()["downloaded"], 2 * MEGABYTE)

        self.write("Downloads/big.bin.WiredTransfer", content(2 * MEGABYTE, 2))
        os.remove(self.path("Downloads/big.bin"))
        wire.transfer("/get big.bin", "Checksum mismatch")
        self.assertEqual(content(2 * MEGABYTE, 2), self.read("Downloads/big.bin.WiredTransfer"))

        # Too small for the checksum: starts again.
        self.write("Downloads/big.bin.WiredTransfer", b"something else")
        wire.transfer("/get big.bin", "completed")
        self.assertEqual(data, self.read("Downloads/big.bin"))

    def test_set_clock(self):
        """A transfer does not look as if nothing had come for an hour."""
        data = content(100000)
        clock = self.path("clock")
        _, wire = self.start_connected(config={"total download speed": 20000}, files={"files/slow.bin": data},
                                       **self.clock_environment(clock))
        wire.transfer("/get slow.bin", "Starting transfer")
        partial = self.path("Downloads/slow.bin.WiredTransfer")
        harness.wait_until(lambda: os.path.exists(partial) and os.path.getsize(partial) > 0)
        self.set_clock(clock, 1)
        wire.sync()         # looks for stalled transfers before the next data comes
        wire.expect('"/slow.bin" completed')
        self.assertEqual(data, self.read("Downloads/slow.bin"))

    def test_stop_and_continue(self):
        data = content(4 * MEGABYTE)
        _, wire = self.start_connected(config={"total download speed": MEGABYTE}, files={"files/big.bin": data})
        wire.transfer("/get big.bin", "Starting transfer")
        wire.expect_screen(lambda lines: lines[1].startswith("1 ") and "/s" in lines[1])
        partial = self.path("Downloads/big.bin.WiredTransfer")
        harness.wait_until(lambda: os.path.getsize(partial) > MEGABYTE)
        wire.command("/stop 1")
        wire.expect("Aborting transfer")
        wire.sync()
        size = os.path.getsize(partial)
        self.assertLess(size, len(data))
        self.assertEqual("", wire.screen.lines()[1])
        wire.transfer("/get big.bin", "completed")
        self.assertEqual(data, self.read("Downloads/big.bin"))

    def test_queue_goes_on_after_errors(self):
        _, wire = self.start_connected()
        self.write("Downloads/readme.txt", b"mine")
        wire.transfer("/get missing readme.txt folder/inner.txt", "File or directory not found", "File already exists", "completed")
        self.assertEqual(b"mine", self.read("Downloads/readme.txt"))
        self.assertEqual(b"inner\n", self.read("Downloads/inner.txt"))

    def test_many_transfers_fit_on_the_screen(self):
        files = {"files/many/%02d" % number: b"x" * number for number in range(30)}
        _, wire = self.start_connected(files=files, rows=12)
        wire.transfer("/get many/*", *('"/%s" completed' % name[len("files/"):] for name in files))
        wire.sync()
        self.assertEqual(sorted(name[-2:] for name in files), sorted(os.listdir(self.path("Downloads"))))


class UploadTest(WireTestCase):
    def server_file(self, server, *components):
        with open(server.file(*components), "rb") as file:
            return file.read()

    def test_sizes_and_resume(self):
        server, wire = self.start_connected()
        wire.command("/cd /Uploads")
        for size in (0, 1, 8192, 3 * MEGABYTE + 7):
            data = content(size)
            self.write("up %d" % size, data)
            wire.transfer('/put "~/up %d"' % size, "completed")
            self.assertEqual(data, self.server_file(server, "Uploads", "up %d" % size))
        data = content(4 * MEGABYTE, 3)
        self.write("big", data)
        server.write("files/Uploads/big.WiredTransfer", data[:2 * MEGABYTE])
        before = server.status()["uploaded"]
        wire.transfer("/put ~/big", "completed")
        self.assertEqual(data, self.server_file(server, "Uploads", "big"))
        self.assertLess(server.status()["uploaded"] - before, 2 * MEGABYTE + 1)
        wire.transfer("/put ~/big", "File or directory already exists")
        wire.transfer("/put ~/missing", "Could not open")
        wire.sync()

    def test_folder(self):
        server, wire = self.start_connected()
        self.write("up/one", b"1")
        self.write("up/sub/two", b"2")
        self.write("up/.hidden", b"3")
        os.symlink("nowhere", self.path("up/dangling"))
        os.symlink("..", self.path("up/loop"))
        os.chmod(self.write("up/secret", b"4"), 0)
        server.write("files/Uploads/up/one", b"already there")
        wire.command("/cd Uploads")
        wire.transfer("/put ~/up", "Finished directory upload")
        self.assertEqual(b"already there", self.server_file(server, "Uploads", "up", "one"))
        self.assertEqual(b"2", self.server_file(server, "Uploads", "up", "sub", "two"))
        self.assertFalse(os.path.exists(server.file("Uploads", "up", ".hidden")))
        wire.sync()

    def test_names(self):
        server, wire = self.start_connected()
        for name in ("grüße 日本.txt", "it's \"quoted\".txt"):
            data = hashlib.sha1(name.encode()).digest()
            self.write(name, data)
            wire.command("/cd /Uploads")
            quoted = "".join("\\" + c if c in " '\"" else c for c in name)
            wire.transfer("/put ~/" + quoted, "completed")
            self.assertEqual(data, self.server_file(server, "Uploads", name))
            wire.transfer("/get " + quoted, "completed")
            self.assertEqual(data, self.read("Downloads", name))
