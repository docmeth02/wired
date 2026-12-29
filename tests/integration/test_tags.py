"""Wired 1.2: commands with a tag, and the ends of transfers."""

import os
import random
import shutil
import threading
import time

import client
import system
from client import EOT
from harness import UPLOADS, user_fields, wait_until
from test_extensions import ExtensionsTestCase, HASH

NO_CHAT = 4711


class TagsTest(ExtensionsTestCase):
    def assert_result(self, code, connection, *command):
        """The 211 is the only reply. Returns it."""
        result = connection.run(*command)
        others = [message for message in result.messages if message.code in range(500, 600)]
        self.assertEqual((code, []), (result.code, others), command)
        self.assertEqual([], [message for message in connection.sync() if message.code in range(500, 600) or message.code == 211])
        return result

    def private_chat(self, connection):
        return [message.fields[0] for message in connection.run("PRIVCHAT").messages if message.code == 330][0]

    def test_plain_sessions_have_no_tags(self):
        connection = self.plain(self.start_server())
        self.assertEqual([501], connection.codes("@7 PING"))
        self.assertEqual([501], connection.codes("@7"))

    def test_format(self):
        connection = self.extended(self.start_server())
        connection.sync()
        for tag in ("7", "0", "007", "999999999"):
            connection.send("@%s NICK" % tag, "name")
            self.assertEqual([tag, "0"], connection.wait_for(211).fields)
        connection.sync()
        for text in ("@", "@ PING", "@x PING", "@-1 PING", "@1234567890 PING", "@7", "@7PING", "@7\x1cPING", "@7@8 PING",
                     "@\u0661 PING"):
            with self.subTest(text):
                self.assertEqual([503], connection.codes(text))
        for text in ("@7 ", "@7  PING", "@7 @8 PING", "@7 TRANSFER", "@7 LATERCOMMAND"):
            with self.subTest(text):
                connection.send(text)
                self.assertEqual(["7", "501"], connection.wait_for(211).fields)
                self.assertEqual([], [message for message in connection.sync() if message.code != 200])

    def test_commands_without_a_tag_work_as_before(self):
        connection = self.extended(self.start_server())
        self.assertEqual([501], connection.codes("NONSENSE"))
        self.assertEqual([503], connection.codes("SAY", 1))
        self.assertEqual([520], connection.codes("STAT", "/missing"))
        self.assertEqual([], connection.codes("SAY", NO_CHAT, "x"))

    def test_messages_come_before_the_end(self):
        server = self.start_server()
        connection = self.extended(server, extension=client.TAGS_ONLY)
        for command, codes in ((("PING",), [202]), (("SAY", 1, "hello"), [300]), (("LIST", "/folder"), [410, 410, 411]),
                               (("WHO", 1), [310, 311]), (("NEWS",), [321]), (("PRIVILEGES",), [602]), (("STAT", "/"), [402]),
                               (("PRIVCHAT",), [330]), (("INFO", connection.uid), [308])):
            with self.subTest(command):
                result = connection.run(*command)
                received = [message.code for message in result.messages if message.code != 200]
                self.assertEqual(codes, received)
                self.assertEqual((0, {}), (result.code, result.attributes))

    def test_order(self):
        """A client may send many commands at once. Each gets one result, in the same order."""
        connection = self.extended(self.start_server())
        commands = [("PING",), ("STAT", "/missing"), ("SAY", 1, "x"), ("NONSENSE",), ("LIST", "/"), ("LEAVE", NO_CHAT)] * 50
        tags = [connection.send_tagged(*command) for command in commands]
        results = [connection.wait_for(211).fields for _ in tags]
        self.assertEqual([[tag, code] for tag, code in zip(tags, ["0", "520", "0", "501", "0", "540"] * 50)], results)
        self.assertNotIn(211, [message.code for message in connection.sync()])

    def test_errors(self):
        server = self.start_server(nobody=dict(get_user_info=0))
        nobody, admin = self.extended(server, "nobody"), self.extended(server, "admin", "secret")
        for code, connection, command in (
                (501, nobody, ("NONSENSE",)), (503, nobody, ("SAY", 1)), (503, nobody, ("WHO",)),
                (512, nobody, ("MSG", 4711, "x")), (516, nobody, ("BROADCAST", "x")), (516, nobody, ("USERS",)),
                (516, nobody, ("INFO", nobody.uid)), (516, nobody, ("POST", "x")), (516, nobody, ("GET", "/readme.txt", 0)),
                (513, admin, ("READUSER", "missing")), (514, admin, ("CREATEUSER", *user_fields("guest"))),
                (520, admin, ("LIST", "/missing")), (520, admin, ("GET", "/missing", 0)), (520, admin, ("DELETE", "/missing")),
                (521, admin, ("PUT", "/readme.txt", 3, "0" * 40)), (521, admin, ("FOLDER", "/folder"))):
            with self.subTest(command):
                self.assert_result(code, connection, *command)

    def test_what_plain_sessions_get_no_reply_to(self):
        server = self.start_server()
        connection, other = self.extended(server), self.extended(server)
        cid = self.private_chat(other)
        mine = self.private_chat(connection)
        for code, command in (
                (540, ("SAY", NO_CHAT, "x")), (540, ("ME", NO_CHAT, "x")), (540, ("TOPIC", NO_CHAT, "x")),
                (540, ("WHO", NO_CHAT)), (540, ("LEAVE", NO_CHAT)), (540, ("DECLINE", NO_CHAT)), (540, ("JOIN", NO_CHAT)),
                (540, ("INVITE", other.uid, NO_CHAT)),
                (540, ("SAY", cid, "x")), (540, ("ME", cid, "x")), (540, ("TOPIC", cid, "x")), (540, ("WHO", cid)),
                (540, ("LEAVE", cid)), (540, ("INVITE", other.uid, cid)),
                (516, ("LEAVE", 1)), (516, ("HELLO",)), (516, ("CLIENT", "x")), (516, ("USER", "guest")), (516, ("PASS", "")),
                (0, ("JOIN", mine)), (0, ("JOIN", 1)), (0, ("DECLINE", mine)), (0, ("INVITE", connection.uid, mine)),
                (0, ("NICK", "guest")), (0, ("LEAVE", mine))):
            with self.subTest(command):
                self.assertEqual([], [message for message in self.assert_result(code, connection, *command).messages
                                      if message.code != 200])
        self.assertEqual([], [message.code for message in other.sync() if message.code in range(300, 400) and message.code != 302])

    def test_invitation(self):
        server = self.start_server()
        one, two = self.extended(server), self.extended(server)
        cid = self.private_chat(one)
        self.assert_result(0, one, "INVITE", two.uid, cid)
        self.assert_result(0, two, "DECLINE", cid)
        self.assert_result(0, two, "JOIN", cid)
        self.assert_result(0, one, "INVITE", two.uid, cid)
        self.assert_result(0, two, "LEAVE", cid)

    def test_unreadable_files_of_the_server(self):
        server = self.start_server()
        admin = self.extended(server, "admin", "secret")
        self.assertEqual(0, admin.run("EDITBOARD", 1, "news=0").code)
        for name, command in (("news", "NEWS"), ("groups", "GROUPS")):
            with self.subTest(command):
                os.unlink(server.path(name))
                os.mkdir(server.path(name))
                result = admin.run(command)
                os.rmdir(server.path(name))
                self.assertEqual(500, result.code)
                self.assertNotIn(500, [message.code for message in result.messages])

    def test_unreadable_folder_is_no_error_of_the_list(self):
        if system.user_id() == 0:
            self.skipTest("root can read everything")
        for method in ("live", "index"):
            server = self.start_server({"search method": method, "index": "files.index", "index time": 0},
                                       files={"files/closed/x": ""})
            if method == "index":
                server.wait_log("Indexed")
            system.chmod(server.file("closed"), 0o300)
            self.addCleanup(lambda path: os.path.exists(path) and system.chmod(path, 0o700), server.file("closed"))
            connection = self.extended(server)
            for command, code in ((("LIST", "/"), 410), (("SEARCH", "closed"), 420)):
                with self.subTest(command, method=method):
                    result = self.assert_result(0, connection, *command)
                    self.assertIn("/closed", [message.fields[0] for message in result.messages if message.code == code])
            self.assertEqual(500, connection.run("STAT", "/closed").code)
            system.chmod(server.file("closed"), 0o700)

    # Login

    def test_login(self):
        server = self.start_server()
        connection = self.connect(server)
        connection.hello()
        connection.negotiate()
        for code, command in ((516, ("SAY", 1, "x")), (516, ("PASS", "")), (516, ("HELLO",)),
                              (501, ("NONSENSE",)), (0, ("NICK", "x")), (0, ("CLIENT", "again")), (0, ("USER", "admin")),
                              (516, ("CLIENT", "x")), (516, ("USER", "guest"))):
            self.assertEqual(code, connection.run(*command).code, command)
        failed = connection.run("PASS", "wrong")
        self.assertEqual((510, []), (failed.code, [message for message in failed.messages if message.code != 200]))
        connection.run("USER", "admin")
        succeeded = connection.run("PASS", HASH)
        self.assertEqual(0, succeeded.code)
        self.assertIn(201, [message.code for message in succeeded.messages])

    def test_result_comes_before_the_disconnection(self):
        for command in ("KICK", "BAN", "DELETEUSER"):
            with self.subTest(command):
                server = self.start_server(victim=dict(kick_users=1, ban_users=1, delete_accounts=1))
                connection = self.extended(server, "victim")
                arguments = ("victim",) if command == "DELETEUSER" else (connection.uid, "bye")
                self.assertEqual(0, connection.run(command, *arguments).code)
                connection.wait_closed()

    def test_wrong_passwords(self):
        """The server disconnects after the fifth one, which still has a result."""
        connection = self.connect(self.start_server())
        connection.hello()
        connection.negotiate()
        self.assertEqual(0, connection.run("USER", "admin").code)
        for _ in range(5):
            result = connection.run("PASS", "wrong")
            self.assertEqual((510, []), (result.code, [message for message in result.messages if message.code != 200]))
        self.assertEqual([], [message for message in connection.wait_closed() if message.code != 200])

    def test_broken_tags_survive(self):
        server = self.start_server()
        for data in (b"@", b"@7", b"@7 ", b"@" * 5000, b"@7 " * 5000, b"@" + b"7" * 200000, b"@7 \x1c\x1c\x1c", b"@\xff 7",
                     b"@7 LIST\x1c", b"@0 @0 @0", os.urandom(3000).replace(EOT, b"")):
            with self.subTest(data[:10]):
                connection = self.extended(server)
                connection.send_raw(data + EOT)
                connection.send("@9 NICK", "name")
                results = [message.fields for message in connection.sync() if message.code == 211]
                self.assertEqual(["9", "0"], results[-1])
        self.assert_alive(server)


class TransfersTest(ExtensionsTestCase):
    DATA = os.urandom(300000)

    def ended(self, connection, path, tag, upload=False, code=0, timeout=client.TIMEOUT):
        message = connection.wait_for(405, timeout=timeout)
        self.assertEqual([path, str(int(upload)), str(code)], message.fields)
        self.assertEqual({} if tag is None else {"tag": tag}, message.attributes)

    def request(self, connection, *command, code=400):
        """Send GET or PUT with a tag; returns the tag and the 400 or 401."""
        tag = connection.send_tagged(*command)
        result = connection.result(tag)
        self.assertEqual(0, result.code)
        message = [message for message in result.messages if message.code in (400, 401)][0]
        self.assertEqual((code, command[1], {"tag": tag}), (message.code, message.fields[0], message.attributes))
        return tag, message

    def put(self, path, data):
        return "PUT", path, len(data), client.file_checksum(data)

    def open(self, connection, message):
        transfer = client.TransferConnection(connection.port + 1, message.fields[2])
        self.addCleanup(transfer.close)
        return transfer

    def test_complete(self):
        server = self.start_server(files={"files/data": self.DATA})
        connection = self.extended(server)
        tag, message = self.request(connection, "GET", "/data", 0)
        self.assertEqual(self.DATA, self.open(connection, message).read_all())
        self.ended(connection, "/data", tag)
        tag, message = self.request(connection, *self.put("/Uploads/new", self.DATA))
        self.open(connection, message).write(self.DATA)
        self.ended(connection, "/Uploads/new", tag, True)
        with open(server.file("Uploads", "new"), "rb") as file:
            self.assertEqual(self.DATA, file.read())

    def test_empty_files(self):
        connection = self.extended(self.start_server(files={"files/empty": ""}))
        tag, message = self.request(connection, "GET", "/empty", 0)
        self.assertEqual(b"", self.open(connection, message).read_all())
        self.ended(connection, "/empty", tag)

    def test_without_a_tag(self):
        connection = self.extended(self.start_server(files={"files/data": self.DATA}))
        self.assertEqual(self.DATA, connection.download("/data"))
        self.ended(connection, "/data", None)

    def test_without_the_capability(self):
        server = self.start_server(files={"files/data": self.DATA})
        for connection in (self.extended(server, extension=client.TAGS_ONLY), self.plain(server)):
            if connection.extension:
                tag = connection.send_tagged("GET", "/data", 0)
                message = connection.wait_for(400)
                self.assertEqual({}, message.attributes)
                self.assertEqual(self.DATA, self.open(connection, message).read_all())
                self.assertEqual([tag, "0"], connection.wait_for(211).fields)
            else:
                self.assertEqual(self.DATA, connection.download("/data"))
            wait_until(lambda: server.status()["downloads"] == 0)
            time.sleep(0.2)
            self.assertEqual(set(), {message.code for message in connection.sync()} - {200, 302, 303})

    def test_interrupted_by_the_client(self):
        server = self.start_server(files={"files/data": b"x" * 30000000})
        connection = self.extended(server)
        tag, message = self.request(connection, "GET", "/data", 0)
        transfer = self.open(connection, message)
        transfer.socket.recv(1000)
        transfer.close()
        self.ended(connection, "/data", tag, code=500)
        tag, message = self.request(connection, *self.put("/Uploads/part", self.DATA))
        transfer = self.open(connection, message)
        transfer.write(self.DATA[:1000])
        transfer.close()
        self.ended(connection, "/Uploads/part", tag, True, 500)
        # The next request can continue at once.
        tag, message = self.request(connection, *self.put("/Uploads/part", self.DATA))
        self.assertEqual("1000", message.fields[1])

    def test_name_was_taken_meanwhile(self):
        server = self.start_server()
        connection = self.extended(server)
        tag, message = self.request(connection, *self.put("/Uploads/new", self.DATA))
        server.write("files/Uploads/new", "other")
        self.open(connection, message).write(self.DATA)
        self.ended(connection, "/Uploads/new", tag, True, 521)
        self.assertEqual("other", server.read("files/Uploads/new"))

    def test_folder_was_removed_meanwhile(self):
        server = self.start_server(files={"files/Uploads/sub/.wired/type": "%d\n" % UPLOADS})
        connection = self.extended(server)
        tag, message = self.request(connection, *self.put("/Uploads/sub/new", self.DATA))
        transfer = self.open(connection, message)
        shutil.rmtree(server.file("Uploads", "sub"))
        transfer.write(self.DATA)
        self.ended(connection, "/Uploads/sub/new", tag, True, 500)

    def queue(self, server, *requests):
        """One transfer of another user runs, and the requests wait. Returns the session, their tags, and the transfer."""
        other = self.plain(server)
        running = other.start_download("/big")
        self.addCleanup(running.close)
        connection = self.extended(server)
        return connection, [self.request(connection, *request, code=401)[0] for request in requests], running

    def test_queued(self):
        server = self.start_server({"total downloads": 1}, files={"files/big": b"x" * 30000000, "files/data": self.DATA})
        connection, (tag,), running = self.queue(server, ("GET", "/data", 0))
        running.close()
        message = connection.wait_for(400)
        self.assertEqual({"tag": tag}, message.attributes)
        self.assertEqual(self.DATA, self.open(connection, message).read_all())
        self.ended(connection, "/data", tag)

    def test_queued_download_fails(self):
        """It neither starts, as for a client of Wired 1.1, nor gets a 500."""
        server = self.start_server({"total downloads": 1}, files={"files/big": b"x" * 30000000, "files/data": self.DATA})
        connection, (tag,), running = self.queue(server, ("GET", "/data", 0))
        os.unlink(server.file("data"))
        running.close()
        self.ended(connection, "/data", tag, code=500)
        self.assertEqual(set(), {message.code for message in connection.sync()} & {400, 500})

    def test_queued_upload_fails(self):
        for extension in (client.EXTENSION, client.TAGS_ONLY):
            with self.subTest(extension):
                server = self.start_server({"total uploads": 1}, files={"files/Uploads/sub/.wired/type": "%d\n" % UPLOADS})
                other = self.plain(server)
                running, _ = other.start_upload("/Uploads/big", self.DATA)
                connection = self.extended(server, extension=extension)
                tag = connection.send_tagged(*self.put("/Uploads/sub/new", self.DATA))
                connection.wait_for(401)
                self.assertEqual(0, connection.result(tag).code)
                shutil.rmtree(server.file("Uploads", "sub"))
                running.close()
                if extension == client.EXTENSION:
                    self.ended(connection, "/Uploads/sub/new", tag, True, 500)
                    self.assertEqual(set(), {message.code for message in connection.sync()} & {400, 500})
                else:
                    self.assertEqual(["Command Failed"], connection.wait_for(500).fields)
                    self.assertEqual(set(), {message.code for message in connection.sync()} & {400, 405})

    def test_failure_of_the_command_itself(self):
        """Before the first 400 or 401, only the result of the command tells about it."""
        if system.user_id() == 0:
            self.skipTest("root can read everything")
        server = self.start_server(files={"files/data": self.DATA})
        system.chmod(server.file("data"), 0)
        system.chmod(server.file("Uploads"), 0o500)
        self.addCleanup(system.chmod, server.file("Uploads"), 0o700)
        for extension in (client.EXTENSION, client.TAGS_ONLY):
            connection = self.extended(server, extension=extension)
            for command in (("GET", "/data", 0), self.put("/Uploads/new", self.DATA)):
                with self.subTest(command[0], extension=extension):
                    result = connection.run(*command)
                    self.assertEqual(500, result.code)
                    codes = {message.code for message in result.messages + connection.sync()}
                    self.assertEqual(set(), codes & {400, 401, 405, 500})
            self.assertEqual([500], connection.codes("GET", "/data", 0))

    def test_failure_while_the_command_runs(self):
        """It is told by the 211 or, once a 400 or 401 was sent, by a 405, but never by both."""
        server = self.start_server({"total downloads": 1}, files={"files/big": b"x" * 30000000})
        outcomes = set()
        for number in range(60):
            server.write("files/data", self.DATA)
            other, connection = self.plain(server), self.extended(server)
            running = other.start_download("/big")
            thread = threading.Timer(random.random() * 0.004, lambda: (os.unlink(server.file("data")), running.close()))
            thread.start()
            tag = connection.send_tagged("GET", "/data", 0)
            result = connection.result(tag)
            thread.join()
            told = [message for message in result.messages if message.code in (400, 401, 405)]
            if result.code:
                self.assertEqual([], told)
                self.assertNotIn(405, [message.code for message in connection.sync()])
            else:
                self.assertIn(told[0].code, (400, 401))
                while told[-1].code == 401:
                    told.append(connection.wait_for(400, 401, 405))
                if told[-1].code == 405:
                    self.assertEqual((["/data", "0", "500"], {"tag": tag}), (told[-1].fields, told[-1].attributes))
            outcomes.add((result.code, told[-1].code if told else None))
            other.close()
            connection.close()
        self.assertIn((0, 405), outcomes)

    def test_each_transfer_ends_once(self):
        """Many at the same time, of which some are given up."""
        server = self.start_server({"total downloads": 3, "client downloads": 2},
                                   files={"files/%d" % number: self.DATA for number in range(8)})

        def work(connection, failures):
            try:
                tags = {connection.send_tagged("GET", "/%d" % number, 0): str(number) for number in range(8)}
                ends = {}
                while len(ends) < len(tags):
                    message = connection.wait_for(400, 405)
                    tag = message.attributes["tag"]
                    if message.code == 400:
                        with client.TransferConnection(connection.port + 1, message.fields[2]) as transfer:
                            if int(tags[tag]) % 2:
                                transfer.read_all()
                    else:
                        self.assertNotIn(tag, ends)
                        self.assertEqual("/" + tags[tag], message.fields[0])
                        ends[tag] = message.fields[2]
                self.assertEqual({"0"}, {code for tag, code in ends.items() if int(tags[tag]) % 2})
                self.assertNotIn(405, [message.code for message in connection.sync()])
            except BaseException as error:
                failures.append(error)

        failures = []
        threads = [threading.Thread(target=work, args=(self.extended(server), failures)) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual([], failures)
