"""What a server for Wired 1.2 knows about rights, invitation codes, new accounts and pages, for an Extension in server.py."""

import datetime
import re
import secrets
import threading
import time

import client
import harness

ALWAYS = lambda privileges, is_member: True
MEMBERS = lambda privileges, is_member: is_member
RIGHTS = {
    "invite": lambda privileges, _: privileges["create_accounts"],
    "approve-accounts": lambda privileges, _: privileges["create_accounts"],
    "change-password": ALWAYS,
    "page-sysop": ALWAYS,
    "answer-pages": lambda privileges, _: privileges["kick_users"] or privileges["ban_users"],
    "read-history": MEMBERS,
    "read-latest": ALWAYS,
    "style-text": ALWAYS,
    "moderate": lambda privileges, _: privileges["clear_news"],
    "read-boards": ALWAYS,
    "start-topics": MEMBERS,
    "write-replies": MEMBERS,
    "manage-boards": lambda privileges, _: privileges["edit_accounts"],
}
FLAGS = [name for name in harness.PRIVILEGES if name not in harness.LIMITS]
NO_PASSWORDS = ("", client.password_hash(""))
SETTING = re.compile(r"([a-z-]+)=([01]?)")
LOGIN = re.compile(r"[A-Za-z0-9._-]{1,32}")
LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
WEEK = 7 * 24 * 3600


def date(seconds=None):
    zone = time.strftime("%z", time.localtime(seconds))
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(seconds)) + zone[:3] + ":" + zone[3:]


def parse(rights):
    """The settings in the attribute of a command, which are empty for those to derive, or None if the format is wrong."""
    matches = [SETTING.fullmatch(part) for part in rights.split(" ")] if rights else []
    settings = {match[1]: match[2] for match in matches if match}
    return settings if len(settings) == len(matches) else None


class Account:
    def __init__(self, kind, fields):
        """The fields are those of a 600 or 601, or of the command that creates the account."""
        self.kind, self.name = kind, fields[0]
        self.password, self.group = fields[1:3] if kind == "user" else ("", "")
        self.fields = fields[:3 + len(harness.PRIVILEGES)] if kind == "user" else fields[:1 + len(harness.PRIVILEGES)]
        values = self.fields[-len(harness.PRIVILEGES):]
        self.privileges = {name: value not in ("", "0") for name, value in zip(harness.PRIVILEGES, values)}
        self.is_member = kind == "group" or self.name != "guest" and self.password not in NO_PASSWORDS

    @property
    def key(self):
        return self.kind, self.name

    def exceeds(self, other):
        return any(self.privileges[name] and not other.privileges[name] for name in FLAGS)


class Administration:
    """The accounts of a wired, which it reads and changes with a connection of its own."""

    GROUP = "newcomers"
    PASSWORDS_PER_HOUR = PAGES_PER_HOUR = REGISTRATIONS_PER_HOUR = 3
    CODES_PER_DAY = WRONG_CODES = 5
    PAGES_PER_SENDER = 2

    def __init__(self, server, mode):
        self.server = server
        self.mode = mode
        self.lock = threading.RLock()
        self.connection = server.connect().login("admin", "secret", nick="Harbor")
        self.settings = {}      # rights that were set, by the key of the account
        self.inviters = {}      # by login
        self.codes = {}         # by number
        self.pages = {}
        self.last = 0
        self.uses = {}          # how often something was done, for the limits

    def number(self):
        self.last += 1
        return self.last

    def is_over_limit(self, kind, user, limit):
        return self.uses.get((kind, user), 0) >= limit

    def count(self, kind, user):
        self.uses[kind, user] = self.uses.get((kind, user), 0) + 1

    # Accounts

    def read(self, kind, name):
        with self.lock:
            code, command = (600, "READUSER") if kind == "user" else (601, "READGROUP")
            replies = self.connection.exchange(command, name) if name else []
            return next((Account(kind, reply.fields) for reply in replies if reply.code == code), None)

    def logins(self):
        with self.lock:
            return [reply.fields[0] for reply in self.connection.exchange("USERS") if reply.code == 610]

    def news(self):
        """Nick, time and text of the posts, the latest first."""
        with self.lock:
            return [reply.fields for reply in self.connection.exchange("NEWS") if reply.code == 320]

    def write(self, command, fields):
        with self.lock:
            return not any(reply.code >= 500 and reply.code < 600 for reply in self.connection.exchange(command, *fields))

    def effective(self, account, is_member=None, settings=None):
        """The rights of the account itself."""
        settings = self.settings.get(account.key, {}) if settings is None else settings
        is_member = account.is_member if is_member is None else is_member
        return [name for name, derive in RIGHTS.items() if (settings[name] == "1" if name in settings else derive(account.privileges, is_member))]

    def session_account(self, session):
        """Whose privileges and rights count for the session."""
        account = self.read("user", session.login)
        return account and (self.read("group", account.group) or account)

    def rights(self, session):
        account = self.session_account(session)
        return self.effective(account, session.is_member) if account else []

    def attributes(self, kind, name, session):
        """What a session gets behind the fields of an account."""
        account = self.read(kind, name)
        attributes = []
        if account and "rights" in session.capabilities:
            settings = self.settings.get(account.key, {})
            attributes += ["rights=" + " ".join("%s=%s" % setting for setting in settings.items()), "effective=" + " ".join(self.effective(account))]
        if kind == "user" and name in self.inviters and "account" in session.capabilities:
            attributes.append("inviter=" + self.inviters[name])
        return attributes

    def check(self, session, account, rights):
        """Returns the error for a changed account, and the settings that it would have."""
        changes = parse(rights)
        if changes is None:
            return 542, None
        old = self.read(*account.key)
        settings = dict(self.settings.get(account.key, {}) if old else {})
        for name, value in changes.items():
            settings.pop(name, None)
            if value:
                settings[name] = value
        user = self.session_account(session)
        if user.privileges["elevate_privileges"]:
            return 0, settings
        before = self.effective(old) if old else []
        for name in self.effective(account, settings=settings):
            if name in session.rights:
                continue
            if name in settings or name in before:
                return 516, None
            settings[name] = "0"
        group = self.read("group", account.group)
        if account.exceeds(user) or group and (group.exceeds(user) or set(self.effective(group)) - set(session.rights)):
            return 516, None
        return 0, settings

    def delete(self, kind, name):
        self.settings.pop((kind, name), None)
        if kind == "user":
            self.inviters.pop(name, None)
            self.codes = {number: code for number, code in self.codes.items() if code["creator"] != name}

    # Registration

    def valid_codes(self):
        """The codes whose creators still have the right."""
        creators = {}
        for name in {code["creator"] for code in self.codes.values()}:
            account = self.read("user", name)
            source = account and (self.read("group", account.group) or account)
            creators[name] = source and "invite" in self.effective(source, account.is_member)
        return {number: code for number, code in self.codes.items() if code["expires"] > time.time() and creators[code["creator"]]}

    def register(self, login, password, options):
        """Returns the fields of the 211 behind the tag."""
        if self.mode == "off":
            return [544]
        if self.is_over_limit("register", None, self.REGISTRATIONS_PER_HOUR) or self.is_over_limit("wrong code", None, self.WRONG_CODES):
            return [541, "retry=3600"]
        if not LOGIN.fullmatch(login) or password in NO_PASSWORDS:
            return [542]
        code = options.get("code")
        number = next((number for number, each in self.valid_codes().items() if each["code"] == (code or "").upper()), None)
        if number is None and (code is not None or self.mode == "invite"):
            self.count("wrong code", None)
            return [543]
        if login.lower() in ["guest", "admin"] + [name.lower() for name in self.logins()]:
            return [514]
        if not self.write("CREATEUSER", [login, password, self.GROUP] + ["0"] * len(harness.PRIVILEGES)):
            return [500]
        self.count("register", None)
        if number is not None:
            self.inviters[login] = self.codes.pop(number)["creator"]
        return [0]

    def change_password(self, login, old, new):
        if self.is_over_limit("password", login, self.PASSWORDS_PER_HOUR):
            return [541, "retry=3600"]
        if new in NO_PASSWORDS:
            return [542]
        with self.server.connect() as connection:
            connection.hello()
            for command, value in (("NICK", login), ("CLIENT", "Test/1.0"), ("USER", login), ("PASS", old)):
                connection.send(command, value)
            if connection.wait_for(201, 510).code == 510:
                return [510]
        self.count("password", login)
        fields = self.read("user", login).fields
        return [0 if self.write("EDITUSER", fields[:1] + [new] + fields[2:]) else 500]

    # Codes

    def create_code(self, creator, options):
        if self.mode == "off":
            return None, 544
        if self.is_over_limit("code", creator, self.CODES_PER_DAY):
            return None, 541
        note = options.get("note", "")
        try:
            expires = datetime.datetime.fromisoformat(options["expires"]).timestamp() if "expires" in options else time.time() + WEEK
        except ValueError:
            return None, 542
        if len(client.encode(note)) > 200 or expires <= time.time():
            return None, 542
        self.count("code", creator)
        number = self.number()
        self.codes[number] = {"creator": creator, "created": time.time(), "expires": expires, "note": note,
                              "code": "".join(secrets.choice(LETTERS) for _ in range(16))}
        return number, 0

    def code_fields(self, number):
        code = self.codes[number]
        return [number, code["creator"], date(code["created"]), date(code["expires"])] + (["note=" + code["note"]] if code["note"] else [])

    # Pages

    def store_page(self, session, text):
        if sum(page["session"] is session for page in self.pages.values()) >= self.PAGES_PER_SENDER:
            return False
        self.pages[self.number()] = {"session": session, "fields": [date(), session.nick, session.login, text, "member=%d" % session.is_member]}
        return True
