"""What clients of Wired 1.1 receive, compared byte by byte with recordings in fixtures/recordings.

Nothing new may ever reach these clients. If a recording has to change on purpose, make it again and check what
`git diff` shows:

  WIRED_RECORD=1 WIRED_BIN=/path/to/wired tests/integration/run.py test_recordings

The recordings show addresses to everybody, as Wired 1.1 does. To run the same scenarios with other settings of the
server, derive a class from RecordingsTest with these `settings`, like those at the end. Where a setting changes
messages on purpose, it overrides expected(). These classes never write recordings.
"""

import contextlib
import difflib
import os
import re
import signal

import client
from harness import (ALL_PRIVILEGES, DaemonTestCase, HERE, REPOSITORY, account_line, group_fields, privilege_fields,
                     user_fields)
from recording import Recording

RECORDINGS = os.path.join(HERE, "fixtures", "recordings")
RECORD = bool(os.environ.get("WIRED_RECORD"))
SOURCES = os.path.join(REPOSITORY, "wired", "wired")
UNICODE = "Grüße 你好 \U0001f600"
MISSING = 4711
MEGABYTE = 1024 * 1024
LINES = "one\r\ntwo\n\n{three} \\x04"
OLD_NEWS = "Old\x1c2008-01-02T03:04:05+01:00\x1cfirst line\nsecond line\x1dOlder\x1c2007-01-02T03:04:05Z\x1c" + UNICODE

# All commands with arguments that are fine, for those who may not use them or have to log in first.
COMMANDS = (
    ("BAN", MISSING, "reason"), ("BANNER",), ("BROADCAST", "text"), ("CLEARNEWS",), ("CLIENT", "Test/1.0"),
    ("COMMENT", "/readme.txt", "comment"), ("CREATEGROUP", "group"), ("CREATEUSER", "user"), ("DECLINE", MISSING),
    ("DELETE", "/readme.txt"), ("DELETEGROUP", "group"), ("DELETEUSER", "user"), ("EDITGROUP", "group"),
    ("EDITUSER", "user"), ("FOLDER", "/new"), ("GET", "/readme.txt", 0), ("GROUPS",), ("ICON", 0), ("INFO", 1),
    ("INVITE", 1, MISSING), ("JOIN", MISSING), ("KICK", MISSING, "reason"), ("LEAVE", MISSING), ("LIST", "/"),
    ("LISTRECURSIVE", "/"), ("ME", MISSING, "text"), ("MOVE", "/readme.txt", "/moved.txt"), ("MSG", MISSING, "text"),
    ("NEWS",), ("NICK", "nick"), ("PING",), ("POST", "text"), ("PRIVILEGES",),
    ("PUT", "/new.txt", 1, client.file_checksum(b"x")), ("READGROUP", "group"), ("READUSER", "guest"),
    ("SAY", MISSING, "text"), ("SEARCH", "readme"), ("STAT", "/readme.txt"), ("STATUS", "status"), ("TOPIC", 1, "topic"),
    ("TYPE", "/folder", 2), ("USERS",), ("WHO", MISSING))


def read_source(name):
    with open(os.path.join(SOURCES, name), encoding="utf-8") as file:
        return file.read()


class RecordingsTestCase(DaemonTestCase):
    settings = {"show addresses": "yes"}

    @contextlib.contextmanager
    def recorded(self, config=None, files=None, **accounts):
        """Start a server for a scenario, and compare what its clients have received."""
        name = self._testMethodName.removeprefix("test_")
        server = self.start_server({**(config or {}), **self.settings}, files=files, **accounts)
        recording = Recording(server)
        self.addCleanup(recording.close)
        yield recording
        server.check()

        if RECORD:
            with open(self.path(name), "w", encoding="ascii") as file:
                file.write(recording.text)
        difference = "\n".join(difflib.unified_diff(
            self.expected(name).splitlines(), recording.text.splitlines(), "recording", "received", lineterm=""))
        if difference:
            self.fail("old clients do not receive the same as in %s\n%s" % (self.path(name), difference))

    @staticmethod
    def path(name):
        return os.path.join(RECORDINGS, name + ".txt")

    def expected(self, name):
        with open(self.path(name), encoding="ascii") as file:
            return file.read()


class RecordingsTest(RecordingsTestCase):
    def setUp(self):
        super().setUp()
        if RECORD and type(self) is not RecordingsTest:
            self.skipTest("only the scenarios without other settings are recorded")

    # Login

    def test_login(self):
        member = dict(password="pässword", group="group", files="/folder", download=1)
        with self.recorded({"banner": "banner.png"}, member=member, files={
                "banner.png": bytes(range(256)),
                "groups": account_line(group_fields("group", broadcast=1, upload=1, set_topic=1, download_speed=1000,
                                                    upload_limit=4294967295))}) as recording:
            recording.comment("Before the handshake, all commands but PING are ignored")
            recording.connect("early")
            for command in COMMANDS:
                recording.send("early", *command)
            recording.send("early", "HELLO")
            recording.comment("After the handshake, only those that describe the client have an effect")
            for command in COMMANDS:
                recording.send("early", *command)
            recording.send("early", "HELLO")

            recording.comment("A guest without a name")
            recording.connect("guest")
            recording.send("guest", "HELLO")
            recording.send("guest", "USER", "guest")
            recording.send("guest", "NEWS")
            recording.send("guest", "PASS", "")
            recording.send("guest", "WHO", 1)
            recording.send("guest", "PRIVILEGES")
            recording.send("guest", "BANNER")
            recording.send("guest", "PING")

            recording.comment("A member, with everything that others see")
            recording.connect("member")
            recording.send("member", "HELLO")
            recording.send("member", "NICK", UNICODE)
            recording.send("member", "CLIENT", "Wired Client/1.5 (Mac OS X; 10.6; i386)")
            recording.send("member", "ICON", 42, "aW1hZ2U=")
            recording.send("member", "STATUS", UNICODE)
            recording.send("member", "USER", "member")
            recording.send("member", "PASS", client.password_hash("wrong"))
            recording.send("member", "PASS", client.password_hash("pässword"))
            recording.send("member", "PRIVILEGES")
            recording.send("member", "WHO", 1)

            recording.comment("The administrator")
            recording.login("admin", "admin", "secret")
            recording.send("admin", "PRIVILEGES")
            recording.send("admin", "WHO", 1)

            recording.comment("Once logged in, the commands of a login are ignored")
            for command in (("HELLO",), ("CLIENT", "Other/1.0"), ("USER", "guest"), ("PASS", "")):
                recording.send("admin", *command)

            recording.comment("Leaving")
            recording.disconnect("early")
            recording.disconnect("guest", until={"member": ["303"], "admin": ["303"]})

    def test_refused_login(self):
        with self.recorded() as recording:
            recording.connect("stranger")
            recording.send("stranger", "HELLO")
            recording.send("stranger", "USER", "nobody")
            for _ in range(4):
                recording.send("stranger", "PASS", "")
            recording.comment("After 5 failures")
            recording.send("stranger", "PASS", "", closes=["stranger"])
            recording.connect("other")
            recording.send("other", "HELLO")
            recording.send("other", "USER", "admin")
            recording.send("other", "PASS", client.password_hash("secret"), closes=["other"])

    # Chat

    def test_chat(self):
        with self.recorded() as recording:
            recording.login("admin", "admin", "secret")
            recording.login("guest", status="away")
            for command in ("SAY", "ME"):
                recording.send("guest", command, 1, UNICODE)
                recording.send("admin", command, 1, LINES)
                recording.send("admin", command, 1, "")
                recording.send("admin", command, MISSING, "text")
                recording.send("admin", command, 1, "x" * 65537)
            recording.send("guest", "MSG", 1, UNICODE + "\nline 2")
            recording.send("admin", "MSG", 2, "answer")
            recording.send("admin", "MSG", 1, "to myself")
            recording.send("admin", "MSG", MISSING, "text")
            recording.send("admin", "MSG", 2, "x" * 65537)
            recording.send("admin", "BROADCAST", LINES)

            recording.comment("Topic, which is also sent after a login")
            recording.send("admin", "TOPIC", 1, UNICODE)
            recording.login("late")
            recording.send("admin", "TOPIC", 1, "line 1\nline 2")
            recording.send("admin", "TOPIC", 1, "")

            recording.comment("Changes of a user")
            for command in (("NICK", UNICODE), ("STATUS", UNICODE), ("ICON", 7), ("ICON", 7, "bmV3"), ("ICON", 8, "bmV3"),
                            ("ICON", 7, "")):
                recording.send("guest", *command)
                recording.send("guest", *command)
            recording.send("late", "WHO", 1)
            recording.disconnect("guest", until={"admin": ["303"], "late": ["303"]})

    def test_private_chat(self):
        with self.recorded() as recording:
            for name in ("guest", "friend", "outsider"):
                recording.login(name)
            chat = recording.private_chat("guest")
            recording.send("guest", "INVITE", 2, chat)
            recording.send("guest", "INVITE", 3, chat)
            recording.send("guest", "INVITE", 1, chat)
            recording.send("guest", "INVITE", MISSING, chat)
            recording.send("outsider", "DECLINE", chat)
            recording.send("friend", "JOIN", chat)
            recording.send("friend", "JOIN", chat)
            recording.send("friend", "DECLINE", chat)
            recording.send("friend", "SAY", chat, LINES)
            recording.send("guest", "ME", chat, UNICODE)
            recording.send("guest", "TOPIC", chat, UNICODE)
            recording.send("guest", "WHO", chat)

            recording.comment("Those who are not in the chat")
            for command in (("SAY", chat, "text"), ("ME", chat, "text"), ("WHO", chat), ("TOPIC", chat, "text"),
                            ("INVITE", 1, chat), ("LEAVE", chat)):
                recording.send("outsider", *command)

            recording.comment("The topic is sent after joining")
            recording.send("friend", "LEAVE", chat)
            recording.send("friend", "JOIN", chat)
            recording.send("friend", "LEAVE", chat)
            recording.send("friend", "LEAVE", 1)

            recording.comment("The limit of private chats")
            for _ in range(16):
                recording.send("guest", "PRIVCHAT")
            recording.send("guest", "LEAVE", chat)
            recording.send("friend", "JOIN", chat)

    def test_idle(self):
        """The server only looks for idle users once a minute."""
        with self.recorded({"idle time": 1}) as recording:
            recording.login("guest")
            recording.login("admin", "admin", "secret")
            recording.wait("After a while", until={"guest": ["304", "304"], "admin": ["304", "304"]}, timeout=90)
            recording.send("guest", "WHO", 1)
            recording.send("guest", "INFO", 2)
            recording.send("admin", "NICK", "active")
            recording.send("guest", "WHO", 1)

    # News

    def test_news(self):
        with self.recorded({"news limit": 4}, files={"news": OLD_NEWS}) as recording:
            recording.login("guest")
            recording.login("admin", "admin", "secret")
            recording.send("guest", "NEWS")
            for text in (UNICODE, LINES, "a separator \x1d does not begin another post"):
                recording.send("guest", "POST", text)
            recording.send("guest", "NEWS")
            recording.send("admin", "CLEARNEWS")
            recording.send("guest", "NEWS")
            recording.send("admin", "POST", "")
            recording.send("guest", "NEWS")

    # Files

    def test_files(self):
        files = {"files/" + UNICODE + ".txt": "text", "files/empty": "", "files/folder/new.WiredTransfer": "part"}
        with self.recorded(files=files) as recording:
            recording.login("guest")
            recording.login("admin", "admin", "secret")
            for name in ("guest", "admin"):
                for path in ("/", "/folder", "/folder/deep/", "/Uploads", "/Drop Box", "/missing", "/readme.txt", "/../"):
                    recording.send(name, "LIST", path)
                recording.send(name, "LISTRECURSIVE", "/")
                for path in ("/", "/folder", "/readme.txt", "/empty", "/Uploads", "/Drop Box", "/Drop Box/dropped.txt",
                             "/" + UNICODE + ".txt", "/missing", "/../users"):
                    recording.send(name, "STAT", path)

            recording.comment("Changes")
            for command in (
                    ("COMMENT", "/readme.txt", LINES), ("COMMENT", "/missing", "comment"), ("STAT", "/readme.txt"),
                    ("FOLDER", "/new"), ("FOLDER", "/new"), ("FOLDER", "/missing/new"), ("FOLDER", "/Uploads/new"),
                    ("FOLDER", "/Drop Box/new"), ("TYPE", "/new", 2), ("TYPE", "/new", 3), ("TYPE", "/new", 4),
                    ("TYPE", "/missing", 2), ("LIST", "/"), ("LIST", "/Drop Box"), ("TYPE", "/new", 1), ("LIST", "/"),
                    ("MOVE", "/readme.txt", "/new/moved.txt"), ("STAT", "/new/moved.txt"), ("STAT", "/readme.txt"),
                    ("MOVE", "/missing", "/other"), ("MOVE", "/empty", "/new"), ("MOVE", "/empty", "/missing/empty"),
                    ("MOVE", "/", "/new/root"), ("LISTRECURSIVE", "/new"), ("DELETE", "/new"), ("DELETE", "/new"),
                    ("DELETE", "/"), ("LIST", "/")):
                recording.send("admin", *command)
            for command in (("FOLDER", "/Uploads/guest"), ("FOLDER", "/Drop Box/guest"), ("FOLDER", "/folder/guest"),
                            ("LIST", "/Uploads")):
                recording.send("guest", *command)

    def test_search(self):
        """The server sends results in the order of the disk, so each has to be the only one or inside the one before."""
        with self.recorded(files={"files/folder/deep/" + UNICODE: "text"}) as recording:
            recording.login("guest")
            recording.login("admin", "admin", "secret")
            for query in ("README", "missing", "Grüße", "drop", "dropped", "Uploads", "folder", ""):
                recording.send("guest", "SEARCH", query)
                if query:
                    recording.send("admin", "SEARCH", query)

    def test_index(self):
        """An index that is new enough is used at the start, so that no announcement of another one comes at any time."""
        index = "".join("\x1c".join(fields) + "\n" for fields in (
            ("readme.txt", "/readme.txt", "0", "13", "2008-01-02T03:04:05+01:00", "2008-01-02T03:04:05+01:00"),
            ("Drop Box", "/Drop Box", "3", "0", "2008-01-02T03:04:05+01:00", "2008-01-02T03:04:05+01:00"),
            ("read", "/folder/read", "0", "5", "2008-01-02T03:04:05Z", "2008-01-02T03:04:05Z")))
        config = {"index": "files.index", "index time": 3600, "search method": "index"}
        with self.recorded(config, files={"files.index": index + "/\x1c3\x1c31\n"}) as recording:
            recording.login("guest")
            for query in ("read", "drop", "missing"):
                recording.send("guest", "SEARCH", query)
            recording.comment("A new index")
            recording.signal(signal.SIGUSR2, until={"guest": ["200"]})
            recording.send("guest", "SEARCH", "read")

    # Transfers

    def test_transfers(self):
        half = b"x" * 5000
        files = {"files/Uploads/part.WiredTransfer": half, "files/Uploads/large.WiredTransfer": bytes(MEGABYTE)}
        with self.recorded(files=files) as recording:
            recording.login("guest")
            recording.login("admin", "admin", "secret")

            recording.comment("Downloads")
            for offset in (0, 7, 13):
                recording.send("guest", "GET", "/readme.txt", offset)
                recording.download("guest")
            for path in ("/missing", "/folder", "/../users", "/Drop Box/dropped.txt"):
                recording.send("guest", "GET", path, 0)
            recording.send("admin", "GET", "/Drop Box/dropped.txt", 0)
            recording.download("admin")

            recording.comment("Uploads")
            for path, data in (("/Uploads/new.txt", UNICODE.encode()), ("/Drop Box/new.txt", b"new"), ("/Uploads/empty", b"")):
                recording.send("guest", "PUT", path, len(data), client.file_checksum(data))
                recording.upload("guest", data)
            recording.send("guest", "PUT", "/Uploads/part", 5003, client.file_checksum(half + b"end"))
            recording.upload("guest", b"end")
            recording.send("guest", "LIST", "/Uploads")
            recording.comment("Refused uploads")
            for command in (("/Uploads/part", 1, client.file_checksum(b"x")),
                            ("/Uploads/large", 2 * MEGABYTE, client.file_checksum(b"other")),
                            ("/folder/new.txt", 1, client.file_checksum(b"x")),
                            ("/Uploads/missing/new.txt", 1, client.file_checksum(b"x")),
                            ("/Uploads/..", 1, client.file_checksum(b"x"))):
                recording.send("guest", "PUT", *command)
            recording.send("admin", "PUT", "/folder/new.txt", 1, client.file_checksum(b"x"))
            recording.upload("admin", b"x")

            recording.comment("A transfer that nobody has asked for")
            recording.keys["guest"] = "0" * 40
            recording.download("guest")

    def test_transfer_queue(self):
        files = {"files/%s" % name: name * 3 for name in "abc"}
        with self.recorded({"client downloads": 1, "total downloads": 1, "client uploads": 1}, files=files) as recording:
            recording.login("guest")
            recording.login("other")
            recording.send("guest", "GET", "/a", 0)
            recording.send("guest", "GET", "/b", 0)
            recording.send("other", "GET", "/c", 0)
            recording.download("guest", until={"guest": ["400"], "other": ["401"]})
            recording.download("guest", until={"other": ["400"]})
            recording.download("other")

            recording.comment("The limit of the queue")
            for _ in range(101):
                recording.send("guest", "GET", "/a", 0)

    def test_info(self):
        files = {"files/Uploads/one.WiredTransfer": "x" * 1000, "files/Drop Box/two.WiredTransfer": "x" * 200,
                 "files/large": bytes(MEGABYTE)}
        with self.recorded(files=files, slow={"download": 1, "upload": 1, "download_speed": 1}) as recording:
            recording.login("guest", status=UNICODE)
            recording.login("admin", "admin", "secret")
            recording.login("slow", "slow")
            recording.send("slow", "ICON", 42, "aW1hZ2U=")
            for name in ("guest", "slow"):
                recording.send(name, "INFO", 1)
                recording.send(name, "INFO", 2)
            recording.send("guest", "INFO", MISSING)

            recording.comment("Two uploads that have not sent anything new, and a download")
            for path, size in (("/Uploads/one", 2000), ("/Drop Box/two", 500)):
                recording.send("slow", "PUT", path, size, client.file_checksum(b"x"))
                self.addCleanup(recording.start_transfer("slow").close)
            recording.server.wait_log("Receiving ", 2)
            recording.send("slow", "GET", "/large", 0)
            transfer = recording.start_transfer("slow")
            self.addCleanup(transfer.close)
            recording.server.wait_log("Sending ")
            recording.wait_transferred("guest", 3, 8192)
            recording.send("admin", "INFO", 3)
            recording.send("guest", "INFO", 3)

    # Accounts

    def test_accounts(self):
        files = {"groups": account_line(group_fields("group", download=1) + ["/folder"])}
        member = dict(password="secret", group="group", files="/folder", download=1)
        with self.recorded(files=files, member=member, unused=dict(upload=1)) as recording:
            recording.login("admin", "admin", "secret")
            recording.login("member", "member", "secret")
            for command in (("USERS",), ("GROUPS",), ("READUSER", "admin"), ("READUSER", "guest"), ("READUSER", "member"),
                            ("READUSER", "missing"), ("READGROUP", "group"), ("READGROUP", "missing")):
                recording.send("admin", *command)

            recording.comment("New accounts")
            limits = dict(download_speed=1, upload_speed=2, download_limit=3, upload_limit=4294967295)
            for command, fields in (
                    ("CREATEUSER", user_fields(UNICODE, "secret", "group", **limits)),
                    ("CREATEUSER", user_fields("guest")), ("CREATEUSER", user_fields("with:colon")),
                    ("CREATEUSER", user_fields("")), ("CREATEUSER", ["short"]),
                    ("CREATEGROUP", group_fields("staff", **ALL_PRIVILEGES)), ("CREATEGROUP", group_fields("group")),
                    ("CREATEGROUP", group_fields("#comment"))):
                recording.send("admin", command, *fields)
            for command in (("USERS",), ("GROUPS",), ("READUSER", UNICODE), ("READUSER", "short"), ("READGROUP", "staff")):
                recording.send("admin", *command)

            recording.comment("Changes, which the users of the account are told")
            for command in (
                    ("EDITGROUP", *group_fields("group", upload=1, **limits)),
                    ("EDITUSER", *user_fields("member", "", "staff")),
                    ("EDITUSER", *user_fields("member", "", "", kick_users=1)),
                    ("EDITUSER", "member", "*" * 40, "", *privilege_fields({"set_topic": 1})),
                    ("EDITUSER", *user_fields("member", "other", "staff")),
                    ("EDITUSER", *user_fields("missing")), ("EDITGROUP", *group_fields("missing")),
                    ("READUSER", "member"), ("DELETEGROUP", "staff"), ("DELETEGROUP", "staff"),
                    ("DELETEUSER", "unused"), ("DELETEUSER", "unused")):
                recording.send("admin", *command)

            recording.comment("A user whose account is deleted is disconnected")
            recording.send("admin", "DELETEUSER", "member", until={"admin": ["303"]}, closes=["member"])
            recording.send("admin", "WHO", 1)

    def test_accounts_without_all_privileges(self):
        files = {"groups": account_line(group_fields("group", ban_users=1))}
        limited = dict(create_accounts=1, edit_accounts=1, delete_accounts=1, download=1, download_speed=1000)
        with self.recorded(files=files, limited=limited, member={"group": "group"},
                           powerful={"group": "group", "kick_users": 1}) as recording:
            recording.login("limited", "limited")
            for command in (
                    ("CREATEUSER", *user_fields("new", broadcast=1)), ("CREATEUSER", *user_fields("new", download=1)),
                    ("CREATEUSER", *user_fields("new", download=1, download_speed=1000)),
                    ("CREATEUSER", *user_fields("other", group="group")), ("CREATEGROUP", *group_fields("new", upload=1)),
                    ("EDITUSER", *user_fields("new", elevate_privileges=1)), ("EDITUSER", *user_fields("new", group="group")),
                    ("EDITGROUP", *group_fields("group", ban_users=1)), ("DELETEGROUP", "group"), ("USERS",), ("GROUPS",)):
                recording.send("limited", *command)

    # Moderation

    def test_kick(self):
        with self.recorded(moderator=dict(kick_users=1), protected=dict(cannot_be_kicked=1)) as recording:
            recording.login("moderator", "moderator")
            recording.login("protected", "protected")
            recording.login("guest")
            recording.send("moderator", "KICK", 2, "reason")
            recording.send("moderator", "KICK", MISSING, "reason")
            recording.send("moderator", "KICK", 3, UNICODE, closes=["guest"])
            recording.login("guest")

    def test_ban(self):
        with self.recorded(self.BOTH_ADDRESSES, moderator=dict(ban_users=1), protected=dict(cannot_be_kicked=1)) as recording:
            recording.login("moderator", "moderator", ends=self.OTHER_ADDRESS)
            recording.login("protected", "protected")
            recording.login("guest")
            recording.send("moderator", "BAN", 2, "reason")
            recording.send("moderator", "BAN", MISSING, "reason")
            recording.send("moderator", "BAN", 3, UNICODE, closes=["guest"])
            recording.connect("banned")
            recording.send("banned", "HELLO", closes=["banned"])

    def test_ban_from_the_same_address(self):
        with self.recorded(moderator=dict(ban_users=1)) as recording:
            recording.login("moderator", "moderator")
            recording.login("other")
            recording.login("guest")
            recording.send("moderator", "BAN", 3, "reason", closes=["guest"])
            recording.login("guest")

    # Errors

    def test_errors(self):
        with self.recorded(nobody={}) as recording:
            recording.login("nobody", "nobody")
            recording.comment("Without any privileges")
            for command in COMMANDS:
                recording.send("nobody", *command)
            recording.comment("Without arguments")
            recording.login("admin", "admin", "secret")
            for command in COMMANDS:
                if len(command) > 1:
                    recording.send("admin", *command[:-1])
            recording.comment("Unknown commands")
            for command in ("", "UNKNOWN", "SAY\x1c1", "say"):
                recording.send("admin", command)
            recording.send("admin", "UNKNOWN", 1, 2)
            recording.send("admin", "ping")

    # The recordings themselves

    def test_everything_is_recorded(self):
        """All commands and messages of Wired 1.1."""
        if RECORD:
            self.skipTest("the recordings are being made")
        text = "".join(self.expected(name.removesuffix(".txt")) for name in os.listdir(RECORDINGS))
        commands = set(re.findall(r'^ \{ "([A-Z]+)",\n.*\bwd_cmd_\w+ \},$', read_source("commands.c"), re.MULTILINE))
        self.assertGreater(len(commands), 40)
        self.assertEqual(commands, commands & set(re.findall(r"^> \w+: ([A-Z]+)", text, re.MULTILINE)))
        codes = set(re.findall(r"^\t\{ (\d{3}),", read_source("protocol.c"), re.MULTILINE))
        self.assertGreater(len(codes), 40)
        self.assertEqual(codes, codes & set(re.findall(r"^< \w+: (\d+) ", text, re.MULTILINE)))


class LegacyTLSRecordingsTest(RecordingsTest):
    """The setting is only about clients that offer nothing newer."""

    settings = {**RecordingsTest.settings, "legacy tls": "yes"}


class HiddenAddressesRecordingsTest(RecordingsTest):
    """Without the setting, only those with a privilege see addresses. Nothing else is different."""

    settings = {}
    ADDRESSES = {"302": (7, 8), "310": (7, 8), "341": (3,)}

    def expected(self, name):
        lines = []
        shown = {}
        for line in super().expected(name).splitlines(keepends=True):
            who, _, rest = line[2:].partition(": ")
            code, _, fields = rest.partition(" ")
            if line.startswith("> ") and code == "USER":
                shown[who] = fields in ("admin\\x04\n", "guest\\x04\n")
            elif line.startswith("< ") and code == "602":
                shown[who] = fields.startswith("1")
            elif line.startswith("< ") and code in self.ADDRESSES and not shown[who]:
                fields = fields.split("\\x1c")
                for index in self.ADDRESSES[code]:
                    fields[index] = ""
                line = "< %s: %s %s" % (who, code, "\\x1c".join(fields))
            lines.append(line)
        return "".join(lines)
