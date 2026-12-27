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
    "react": ALWAYS,
    "moderate": lambda privileges, _: privileges["clear_news"],
    "read-boards": ALWAYS,
    "start-topics": MEMBERS,
    "write-replies": MEMBERS,
    "manage-boards": lambda privileges, _: privileges["edit_accounts"],
}
PROFILE_RIGHTS = {"edit-profile": ALWAYS, "read-connects": MEMBERS, "hide-activity": lambda privileges, _: False}
# Whoever can edit accounts can give these without having them.
HARMLESS_RIGHTS = {"hide-activity"}
FLAGS = [name for name in harness.PRIVILEGES if name not in harness.LIMITS]
NO_PASSWORDS = ("", client.password_hash(""))
SETTING = re.compile(r"([a-z-]+)=([01]?)")
LOGIN = re.compile(r"[A-Za-z0-9._-]{1,32}")
LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
DAY = 24 * 3600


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

    def exceeds_limits(self, other):
        """0 is no limit."""
        limits = [(int(account.fields[-len(harness.PRIVILEGES) + harness.PRIVILEGES.index(name)] or 0) for name in harness.LIMITS)
                  for account in (self, other)]
        return any(limit and not 0 < own <= limit for own, limit in zip(*limits))


class Administration:
    """The accounts of a wired, which it reads and changes with a connection of its own."""

    GROUP = "newcomers"
    PASSWORDS_PER_HOUR = PAGES_PER_HOUR = REGISTRATIONS_PER_HOUR = 3
    CODES_PER_DAY = VALID_CODES = 100
    FAILURES = 5                # wrong codes and passwords
    PAGES_PER_SENDER, PAGES = 10, 200

    def __init__(self, server, mode):
        self.server = server
        self.mode = mode
        self.known_rights = RIGHTS
        self.lock = threading.RLock()
        self.connection = server.connect().login("admin", "secret", nick="Harbor")
        self.settings = {}      # rights that were set, by the key of the account
        self.inviters = {}      # by login
        self.codes = {}         # by number
        self.applications = {}  # with the password, time and text, by login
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
        return [name for name, derive in self.known_rights.items() if (settings[name] == "1" if name in settings else derive(account.privileges, is_member))]

    def session_account(self, session):
        """Whose privileges and rights count for the session."""
        account = self.read("user", session.login)
        return account and (self.read("group", account.group) or account)

    def is_hidden(self, login):
        """Whether the server hides when the account was here."""
        account = self.read("user", login)
        return bool(account) and "hide-activity" in self.effective(self.read("group", account.group) or account)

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

    def is_more(self, account, is_member, user, rights):
        """Whether an account gives more than its user has."""
        return account.exceeds(user) or not set(self.effective(account, is_member)) - HARMLESS_RIGHTS <= set(rights)

    def check(self, session, account, rights, counts_as_member):
        """Returns the error for a changed account, and the settings that it would have. A member who is there stays one."""
        changes = parse(rights)
        if changes is None:
            return 542, None
        old = self.read(*account.key)
        settings = dict(self.settings.get(account.key, {}) if old else {})
        for name, value in changes.items():
            if name not in self.known_rights:
                continue
            settings.pop(name, None)
            if value:
                settings[name] = value
        user = self.session_account(session)
        if user.privileges["elevate_privileges"]:
            return 0, settings
        is_member = account.is_member or counts_as_member
        before = self.effective(old, old.is_member or counts_as_member) if old else []
        for name in self.effective(account, is_member, settings):
            if name in session.rights or name in HARMLESS_RIGHTS:
                continue
            if name in settings or name in before:
                return 516, None
            settings[name] = "0"
        group = self.read("group", account.group)
        # Somebody could create a group that doesn't exist with more.
        is_missing = account.group and not group and not (old and old.group == account.group)
        if is_missing or account.exceeds(user) or (group or account).exceeds_limits(user) or (
                group and self.is_more(group, is_member, user, session.rights)):
            return 516, None
        return 0, settings

    def delete(self, kind, name):
        self.settings.pop((kind, name), None)
        if kind == "user":
            self.inviters.pop(name, None)
            self.codes = {number: code for number, code in self.codes.items() if code["creator"] != name}

    # Registration

    def can_invite(self, account, rights):
        """Whether somebody has the right and all that new accounts get, if there are any."""
        group = self.read("group", self.GROUP) if self.mode != "off" else None
        return "invite" in rights and (not group or account.privileges["elevate_privileges"] or not (
            self.is_more(group, True, account, rights) or group.exceeds_limits(account)))

    def valid_codes(self):
        """The codes whose creators could still create them."""
        creators = {}
        for name in {code["creator"] for code in self.codes.values()}:
            account = self.read("user", name)
            source = account and (self.read("group", account.group) or account)
            creators[name] = source and self.can_invite(source, self.effective(source, account.is_member))
        return {number: code for number, code in self.codes.items() if code["expires"] > time.time() and creators[code["creator"]]}

    def register(self, login, password, options):
        """Returns the fields of the 211 behind the tag."""
        if self.mode == "off":
            return [544]
        if self.is_over_limit("failure", None, self.FAILURES):
            return [541, "retry=5"]
        if not LOGIN.fullmatch(login) or password in NO_PASSWORDS:
            return [542]
        code = options.get("code")
        if code is None and self.mode == "invite":
            return [543]
        if code is None and self.mode == "approval":
            return self.apply(login, password, options)
        number = next((number for number, each in self.codes.items() if each["code"] == (code or "").upper()), None)
        if number is None and code is not None:
            self.count("failure", None)
            return [543]
        if self.is_over_limit("register", None, self.REGISTRATIONS_PER_HOUR):
            return [541, "retry=3600"]
        self.count("register", None)
        if number is not None and number not in self.valid_codes():
            return [543]
        if self.is_taken(login):
            return [514]
        if not self.create(login, password):
            return [500]
        if number is not None:
            self.inviters[login] = self.codes.pop(number)["creator"]
        return [0]

    def is_taken(self, login):
        return login.lower() in ["guest", "admin"] + [name.lower() for name in [*self.logins(), *self.applications]]

    def create(self, login, password):
        return self.write("CREATEUSER", [login, password, self.GROUP] + ["0"] * len(harness.PRIVILEGES))

    def apply(self, login, password, options):
        if self.is_over_limit("register", None, self.REGISTRATIONS_PER_HOUR):
            return [541, "retry=3600"]
        self.count("register", None)
        if self.is_taken(login):
            return [514]
        self.applications[login] = {"password": password, "time": time.time(), "text": options.get("text", "")}
        return [0, "waiting=1"]

    def application_fields(self, login, session):
        application = self.applications[login]
        return [login, date(application["time"]), application["text"]] + ["ip=127.0.0.1"] * self.session_account(session).privileges["get_user_info"]

    def decide(self, login, is_approved):
        application = self.applications.pop(login, None)
        if not application:
            return [540]
        return [0 if not is_approved or self.create(login, application["password"]) else 500]

    def change_password(self, login, old, new):
        if self.is_over_limit("failure", None, self.FAILURES):
            return [541, "retry=5"]
        if self.is_over_limit("password", login, self.PASSWORDS_PER_HOUR):
            return [541, "retry=3600"]
        if new in NO_PASSWORDS:
            return [542]
        with self.server.connect() as connection:
            connection.hello()
            for command, value in (("NICK", login), ("CLIENT", "Test/1.0"), ("USER", login), ("PASS", old)):
                connection.send(command, value)
            if connection.wait_for(201, 510).code == 510:
                self.count("failure", None)
                return [510]
        self.count("password", login)
        fields = self.read("user", login).fields
        return [0 if self.write("EDITUSER", fields[:1] + [new] + fields[2:]) else 500]

    # Codes

    def create_code(self, session, options):
        """Returns its number, or None and the error."""
        creator = session.login
        note = options.get("note", "")
        try:
            expires = datetime.datetime.fromisoformat(options["expires"]).timestamp() if "expires" in options else time.time() + 7 * DAY
        except ValueError:
            return None, [542]
        if len(client.encode(note)) > 200 or not 0 < expires - time.time() <= 365 * DAY:
            return None, [542]
        if self.mode == "off":
            return None, [544]
        if not self.can_invite(self.session_account(session), session.rights):
            return None, [516]
        if self.is_over_limit("code", creator, self.CODES_PER_DAY):
            return None, [541, "retry=86400"]
        self.count("code", creator)
        if sum(code["creator"] == creator for code in self.codes.values()) >= self.VALID_CODES:
            return None, [541]
        number = self.number()
        self.codes[number] = {"creator": creator, "created": time.time(), "expires": expires, "note": note,
                              "code": "".join(secrets.choice(LETTERS) for _ in range(16))}
        return number, [0]

    def code_fields(self, number):
        code = self.codes[number]
        return [number, code["creator"], date(code["created"]), date(code["expires"])] + (["note=" + code["note"]] if code["note"] else [])

    # Pages

    def store_page(self, session, text, time):
        senders = [page["sender"] for page in self.pages.values()]
        if len(senders) >= self.PAGES or senders.count(session.login) >= self.PAGES_PER_SENDER:
            return None
        number = self.number()
        self.pages[number] = {"sender": session.login, "fields": [time, session.nick, session.login, text, "member=%d" % session.is_member]}
        return number
