"""Wired 1.2: the negotiation, attributes, hidden addresses and the check of texts. Plain sessions get none of it."""

import os
import signal

import client
import system
from client import EOT
from harness import DaemonTestCase, account_line, user_fields, wait_until
from test_legacy_tls import original_context

GRANTED = "x1 draft=1"
CID, UID, NICK, LOGIN, IP, HOST, STATUS, IMAGE = 0, 1, 5, 6, 7, 8, 9, 10
HASH = client.password_hash("secret")
# Overlong, a surrogate, too high, cut off, and a single continuation: with the number of octets.
INVALID = ((b"\xff", 1), (b"\xc0\xaf", 2), (b"\xe0\x80\xaf", 3), (b"\xed\xa0\x80", 3), (b"\xf4\x90\x80\x80", 4),
           (b"\xe2\x82", 2), (b"\x80", 1))
FORBIDDEN = ("\x01", "\r", "\x1b", "\x1d", "\x1e", "\x7f", "\x80", "\x85", "\x9f", "\u2028", "\u2029")


class ExtensionsTestCase(DaemonTestCase):
    def extended(self, server, user="guest", password="", extension=client.EXTENSION, **options):
        """An extended session, whose commands only have the tags that the test gives them."""
        connection = self.connect(server, **options.get("ends", {}))
        connection.hello()
        self.assertTrue(connection.negotiate(extension))
        connection.send("NICK", options.get("nick", user))
        connection.send("USER", user)
        connection.send("PASS", client.password_hash(password))
        connection.uid = int(connection.wait_for(201).fields[0])
        connection.request("PING", reply=202)       # the server joins the public chat after the 201
        return connection

    def plain(self, server, user="guest", password="", nick=None, ends={}):
        connection = self.connect(server, **ends)
        connection.hello()
        for command in (("NICK", nick or user), ("CLIENT", "Test/1.0 (Test; 1.0; none)"), ("USER", user),
                        ("PASS", client.password_hash(password))):
            connection.send(*command)
        connection.uid = int(connection.wait_for(201).fields[0])
        connection.request("PING", reply=202)       # the server joins the public chat after the 201
        return connection


class NegotiationTest(ExtensionsTestCase):
    def granted(self, server, extension):
        connection = self.connect(server)
        connection.hello()
        connection.negotiate(extension)
        return connection.extension

    def test_answers(self):
        server = self.start_server()
        for extension, expected in (
                ("x1 draft=1", GRANTED),
                ("x1 draft=1 transfers=1", GRANTED + " transfers=1"),
                ("x1 draft=1 transfers=7", GRANTED + " transfers=1"),
                ("x1 draft=1 transfers=99999999999999999999999", GRANTED + " transfers=1"),
                ("x1 draft=1 boards=1 transfers=1 unknown-1=3", GRANTED + " transfers=1"),
                ("x2 draft=1 transfers=1", GRANTED + " transfers=1"),
                ("x99999999999999999999 draft=1", GRANTED),
                ("x1 transfers=1 draft=1", GRANTED + " transfers=1"),
                # What is malformed is no capability, and the first one counts.
                ("x1 draft=1 transfers", GRANTED), ("x1 draft=1 transfers=", GRANTED),
                ("x1 draft=1 transfers=0", GRANTED), ("x1 draft=1 transfers=-1", GRANTED),
                ("x1 draft=1 transfers=1x", GRANTED), ("x1 draft=1 Transfers=1", GRANTED),
                ("x1 draft=1 =1 = transfer=1 transfersx=1", GRANTED),
                ("x1 draft=1 transfers=0 transfers=1", GRANTED),
                ("x1  draft=1   transfers=1 ", GRANTED + " transfers=1")):
            with self.subTest(extension):
                self.assertEqual(expected, self.granted(server, extension))

    def test_no_answer(self):
        server = self.start_server()
        for extension in ("", " ", "x", "x0 draft=1", "x-1 draft=1", "x1a draft=1", "X1 draft=1", "1 draft=1", " x1 draft=1",
                          "draft=1 x1", "y1 draft=1",
                          # The mark of another draft, none, malformed ones and several.
                          "x1", "x1 transfers=1", "x1 draft=2", "x1 draft=0", "x1 draft=01", "x1 draft=", "x1 draft",
                          "x1 draft=1x", "x1 draft=+1", "x1 draft=1 draft=1", "x1 draft=1 draft=2", "x1 draft=1 draft",
                          "x1 draft=1 transfers=1 draft"):
            with self.subTest(extension):
                self.assertIsNone(self.granted(server, extension))

    def test_parameters(self):
        connection = self.extended(self.start_server(), extension=GRANTED + " transfers=1")
        self.assertEqual({"protocol": "1.2", "command": "262144", "text": "65536"}, connection.parameters)

    def test_answer_comes_before_the_login(self):
        connection = self.connect(self.start_server())
        connection.hello()
        for command in (("CLIENT", "Test/1.0 (Test; 1.0; none)", GRANTED), ("NICK", "x"), ("USER", "guest"), ("PASS", "")):
            connection.send(*command)
        codes = [message.code for message in connection.sync()]
        self.assertEqual([210, 201], [code for code in codes if code != 200])

    def test_only_the_first_offer_counts(self):
        server = self.start_server()
        for first, second, expected in ((None, GRANTED, GRANTED), ("x1", GRANTED, None), ("", GRANTED, None),
                                        (GRANTED, "x1 draft=1 transfers=1", GRANTED)):
            with self.subTest(first):
                connection = self.connect(server)
                connection.hello()
                connection.send("CLIENT", "Test/1.0 (Test; 1.0; none)", *([] if first is None else [first]))
                answers = [message.fields[0] for message in connection.sync() if message.code == 210]
                connection.send("CLIENT", "Test/1.0 (Test; 1.0; none)", second)
                answers += [message.fields[0] for message in connection.sync() if message.code == 210]
                self.assertEqual([expected] if expected else [], answers)

    def test_too_early_and_too_late(self):
        server = self.start_server()
        connection = self.connect(server)
        connection.send("CLIENT", "Test/1.0 (Test; 1.0; none)", GRANTED)
        connection.hello()
        self.assertTrue(connection.negotiate())
        late = self.connect(server)
        late.hello()
        late.send("USER", "guest")
        self.assertFalse(late.negotiate())
        self.assertFalse(self.plain(server).negotiate())

    def test_not_with_legacy_tls(self):
        server = self.start_server({"legacy tls": "yes"})
        connection = self.connect(server, context=original_context())
        connection.hello()
        self.assertFalse(connection.negotiate())
        connection.send("@1 PING")
        self.assertEqual(501, connection.wait_for(501).code)
        modern = self.connect(server)
        modern.hello()
        self.assertTrue(modern.negotiate())

    def test_parameters_are_sent_again_at_a_reload(self):
        server = self.start_server()
        waiting = self.connect(server)
        waiting.hello()
        waiting.negotiate(GRANTED)
        connections = {self.extended(server, extension=GRANTED + " transfers=1"): GRANTED + " transfers=1", waiting: GRANTED}
        plain = self.plain(server)
        server.send_signal(signal.SIGHUP)
        for connection, extension in connections.items():
            fields = connection.wait_for(210).fields
            self.assertEqual([extension, "protocol=1.2 command=262144 text=65536"], fields)
        self.assertNotIn(210, [message.code for message in plain.sync()])

    def test_unknown_messages_do_not_reach_plain_sessions(self):
        """All that an extended session causes. The server stops if a message has a number or field that is new."""
        server = self.start_server()
        plain, extended = self.plain(server), self.extended(server, "admin", "secret")
        for command in (("SAY", 1, "hello"), ("ME", 1, "waves"), ("TOPIC", 1, "topic"), ("MSG", plain.uid, "hello"),
                        ("NICK", "other"), ("STATUS", "away"), ("ICON", 3, "aW1hZ2U="), ("POST", "news"), ("BROADCAST", "all"),
                        ("CLEARNEWS",), ("KICK", plain.uid, "bye")):
            self.assertEqual(0, extended.run(*command).code, command)
        fields = {200: 7, 300: 3, 301: 3, 302: 11, 304: 6, 305: 2, 306: 3, 309: 2, 322: 3, 340: 2, 341: 6}
        received = set()
        while True:
            try:
                message = plain.wait_for(*fields)
            except client.ConnectionClosed:
                break
            received.add(message.code)
            self.assertEqual(fields[message.code], len(message.fields), message)
        self.assertLessEqual({300, 301, 302, 304, 305, 306, 309, 322, 341}, received)


class AttributesTest(ExtensionsTestCase):
    def test_members(self):
        server = self.start_server(files={"users": "".join(map(account_line, (
            user_fields("guest"), user_fields("member", "secret"), user_fields("open"))))})
        watcher = self.extended(server)
        for login, password, member in (("member", "secret", "1"), ("open", "", "0"), ("guest", "", "0")):
            for extended in ("0", "1"):
                with self.subTest(login, extended=extended):
                    user = (self.extended if extended == "1" else self.plain)(server, login, password)
                    expected = {"member": member, "extended": extended}
                    joined = watcher.wait_for(302, match=lambda message: message.fields[UID] == str(user.uid))
                    self.assertEqual(expected, joined.attributes)
                    listed = [item for item in watcher.request_list("WHO", 1, item=310, end=311)[0]
                              if item.fields[UID] == str(user.uid)]
                    self.assertEqual([expected], [item.attributes for item in listed])

    def test_guest_with_a_password_is_no_member(self):
        server = self.start_server(files={"users": account_line(user_fields("guest", "secret"))})
        watcher = self.extended(server, "guest", "secret")
        self.assertEqual("0", watcher.run("WHO", 1).messages[0].attributes["member"])

    def test_member_stays_one_until_the_end_of_the_session(self):
        server = self.start_server(member=dict(password="secret"))
        admin, member = self.extended(server, "admin", "secret"), self.extended(server, "member", "secret")
        self.assertEqual(0, admin.run("EDITUSER", *user_fields("member", "")).code)
        users = {item.fields[LOGIN]: item.attributes["member"] for item in member.run("WHO", 1).messages if item.code == 310}
        self.assertEqual("1", users["member"])

    def test_private_chat(self):
        server = self.start_server()
        one, two, plain = self.extended(server), self.extended(server), self.plain(server)
        one.send("PRIVCHAT")
        cid = one.wait_for(330).fields[0]
        for other in (two, plain):
            one.send("INVITE", other.uid, cid)
            other.wait_for(331)
            other.send("JOIN", cid)
            message = one.wait_for(302, match=lambda message: message.fields[CID] == cid)
            self.assertEqual({"member": "0", "extended": str(int(other is two))}, message.attributes)


class AddressesTest(ExtensionsTestCase):
    def start(self, **settings):
        """The guest may see addresses here, somebody else not."""
        return self.start_server({name.replace("_", " "): value for name, value in settings.items()},
                                 other=dict(set_topic=1, get_user_info=0))

    def seen(self, connection, joiner, cid=1):
        """The addresses in the announcement of a user, in the list and with the topic."""
        joined = connection.wait_for(302, match=lambda message: message.fields[UID] == str(joiner.uid))
        items, _ = connection.request_list("WHO", cid, item=310, end=311)
        connection.send("SAY", 1, "x")
        topic = connection.wait_for(341)
        return {joined.fields[IP]} | {item.fields[IP] for item in items} | {topic.fields[3]}, \
               {bool(joined.fields[HOST])} | {bool(item.fields[HOST]) for item in items}

    def test_only_with_the_privilege(self):
        for show in ("no", "yes"):
            server = self.start(show_addresses=show)
            for login in (self.plain, self.extended):
                with self.subTest(show, login=login.__name__):
                    seeing, other = login(server, "guest"), login(server, "other")
                    joiner = login(server, "other")
                    joiner.send("TOPIC", 1, "topic")
                    self.assertEqual(({"127.0.0.1"}, {True}), self.seen(seeing, joiner))
                    expected = ({"127.0.0.1"}, {True}) if show == "yes" else ({""}, {False})
                    self.assertEqual(expected, self.seen(other, joiner))
                    for connection in (seeing, other, joiner):
                        connection.close()

    def test_hidden_from_oneself(self):
        other = self.extended(self.start(), "other")
        self.assertEqual({""}, {item.fields[IP] for item in other.run("WHO", 1).messages if item.code == 310})

    def test_setting_and_privilege_can_change(self):
        server = self.start()
        other, admin = self.plain(server, "other"), self.plain(server, "admin", "secret")

        def addresses():
            return {user["ip"] for user in other.users().values()}

        self.assertEqual({""}, addresses())
        self.reload(server, **{"show addresses": "yes"})
        wait_until(lambda: addresses() == {"127.0.0.1"})
        self.reload(server, **{"show addresses": "no"})
        wait_until(lambda: addresses() == {""})
        admin.exchange("EDITUSER", *user_fields("other", get_user_info=1))
        self.assertEqual({"127.0.0.1"}, addresses())


class StringsTest(ExtensionsTestCase):
    def raw(self, connection, data):
        connection.send_raw(data)
        return [message for message in connection.sync() if message.code != 200]

    def test_invalid_commands_of_plain_sessions(self):
        """Each octet that is not valid becomes U+FFFD, for everybody."""
        server = self.start_server()
        sender = self.plain(server)
        receivers = [sender, self.plain(server), self.extended(server)]
        for data, count in INVALID:
            with self.subTest(data):
                sender.send_raw(b"SAY 1\x1ca" + data + b"b" + EOT)
                for receiver in receivers:
                    self.assertEqual("a" + "\ufffd" * count + "b", receiver.wait_for(300).fields[2])

    def test_invalid_commands_of_extended_sessions(self):
        server = self.start_server()
        sender, receiver = self.extended(server), self.plain(server)
        sender.sync()
        for data, _ in INVALID:
            with self.subTest(data):
                self.assertEqual([(503, ["Syntax Error"])], self.raw(sender, b"SAY 1\x1ca" + data + b"b" + EOT))
                self.assertEqual([(211, ["7", "503"])], self.raw(sender, b"@7 SAY 1\x1ca" + data + b"b" + EOT))
                self.assertEqual([(211, ["8", "503"])], self.raw(sender, b"@8 P" + data + EOT))
        self.assertNotIn(300, [message.code for message in receiver.sync()])

    def test_limits_apply_to_the_replaced_text(self):
        server = self.start_server()
        sender = self.plain(server)
        self.assertEqual([500], [message.code for message in self.raw(sender, b"SAY 1\x1c" + b"\xff" * 30000 + EOT)])
        sender.send_raw(b"POST " + b"\xff" * 200000 + EOT)
        sender.wait_closed()
        self.assertEqual("", server.read("news"))

    def test_stored_data_with_invalid_octets(self):
        """Names of files and the news of an older version."""
        server = self.start_server(files={"news": b"old\xff\x1c2005-01-01T00:00:00+00:00\x1cp\xe4st\x1d"})
        try:
            with open(os.fsencode(server.file()) + b"/b\xe4d", "w"):
                pass
            named = True
        except (OSError, UnicodeDecodeError):
            named = False       # APFS and Windows
        for connection in (self.plain(server), self.extended(server)):
            news, _ = connection.request_list("NEWS", item=320, end=321)
            self.assertEqual(["old\ufffd", "p\ufffdst"], [news[0].fields[0], news[0].fields[2]])
            if named:
                files, _ = connection.request_list("LIST", "/", item=410, end=411)
                self.assertIn("/b\ufffdd", [file.fields[0] for file in files])

    def test_separators_in_names_of_files(self):
        for method, separator in (("live", "\x1c"), ("index", "\x1d")):     # the index leaves out names with FS
            name = "odd%s\x1e\x04name" % separator
            server = self.start_server({"search method": method, "index": "files.index", "index time": 0},
                                       files={"files/" + name: "x"})
            if method == "index":
                server.wait_log("Indexed")
            connection = self.extended(server)
            for command, code in ((("LIST", "/"), 410), (("SEARCH", "name"), 420)):
                with self.subTest(command, method=method):
                    result = connection.run(*command)
                    names = [message.fields[0] for message in result.messages if message.code == code]
                    fields = {len(message.fields) for message in result.messages if message.code == code}
                    self.assertEqual({5}, fields)
                    # Windows has other characters in the place of these.
                    self.assertIn("/" + (system.stored_name(name) if system.WINDOWS else "odd   name"), names)

    def test_forbidden_characters(self):
        server = self.start_server(target=dict(password="secret"))
        admin, plain = self.extended(server, "admin", "secret", client.TAGS_ONLY), self.plain(server)
        texts = [("SAY", 1), ("ME", 1), ("MSG", plain.uid), ("BROADCAST",), ("POST",), ("KICK", 4711), ("BAN", 4711),
                 ("COMMENT", "/readme.txt")]
        lines = [("TOPIC", 1), ("NICK",), ("STATUS",), ("ICON", 1), ("SEARCH",), ("CREATEGROUP",), ("READUSER",)]
        plain.sync()
        for command in texts + lines:
            for character in FORBIDDEN + (() if command in texts else ("\n", "\t")):
                with self.subTest(command, character=character):
                    self.assertEqual(542, admin.run(*command, "a%sb" % character).code)
        self.assertEqual([(542, ["Content Refused"])], self.raw(admin, b"SAY 1\x1ca\x1bb" + EOT))
        self.assertEqual([], [message for message in plain.sync() if message.code != 200])
        for command in texts:
            self.assertIn(admin.run(*command, "a\n\tb").code, (0, 512), command)

    def test_forbidden_characters_before_the_login(self):
        connection = self.connect(self.start_server())
        connection.hello()
        connection.negotiate()
        for command in (("NICK", "a\nb"), ("STATUS", "a\tb"), ("USER", "a\x1bb"), ("CLIENT", "a\rb")):
            self.assertEqual(542, connection.run(*command).code, command)

    def test_empty_texts(self):
        server = self.start_server()
        connection = self.extended(server)
        for command in (("SAY", 1), ("ME", 1), ("MSG", connection.uid)):
            for text in ("", "\n", "\n\n\n"):
                self.assertEqual(542, connection.run(*command, text).code, command)
            self.assertEqual(0, connection.run(*command, " ").code, command)

    def test_limits(self):
        connection = self.extended(self.start_server(), "admin", "secret")
        for command, limit in ((("NICK",), 1024), (("STATUS",), 1024), (("TOPIC", 1), 65536), (("SAY", 1), 65536),
                               (("ME", 1), 65536), (("MSG", connection.uid), 65536)):
            with self.subTest(command):
                self.assertEqual(0, connection.run(*command, "x" * limit).code)
                self.assertEqual(542, connection.run(*command, "x" * (limit + 1)).code)
                self.assertEqual(542, connection.run(*command, "\u00df" * (limit // 2 + 1)).code)

    def test_texts_of_plain_sessions(self):
        """Plain sessions get them as before, extended ones in the allowed form. In names, each control character of ASCII
        is a space for both."""
        server = self.start_server(sender=dict(set_topic=1))
        plain, extended, sender = self.plain(server), self.extended(server), self.plain(server, "sender")
        nick, shown = "a\x85b\u2028c" + "x" * 1100, "a b c" + "x" * 1019
        topic = "one\ntwo\t" + "\u00df" * 32768
        sender.send("NICK", nick)
        sender.send("STATUS", nick)
        sender.send("TOPIC", 1, topic)
        for receiver, nicks, topics in ((plain, nick, topic), (extended, shown, "one two " + "\u00df" * 32764)):
            receiver.wait_for(341, match=lambda message: message.fields[5] == topics)
            item = [item for item in receiver.request_list("WHO", 1, item=310, end=311)[0] if item.fields[LOGIN] == "sender"][0]
            self.assertEqual([nicks, nicks], [item.fields[NICK], item.fields[STATUS]])

    def test_chat_of_plain_sessions(self):
        """Extended sessions get no control characters, and LF for each line end."""
        server = self.start_server()
        plain, extended = self.plain(server), self.extended(server)
        text, shown = "a\x01b\x85c\u2028d\te", "a b c d\te"
        for command, code in (("SAY", 300), ("ME", 301)):
            plain.send(command, 1, text)
            self.assertEqual(text, plain.wait_for(code).fields[2])
            self.assertEqual(shown, extended.wait_for(code).fields[2])
        text = "one\r\ntwo\rthree\nfour\x1b"
        for receiver, expected in ((plain, text), (extended, "one\ntwo\nthree\nfour ")):
            plain.send("MSG", receiver.uid, text)
            self.assertEqual(expected, receiver.wait_for(305).fields[1])

    def test_long_images(self):
        """An extended session never gets a message of more than 131072 octets with attributes."""
        server = self.start_server()
        plain, extended = self.plain(server), self.extended(server)
        for length, shown in ((130000, 130000), (131072, 0)):
            sender = self.plain(server)
            sender.send("ICON", 1, "A" * length)
            sender.sync()
            for receiver, expected in ((plain, length), (extended, shown)):
                item = [item for item in receiver.request_list("WHO", 1, item=310, end=311)[0]
                        if item.fields[UID] == str(sender.uid)][0]
                self.assertEqual(expected, len(item.fields[IMAGE]))
                self.assertEqual("1", item.fields[4])

