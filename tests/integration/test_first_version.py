"""What a client receives that only knows the first capabilities of Wired 1.2, compared as in test_recordings.

The recordings were made with the last server that had no other ones. What was added since must only reach the clients that
ask for it. To record again, use WIRED_RECORD with such a server.
"""

import re

import client
from harness import ALL_PRIVILEGES, account_line, group_fields, user_fields
from test_recordings import RECORD, RecordingsTestCase

EXTENSION = "x1 draft=1 transfers=1 entries=1 style=1 change=1 rights=1 account=1 page=1 boards=1"
SECRET = client.password_hash("secret")
MISSING = 1000000


class FirstVersionTest(RecordingsTestCase):
    settings = {}

    def expected(self, name):
        """Only what clients have to ignore if they don't know it can be there in addition: parameters and rights."""
        text = super().expected(name)
        if RECORD:
            return text
        text = text.replace(" styles=", " lines=100 styles=")
        text = re.sub(r"(?<=effective=)[^\\]*style-text( moderate)?", r"\g<0> react edit-profile", text)
        text = re.sub(r"(read-history .* edit-profile)", r"\1 read-connects", text)
        text = re.sub(r"write-replies( manage-boards)?", r"\g<0> send-pictures", text)
        return text.replace("manage-boards send-pictures", "manage-boards send-pictures change-settings read-events")

    def scenario(self, config=None, **options):
        users = "".join(account_line(user_fields(name, "secret", group)) for name, group in (("anna", ""), ("ben", "friends")))
        return self.recorded(config, files={
            "users": self._default_users() + users,
            "groups": account_line(group_fields("friends", post_news=1)) + account_line(group_fields("new")),
            "news": ""}, **options)

    @staticmethod
    def log_in(recording):
        for name, user, password in (("admin", "admin", "secret"), ("anna", "anna", "secret"), ("guest", "guest", "")):
            recording.login(name, user, password, extension=EXTENSION)
        recording.login("old")

    def test_first_chat(self):
        with self.scenario() as recording:
            self.log_in(recording)
            recording.send("anna", "@1 WHO", 1)
            for number, command in enumerate((("SAY", 1, "Hello"), ("ME", 1, "waves", "style=bold:0,5"), ("SAY", 1, "", ), ("SAY", MISSING, "x"),
                                              ("SAY", 1, "a link", "style=link:2,4,https://example.com/"), ("MSG", 1, "private"),
                                              ("NICK", "Änna"), ("TOPIC", 1, "topic"), ("USERS",)), 2):
                recording.send("anna", "@%d %s" % (number, command[0]), *command[1:])
            recording.send("admin", "@1 TOPIC", 1, "topic", "style=italic:0,5")
            recording.send("guest", "@1 SAY", 1, "guest")
            recording.send("old", "SAY", 1, "old")
            recording.comment("Entries")
            recording.send("anna", "@20 ENTRIES", "c1")
            recording.send("guest", "@2 ENTRIES", "c1")
            recording.send("anna", "@21 ENTRIES", "c1", "limit=1", "before=3")
            recording.send("anna", "@22 EDIT", 1, "Hello!")
            recording.send("anna", "@23 DELETEENTRY", 2)
            recording.send("anna", "@24 DELETEENTRY", 2)
            recording.send("anna", "@25 EDIT", 5, "not mine")
            recording.send("admin", "@2 DELETEENTRY", 5)
            recording.send("anna", "@26 SEEN", "c1", 3)
            recording.send("anna", "@27 MARKERS")
            recording.send("anna", "@28 ENTRIES", "c1")
            recording.comment("Pages")
            recording.send("anna", "@30 PAGE", "Help!")
            recording.send("admin", "@30 PAGES")
            recording.send("anna", "@31 PAGES")
            recording.comment("A later login")
            recording.login("late", "ben", "secret", extension=EXTENSION)

    def test_first_boards(self):
        with self.scenario() as recording:
            self.log_in(recording)
            recording.send("admin", "@1 BOARDS")
            recording.send("admin", "@2 CREATEBOARD", "Board", "about=text")
            recording.send("anna", "@1 BOARDS")
            recording.send("anna", "@2 WRITE", "b2", "First", "title=Topic", "style=bold:0,5")
            recording.send("admin", "@3 WRITE", "t1", "Reply")
            recording.send("anna", "@3 WRITE", "t1", "Reply to a reply", "reply=2")
            recording.send("anna", "@4 ENTRIES", "b2")
            recording.send("anna", "@5 ENTRIES", "t1")
            recording.send("anna", "@6 EDIT", 1, "Changed", "title=Title")
            recording.send("admin", "@4 DELETEENTRY", 2)
            recording.send("guest", "@1 ENTRIES", "t1")
            recording.send("anna", "@7 DELETEENTRY", 3)
            recording.send("anna", "@8 SEEN", "t1", 1)
            recording.send("anna", "@9 MARKERS")
            recording.send("old", "POST", "news")
            recording.send("anna", "@10 NEWS")
            recording.send("anna", "@11 ENTRIES", "b1")
            recording.send("admin", "@5 EDITBOARD", 2, "closed=1")
            recording.send("admin", "@6 DELETEBOARD", 2)

    def test_first_accounts(self):
        with self.scenario({"new accounts": "open", "new accounts group": "new"}) as recording:
            self.log_in(recording)
            for name in ("anna", "guest", "admin", "ben"):
                recording.send("admin", "@1 READUSER", name)
            recording.send("admin", "@2 READGROUP", "friends")
            recording.send("admin", "@3 EDITUSER", *user_fields("anna", "secret", **ALL_PRIVILEGES))
            recording.send("anna", "@1 PRIVILEGES")
            recording.send("admin", "@4 CREATECODE", "note=for you")
            recording.send("admin", "@5 CODES")
            recording.send("anna", "@2 DELETECODE", 1)
            recording.send("anna", "@3 PASSWORD", client.password_hash("wrong"), SECRET)
            recording.comment("Registration")
            recording.connect("new")
            recording.extended.add("new")
            recording.send("new", "HELLO")
            recording.send("new", "CLIENT", "Test/1.0", EXTENSION)
            recording.send("new", "@1 REGISTER", "zoe", SECRET, "text=ignored")
            recording.send("new", "@2 REGISTER", "zoe", SECRET)
            recording.send("new", "USER", "zoe")
            recording.send("new", "@3 PASS", SECRET)
            recording.send("anna", "@4 WHO", 1)

    def test_first_files(self):
        with self.scenario() as recording:
            self.log_in(recording)
            recording.send("admin", "@1 LIST", "/")
            recording.send("admin", "@2 SEARCH", "readme")
            recording.send("admin", "@3 STAT", "/readme.txt")
            recording.send("admin", "@4 MOVE", "/readme.txt", "/moved")
            recording.send("admin", "@5 GET", "/moved", 0)
            recording.download("admin", until={"admin": ["405"]})

    def test_first_unknown(self):
        """Later commands and attributes are as unknown as on the older server."""
        with self.scenario() as recording:
            self.log_in(recording)
            recording.send("anna", "SAY", 1, "text")
            for number, command in enumerate((("REACT", 1, "\N{THUMBS UP SIGN}", 1), ("REACTIONS", 1), ("PROFILE", "anna"), ("SETPROFILE", "text=x"),
                                              ("CONNECTS",), ("NEWFILES", "2026-01-01T00:00:00Z"), ("APPLICATIONS",), ("DECIDE", "x", 1),
                                              ("SAY", 1, "text", "reply=1"), ("ENTRIES", "c1")), 1):
                recording.send("anna", "@%d %s" % (number, command[0]), *command[1:])
                recording.send("anna", *command)
