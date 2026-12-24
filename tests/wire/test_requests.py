"""Which transfer an error, a listing or a lost connection belongs to."""

import hashlib
import os
import socket
import struct
import threading
import time

from test_hostile import DATE, HostileTestCase


class RequestTest(HostileTestCase):
    def stat(self, path, data=b"data"):
        return (402, path, 0, len(data), DATE, DATE, hashlib.sha1(data).hexdigest(), "")

    def test_error_after_another_command(self):
        """The error for a transfer arrives after wire has sent something else."""
        released = threading.Event()

        def stat(arguments):
            if arguments[0] == "/missing":
                released.wait(10)
                return [(520, "Not found")]
            return [self.stat(arguments[0])]

        server, wire = self.start_connected(transfer=self.sender(b"data"), replies={
            "STAT": stat, "GET": lambda arguments: [(400, arguments[0], 0, "key")]})
        wire.command("/get /missing")
        wire.command("/get /good")
        wire.command("/ping")
        wire.command("/status busy")
        wire.sync()
        released.set()
        wire.expect('"/good" completed')

    def test_error_of_another_command_during_a_transfer(self):
        finish = threading.Event()

        def transfer(connection, request):
            connection.sendall(b"da")
            finish.wait(10)
            connection.sendall(b"ta")

        server, wire = self.start_connected(transfer=transfer, replies={
            "STAT": lambda arguments: [self.stat(arguments[0])],
            "GET": lambda arguments: [(400, arguments[0], 0, "key")],
            "DELETE": [(516, "Permission denied")]})
        self.addCleanup(finish.set)
        wire.command("/get /good")
        wire.expect("Starting transfer")
        wire.command("/rm /other")
        wire.expect("Permission denied")
        self.sync(server, wire)
        finish.set()
        wire.expect('"/good" completed')

    def test_error_of_an_earlier_command(self):
        """The error for a command sent before the transfer does not stop the transfer."""
        released = threading.Event()

        def delete(arguments):
            released.wait(10)
            return [(516, "Permission denied")]

        server, wire = self.start_connected(transfer=self.sender(b"data"), replies={
            "STAT": lambda arguments: [self.stat(arguments[0])], "DELETE": delete,
            "GET": lambda arguments: [(400, arguments[0], 0, "key")]})
        wire.command("/rm /other")
        wire.command("/get /good")
        wire.sync()
        released.set()
        wire.expect("Permission denied")
        wire.expect('"/good" completed')

    def upload(self, folder=(), listing=None, put=None):
        self.write("up/a", b"1")
        self.write("up/b", b"2")
        return self.start_connected(replies={
            "FOLDER": list(folder), "LISTRECURSIVE": listing or [(411, "/up", 0)], "PUT": put or [(516, "No")],
            "DELETE": [(521, "Exists")]})

    def test_existing_folders_and_other_conflicts(self):
        """521 is expected for the folders of an upload, but not for anything else."""
        server, wire = self.upload(folder=[(521, "Exists")])
        wire.transfer("/put ~/up", "Finished directory upload")
        self.assertNotIn("already exists", wire.output)
        self.assertEqual(2, len(server.commands("PUT")))
        wire.command("/rm /other")
        wire.expect("File or directory already exists")

    def test_failed_listing_stops_the_upload(self):
        server, wire = self.upload(listing=[(520, "Not found")])
        wire.command("/put ~/up")
        wire.expect("File or directory not found")
        self.sync(server, wire)
        wire.sync()
        self.assertNotIn("Finished directory upload", wire.output)
        self.assertEqual(1, len(server.commands("LISTRECURSIVE")))
        self.assertEqual([], server.commands("PUT"))
        wire.expect_screen(lambda lines: lines[1] == "")

    def test_repeated_end_of_a_listing(self):
        replies = self.folder("/folder/a", "/folder/b")
        replies["LISTRECURSIVE"] = replies["LISTRECURSIVE"] + [(411, "/folder", 0)] * 3
        server, wire = self.start_connected(replies=replies, transfer=self.sender(b"data"))
        wire.transfer("/get /folder", "Finished directory download")
        self.sync(server, wire)
        # Every file is looked up once.
        self.assertEqual(["/folder", "/folder/a", "/folder/b"],
                         [arguments[0] for arguments in server.commands("STAT")])
        self.assertNotIn("Listing of", wire.output)

    def test_listing_while_completing(self):
        """A completion between the listing of a transfer and its reply gets its own files."""
        released = threading.Event()

        def listing(arguments):
            released.wait(10)
            return replies_listing

        replies = self.folder("/folder/a")
        replies_listing = replies["LISTRECURSIVE"]
        replies.update({"LISTRECURSIVE": listing, "LIST": [(410, "/other", 0, 1, DATE, DATE), (411, "/", 0)]})
        server, wire = self.start_connected(replies=replies, transfer=self.sender(b"data"))
        wire.command("/get /folder")
        server.wait_command("LISTRECURSIVE")
        wire.type("/stat /oth\t")
        time.sleep(0.3)
        released.set()
        wire.expect_screen("/stat /other")
        wire.type("\x15")
        wire.expect("Finished directory download")
        self.assertEqual(b"data", self.read("Downloads/folder/a"))

    def start_upload(self, end):
        def transfer(connection, request):
            received = request.partition(b"\x04")[2]
            while len(received) < 4:
                received += connection.recv(100)
            end(connection)

        self.write("file", b"data")
        server, wire = self.start_connected(transfer=transfer,
                                            replies={"PUT": lambda arguments: [(400, arguments[0], 0, "key")]})
        wire.command("/put ~/file")
        return wire

    def test_upload_ends_without_close_notify(self):
        def end(connection):
            connection.detach_socket = socket.socket(fileno=os.dup(connection.fileno()))
            connection.detach_socket.shutdown(socket.SHUT_WR)

        self.start_upload(end).expect('"/file" completed')

    def test_upload_ends_with_a_broken_connection(self):
        def end(connection):
            # closing sends RST
            connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            os.close(connection.detach())

        wire = self.start_upload(end)
        wire.expect('Transfer of "/file" failed')
        wire.sync()
        self.assertNotIn("completed", wire.output)

    def test_stalled_transfer(self):
        """A transfer without any data for 30 seconds makes way for the next one."""
        def transfer(connection, request):
            if b"stalled" in request:
                connection.sendall(b"da")
                stop.wait(60)
            else:
                connection.sendall(b"data")

        stop = threading.Event()
        self.addCleanup(stop.set)
        _, wire = self.start_connected(transfer=transfer, replies={
            "STAT": lambda arguments: [self.stat(arguments[0])],
            "GET": lambda arguments: [(400, arguments[0], 0, "stalled" if arguments[0] == "/bad" else "key")]})
        wire.command("/get /bad")
        wire.command("/get /good")
        wire.expect('Transfer of "/bad" failed', 45)
        wire.expect('"/good" completed')
        self.assertEqual(b"da", self.read("Downloads/bad.WiredTransfer"))

    # Commands at the wrong time

    def test_closing_a_private_chat_before_it_is_created(self):
        released = threading.Event()

        def private_chat(arguments):
            released.wait(10)
            return [(330, 5)]

        server, wire = self.start_connected(replies={"PRIVCHAT": private_chat})
        wire.command("/privchat")
        wire.expect("Opened new window for private chat")
        wire.command("/close")
        wire.sync()
        released.set()
        self.assertEqual(["5"], server.wait_command("LEAVE"))
        for message in ((300, 5, 8, "hi"), (301, 5, 8, "hi"), (302, 5, 8, 0, 0, 0, "brutus", "guest", "::1", "", "", ""),
                        (303, 5, 8), (311, 5), (332, 5, 8), (341, 5, "a", "b", "c", DATE, "topic")):
            server.send(message)
        self.sync(server, wire)

    def test_commands_before_the_login(self):
        for replies in ({"HELLO": []}, {"PASS": []}):
            with self.subTest(replies=replies):
                server, wire = self.start_connected(replies=replies, login=False)
                server.wait_command(*replies)
                for command in ("/serverinfo", "/who", "/ls", "/get x", "/ping", "/topic", "/info x", "/privchat"):
                    wire.command(command)
                    wire.expect("Not logged in")
                wire.command("/close")
                wire.expect("closed")
                wire.sync()
