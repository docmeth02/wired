"""Many clients at the same time."""

import hashlib
import os
import threading

from harness import DaemonTestCase

CLIENTS = 8


class ConcurrencyTest(DaemonTestCase):
    def run_clients(self, work):
        """Call work(number) in one thread per client and report every exception."""
        errors = []
        barrier = threading.Barrier(CLIENTS)

        def target(number):
            try:
                barrier.wait(30)
                work(number)
            except Exception as error:
                errors.append("client %d: %s: %s" % (number, type(error).__name__, error))

        threads = [threading.Thread(target=target, args=(number,)) for number in range(CLIENTS)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        if errors:
            self.daemons[0].check()
            self.fail("\n".join(errors))

    def test_transfers(self):
        """Every client uploads and downloads at the same time while it uses the control connection."""
        shared = os.urandom(3000000)
        server = self.start_server(files={"files/shared.bin": shared})
        connections = [self.login(server) for _ in range(CLIENTS)]
        together = threading.Barrier(CLIENTS)

        def work(number):
            connection = connections[number]
            data = os.urandom(1500000 + number)
            name = "/Uploads/%d.bin" % number
            download = connection.start_download("/shared.bin")
            upload, _ = connection.start_upload(name, data)
            together.wait(30)       # all 16 transfers are open now
            uploader = threading.Thread(target=lambda: (upload.write(data), upload.wait_finished()))
            uploader.start()
            received = download.read_all()
            for line in range(10):
                connection.send("SAY", 1, "%d %d" % (number, line))
                connection.list("/")
            uploader.join()
            download.close()
            upload.close()
            if hashlib.sha256(received).digest() != hashlib.sha256(shared).digest():
                raise AssertionError("download differs (%d bytes)" % len(received))
            if hashlib.sha256(connection.download(name)).digest() != hashlib.sha256(data).digest():
                raise AssertionError("upload differs")

        self.run_clients(work)
        for connection in connections:
            texts = [message.fields[2] for message in connection.sync() if message.code == 300]
            self.assertEqual(CLIENTS * 10, len(texts))
            for number in range(CLIENTS):
                self.assertEqual(["%d %d" % (number, line) for line in range(10)],
                                 [text for text in texts if text.startswith("%d " % number)])
        self.assertEqual(3 * CLIENTS,
                         server.status()["total_downloads"] + server.status()["total_uploads"])
        self.assert_alive(server)

    def test_connecting_and_disconnecting(self):
        server = self.start_server()

        def work(number):
            for turn in range(8):
                connection = server.connect()
                connection.login()
                connection.send("SAY", 1, "text")
                connection.send("NICK", "%d-%d" % (number, turn))
                connection.users()
                cid = connection.request("PRIVCHAT", reply=330).fields[0]
                connection.send("TOPIC", cid, "topic")
                if turn % 2:
                    connection.reset()
                else:
                    connection.close()

        self.run_clients(work)
        guest = self.login(server)
        guest.sync()
        self.assert_alive(server)

    def test_changes_to_the_same_files(self):
        """Clients create, move, comment and delete in the same folder."""
        server = self.start_server()
        connections = [self.login(server, "admin") for _ in range(CLIENTS)]

        def work(number):
            connection = connections[number]
            for turn in range(10):
                name = "/folder/%d" % number
                for command in (("FOLDER", name), ("COMMENT", name, "comment"), ("TYPE", name, 2),
                                ("MOVE", name, name + "x")):
                    codes = connection.codes(*command)
                    if codes:
                        raise AssertionError("%s failed: %s" % (command, codes))
                connection.stat(name + "x")
                # A folder of another client can vanish while it is listed, which adds an error to the reply.
                for command, codes in ((("LISTRECURSIVE", "/"), {410, 411, 520}), (("SEARCH", "x"), {420, 421, 520})):
                    unexpected = set(connection.codes(*command)) - codes
                    if unexpected:
                        raise AssertionError("%s failed: %s" % (command, unexpected))
                connection.exchange("DELETE", name + "x")

        self.run_clients(work)
        self.assertEqual({"/folder/deep", "/folder/inner.txt"}, set(connections[0].list("/folder")[0]))
        self.assert_alive(server)

    def test_user_list_during_a_login(self):
        """A user list that is requested because of the news about a user contains that user."""
        server = self.start_server({"client connections": 100})
        observer = self.login(server)
        for _ in range(60):     # who also have to be told, before the user gets into the list
            self.login(server)
        observer.sync()
        for _ in range(20):
            with server.connect() as connection:
                login = threading.Thread(target=connection.login)
                login.start()
                uid = int(observer.wait_for(302).fields[1])
                users = observer.users()
                login.join()        # before the connection is closed, whose descriptor the next one may get
                self.assertIn(uid, users)
