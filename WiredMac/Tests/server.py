"""Runs a server for the Swift tests until its standard input ends.

  server.py wired | proxied | trackerd | scripted | hostile | impostor | silent [extended | simulated]
  server.py joining (invite | approval | open | off) (extended | simulated) [boards] [profiles] [files]

The first line of output is the port. A scripted server says nothing by itself: a line of input is a
base64 encoded reply, and an empty one closes the connection. Every command that it receives is a
line of output, encoded in the same way.

These lines of input change a wired, and "ok" is the answer to each:

  account NAME RIGHT=0|1 ...  gives rights to an account, which is created with the password "secret" if necessary
  history N                   the public chat is stored for N seconds
  set NAME VALUE              somebody writes a setting into the configuration, with "-" for the spaces in its name
  reload                      the server reads its configuration
  restart                     it ends and starts again
  kill                        the same, but it has no time to end
  reset                       the same as restart, but it finds no stored data any more
  update TEXT ...             the same as reset, and an older version has left a post in the news for each word
  add TEXT                    an older version or an editor puts a post into the news
  wire                        the terminal client, which only knows Wired 1.1, logs in as a guest and shows the chat
  type TEXT                   the terminal client gets a line
  shows TEXT                  waits until the terminal client shows the text after what it had to show before
  hides TEXT                  the terminal client has never shown the text

A tracker registers a server for each line "category|url|name|description", and answers with "ok".

A proxied server is wired behind a proxy, and prints its folder with files after the port. These lines of input
say what happens to the next transfer connection, or to as many as there are numbers, and "ok" is the answer to each:

  cut N      it breaks after N bytes of either side
  swallow N  the server gets N bytes, but the client can send everything before the connection ends
  hold N     nothing moves after N bytes, until the line "release"
  slow N     like all later ones, it moves at most N bytes in a second
  reset N    after N bytes of the client, it doesn't get what the server says, and a reset when the server ends the connection
  drop       all connections end, also those that exist
  new-guest  the server starts again, and guests have the privileges of a new server

Clients can only use Wired 1.1 unless there is another argument. With "extended", they can use what the server knows of
Wired 1.2. With "simulated", an Extension in front of it does this, which also knows what the server doesn't do yet. In
front of a hostile server there is always one.

A joining server is wired for Wired 1.2, where the group for new accounts is "newcomers". The simulated one is told about
rights, new accounts and pages by joining.py, and has the boards of boards.py, the profiles of profiles.py and the new
files of newfiles.py only if wanted. "ok" is the answer to each of these lines of input:

  invite, approval, open or off
                              another mode for the registration
  idle NICK                   waits until this user is idle, which takes up to a minute if the server is a real one
  forget                      the limits are over
  fill BOARD N M              creates a board with N topics of a user who is gone, of which the last one has M replies. If
                              the server is a real one, it starts again
  outdate N                   much on the board with this number has changed at once
  connected N NICK LOGIN      this user has logged in N minutes ago
  created LOGIN N             the account was created N days ago, only for a simulated server
  file N SIZE PATH            there is a new file since N minutes, and its folders
  files N                     there are N new files in the folder "Samples"
  applied LOGIN N TEXT ...    somebody has applied for an account N minutes ago, only for a simulated server

A hostile server answers everything by itself, see HostileFiles, and an impostor does the same with another
certificate for transfers. A silent server accepts connections, but no TLS, and prints
"closed" when one has ended.
"""

import base64
import contextlib
import hashlib
import os
import queue
import re
import select
import shutil
import signal
import socket
import sqlite3
import ssl
import struct
import sys
import tempfile
import threading
import time

REPOSITORY = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path[:0] = [os.path.join(REPOSITORY, "tests", folder) for folder in ("integration", "wire")]

import boards
import client
import harness
import hostileserver
import joining
import newfiles
import profiles
from reactions import Reactions
import styles
import wiretest


class Output(list):
    """Prints the commands that a server adds."""

    def append(self, item):
        command, arguments = item
        line = b" ".join([client.encode(command)] + ([client.FS.join(map(client.encode, arguments))] if any(arguments) else []))
        print(base64.b64encode(line).decode(), flush=True)


class Wired:
    """The server, with an Extension in front of it unless clients can use all that it knows."""

    def __init__(self, version, config=None):
        self.server = harness.WiredServer(config)
        self.extension = None
        try:
            self.server.start()
            if version != "extended":
                self.extension = Extension(self.server.port, self.server.file(), agrees=version == "simulated")
        except BaseException:
            self.server.dispose()
            raise
        self.port = (self.extension or self.server).port
        self.home = None
        self.wire = None            # the terminal client, if it was started

    def dispose(self):
        try:
            if self.wire:
                self.wire.dispose()
                self.home.cleanup()
        finally:
            self.server.dispose()

    def order(self, command, arguments):
        text = " ".join(arguments)
        if command == "wire":
            self.home = tempfile.TemporaryDirectory(prefix="wire-home-")
            self.wire = wiretest.Wire(os.environ["WIRE_BIN"], self.home.name)
            self.wire.command('/open -l guest -p "" -P %d 127.0.0.1' % self.port)
            self.wire.expect("Users currently online:")
        elif command == "type":
            self.wire.command(text)
        elif command == "shows":
            self.wire.expect(text)
        elif command == "hides":
            self.wire.sync()
            if text in self.wire.output:
                raise AssertionError("wire shows %r:\n%s" % (text, self.wire.output))
        elif command == "account":
            self.set_rights(*arguments)
        elif command == "attachments":
            self.server.settings["attachments"] = "yes"
            self.server.write_config()
            self.server.send_signal(signal.SIGHUP)
        elif command == "set":
            self.server.settings[arguments[0].replace("-", " ")] = " ".join(arguments[1:])
            self.server.write_config()
        elif command == "reload":
            self.server.send_signal(signal.SIGHUP)
        elif command == "history":
            self.server.settings["history time"] = arguments[0]
            self.server.write_config()
            self.server.send_signal(signal.SIGHUP)
            if self.extension:
                self.extension.set_duration(int(arguments[0]))
        elif command == "add":
            self.write_news(arguments + [self.server.read("news")])
            self.server.send_signal(signal.SIGHUP)
        else:
            self.server.stop(signal.SIGKILL if command == "kill" else signal.SIGTERM)
            if command == "backup":
                self.copy_data(self.server.root, self.server.path("backup"))
            if command in ("reset", "update", "restore"):
                for name in os.listdir(self.server.root):
                    if name.startswith("database"):
                        os.remove(self.server.path(name))
                if self.extension:
                    self.extension.history.reset()
            if command == "reset":
                shutil.rmtree(self.server.path("pictures"), ignore_errors=True)
            if command == "restore":
                self.restore()
            if command == "update":
                self.write_news(arguments)
            self.server.start()

    def copy_data(self, source, target):
        """The database and its pictures, of a server that is not running."""
        os.makedirs(target, exist_ok=True)
        for name in os.listdir(source):
            if name.startswith("database") and name != "database.old":
                shutil.copy2(os.path.join(source, name), target)
        shutil.rmtree(os.path.join(target, "pictures"), ignore_errors=True)
        shutil.copytree(os.path.join(source, "pictures"), os.path.join(target, "pictures"))

    def restore(self):
        """Like Wired Classic Server.app, which gives the data another identifier."""
        self.copy_data(self.server.path("backup"), self.server.root)
        with contextlib.closing(sqlite3.connect(self.server.path("database"))) as database, database:
            database.execute("UPDATE store SET identifier = ?", (os.urandom(16).hex(),))

    def write_news(self, posts):
        """The latest first. What has more than one field is already in the format of the file."""
        date = "2025-12-24T12:00:00+00:00"
        self.server.write("news", client.text(client.GS).join(
            post if client.text(client.FS) in post else client.text(client.FS).join(("Old", date, post)) for post in posts if post))

    def set_default_guest(self):
        with open(os.path.join(REPOSITORY, "wired", "run", "users")) as file:
            guest = re.search("^guest:.*$", file.read(), re.MULTILINE)[0]
        self.server.stop()
        self.server.write("users", re.sub("^guest:.*$", guest, self.server.read("users"), flags=re.MULTILINE))
        self.server.start()

    def set_rights(self, name, *rights):
        users = self.server.read("users")
        if not re.search("^%s:" % name, users, re.MULTILINE):
            users += harness.account_line(harness.user_fields(name, "secret", get_user_info=1) + [""])
        users = re.sub("^%s:.*$" % name, lambda line: re.sub(":rights=[^:]*", "", line[0]) + ":rights=" + " ".join(rights),
                       users, flags=re.MULTILINE)
        self.server.write("users", users)
        self.server.send_signal(signal.SIGHUP)
        if self.extension:
            self.extension.set_rights(name, dict(right.split("=") for right in rights))


def run_wired(version, addresses="one"):
    wired = Wired(version, {"address": ["127.0.0.1", "::1"]} if addresses == "both" else None)
    try:
        print(wired.port, flush=True)
        for line in sys.stdin:
            command, *arguments = line.split()
            wired.order(command, arguments)
            print("ok", flush=True)
    finally:
        wired.dispose()


class Joining:
    """A server whose users can create accounts, and have boards if wanted."""

    def __init__(self, mode, version, *options):
        newcomers = harness.group_fields(joining.Administration.GROUP, get_user_info=1, download=1)
        self.server = harness.WiredServer({"new accounts": mode, "new accounts group": joining.Administration.GROUP}, groups=harness.account_line(newcomers))
        self.extension = None
        try:
            self.server.start()
            if version == "simulated":
                self.extension = Extension(self.server.port, self.server.file(), administration=joining.Administration(self.server, mode))
                if "boards" in options:
                    self.extension.boards = boards.Boards(self.extension)
                if "files" in options:
                    self.extension.new_files = newfiles.NewFiles()
                if "profiles" in options:
                    self.extension.profiles = profiles.Profiles()
                    self.extension.administration.known_rights = {**joining.RIGHTS, **joining.PROFILE_RIGHTS}
                if "no-hiding" in options:
                    del self.extension.administration.known_rights["hide-activity"]
        except BaseException:
            self.server.dispose()
            raise
        self.port = (self.extension or self.server).port

    def configure(self, name, value):
        self.server.settings[name] = value
        self.server.write_config()
        self.server.send_signal(signal.SIGHUP)

    def order(self, command, arguments):
        if command == "idle":
            self.wait_for_idle(*arguments)
        elif command == "fill":
            name, *counts = arguments
            (self.extension.boards.fill if self.extension else self.fill)(name, *map(int, counts))
        elif command == "file":
            self.add_files(int(arguments[0]), int(arguments[1]), " ".join(arguments[2:]))
        elif command == "files":
            self.add_files(1, 10, *("/Samples/%d.wav" % number for number in range(int(arguments[0]))))
        elif command == "applied":
            login, minutes, *text = arguments
            self.extension.administration.applications[login] = {"password": client.password_hash("lighthouse"), "time": time.time() - int(minutes) * 60, "text": " ".join(text)}
        elif command == "connected":
            minutes, *user = arguments
            self.add_connect(int(time.time()) - int(minutes) * 60, *user)
        elif command == "created":
            self.extension.profiles.since[arguments[0]] = time.time() - int(arguments[1]) * 86400
        elif command == "outdate":
            (self.extension.boards.outdate if self.extension else self.outdate)(int(*arguments))
        elif command == "forget":
            if self.extension:
                self.extension.administration.uses.clear()
            else:
                self.server.restart()
        elif self.extension:
            self.extension.administration.mode = command
            self.extension.send_agreements()
        else:
            self.configure("new accounts", command)

    def change_database(self, sql, *rows):
        """The server reads this again each time."""
        with contextlib.closing(sqlite3.connect(self.server.path("database"), timeout=10)) as database, database:
            database.executemany(sql, rows)

    def add_files(self, minutes, size, *paths):
        """Creates files with their folders, which the server knows since some minutes."""
        found, rows = int(time.time()) - minutes * 60, []
        for path in paths:
            real_path = self.server.path("files" + path)
            os.makedirs(os.path.dirname(real_path), exist_ok=True)
            with open(real_path, "wb") as file:
                file.write(b"x" * size)
            stat = os.stat(real_path)
            rows.append((path, stat.st_ino, size, int(stat.st_mtime), found))
        if self.extension:
            for path in paths:
                self.extension.new_files.add(path, size, found)
        else:
            self.change_database("INSERT OR REPLACE INTO files (path, inode, size, modified, found) VALUES (?, ?, ?, ?, ?)", *rows)

    def add_connect(self, seconds, nick, login):
        is_member = login != "guest"
        if self.extension:
            return self.extension.profiles.add(seconds, nick, login, is_member)
        self.change_database("INSERT INTO connects (time, nick, login, member) VALUES (?, ?, ?, ?)", (seconds, nick, login, is_member))
        self.change_database("UPDATE accounts SET login = ? WHERE type = 1 AND name = ?", (seconds, login))

    @contextlib.contextmanager
    def member(self, login, password):
        with self.server.connect() as connection:
            connection.hello()
            connection.negotiate()
            for command in (("NICK", login), ("USER", login), ("PASS", client.password_hash(password))):
                connection.send(*command)
            connection.wait_for(201)
            yield connection

    @staticmethod
    def perform(connection, *command):
        result = connection.run(*command)
        if result.code:
            raise client.ProtocolError("%s: %d" % (command[0], result.code))
        return result.attributes

    def fill(self, name, topic_count, reply_count):
        """The server only accepts a few entries in a minute, so they are written while it doesn't run. Everybody is disconnected."""
        with self.member("admin", "secret") as admin:
            board = int(self.perform(admin, "CREATEBOARD", name)["id"])
        self.server.stop()
        with contextlib.closing(sqlite3.connect(self.server.path("database"))) as database, database:
            first = database.execute("SELECT reserved FROM store").fetchone()[0] + 1
            last_topic, now = first + topic_count - 1, int(time.time())
            posts = [(first + index, first + index, None, first + index, title, text) for index, (title, text) in enumerate(boards.topics(topic_count))]
            posts += [(last_topic + index + 1, last_topic, last_topic, None, None, text) for index, text in enumerate(boards.replies(reply_count))]
            database.executemany("INSERT INTO posts (number, board, topic, reply, last, title, text, time, nick, login, member, identity, edited, old) "
                                 "VALUES (?, %d, ?, ?, ?, ?, ?, %d, 'Mira', 'mira', 1, 'gone', 0, 0)" % (board, now), posts)
            database.execute("UPDATE store SET reserved = ?", (posts[-1][0],))
        self.server.start()

    def outdate(self, number):
        """An account is deleted together with all that it has written."""
        with self.member("admin", "secret") as admin:
            self.perform(admin, "CREATEUSER", *harness.user_fields("leaver", "secret"))
            with self.member("leaver", "secret") as leaver:
                self.perform(leaver, "WRITE", "b%d" % number, "Goodbye")
            self.perform(admin, "DELETEUSER", "leaver", "entries=1")

    def wait_for_idle(self, nick):
        if self.extension:
            return self.extension.set_idle(nick)
        self.configure("idle time", 1)
        with self.server.connect() as connection:
            connection.login()
            harness.wait_until(lambda: any(user["nick"] == nick and user["idle"] == "1" for user in connection.users().values()), timeout=90)
        self.configure("idle time", 600)


def run_joining(*arguments):
    server = Joining(*arguments)
    try:
        print(server.port, flush=True)
        for line in sys.stdin:
            command, *arguments = line.split()
            server.order(command, arguments)
            print("ok", flush=True)
    finally:
        server.server.dispose()


class Extension:
    """Speaks Wired 1.2 with clients that offer it, for a server that only knows Wired 1.1. Or it hides what clients offer.

    It has the framework "x1" with some capabilities. After each command with a tag it sends a ping of its own to the
    server, whose reply is the end of the command.
    """

    HEADING = "x1 draft=1"
    CAPABILITIES = ("transfers", "entries", "change", "style")
    VERSIONS = {"change": 2, "account": 2}    # those that are not 1

    def __init__(self, target, folder=None, agrees=True, administration=None):
        self.port, self.lock = harness.reserve_ports()
        self.target = target
        self.agrees = agrees
        self.folder = folder        # with the files of the server, if they exist
        self.administration = administration    # what it knows about accounts, if it does
        self.boards = None
        self.profiles = None
        self.new_files = None
        self.claims = {}            # what the transfers are about, by hash
        self.history = History()
        self.sessions = []          # those that are logged in
        self.rights = {}            # what was set for accounts, by login
        self.counts = {}            # of commands since a time, by their kind and who has sent them
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(harness.CERTIFICATE)
        for offset, serve in ((0, self.control), (1, self.transfer)):
            listener = socket.create_server(("127.0.0.1", self.port + offset))
            threading.Thread(target=self.accept, args=(listener, offset, serve), daemon=True).start()

    def accept(self, listener, offset, serve):
        while True:
            raw, _ = listener.accept()
            threading.Thread(target=self.connect, args=(raw, offset, serve), daemon=True).start()

    def connect(self, raw, offset, serve):
        try:
            raw.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            with self.context.wrap_socket(raw, server_side=True) as client_side:
                with client.tls_context().wrap_socket(socket.create_connection(("127.0.0.1", self.target + offset))) as server_side:
                    # One thread does everything, since OpenSSL can't read and write a connection at the same time.
                    client_side.setblocking(False)
                    server_side.setblocking(False)
                    serve(client_side, server_side)
        except OSError:
            pass    # one side has closed the connection
        finally:
            raw.close()

    def agreement(self, capabilities):
        parameters = "protocol=1.2 command=262144 text=65536 store=%s history=%d latest=25 edit=%d time=%s styles=256 lines=%d reactions=%d later=1" % (
            self.history.store, self.history.duration, History.EDIT_TIME if self.history.duration else 0, joining.date(), History.LINES, Reactions.LIMIT)
        if "account" in capabilities:
            mode = self.administration.mode
            parameters += " register=" + ("invite" if mode == "approval" and capabilities["account"] < 2 else mode)
        if "profile" in capabilities:
            parameters += " image-size=%d" % self.profiles.IMAGE_SIZE
        return " ".join([self.HEADING] + ["%s=%d" % capability for capability in capabilities.items()]), parameters

    def set_duration(self, duration):
        with self.history.lock:
            self.history.duration = duration
            self.history.expire()
            self.send_agreements()

    def send_agreements(self):
        for session in list(self.sessions):
            if session.is_extended:
                session.send_later(b"210", *self.agreement(session.capabilities))

    def set_rights(self, login, rights):
        self.rights[login] = rights
        with self.history.lock:
            for session in self.sessions:
                if session.login == login and session.privileges and "change" in session.capabilities:
                    session.send_later(b"602", *session.fields_with_rights())

    def set_idle(self, nick):
        for session in list(self.sessions):
            if session.nick == nick:
                session.is_idle = True
                self.announce_state(session)

    def announce_state(self, session):
        for receiver in list(self.sessions):
            receiver.send_later(b"304", session.user_id, int(session.is_idle), int(session.login == "admin"), 0, session.nick, "")

    def delay(self, kind, limit, sender):
        """The seconds until this command is allowed, or 0 if it is."""
        start, count = self.counts.get((kind, sender), (0, 0))
        now = time.monotonic()
        if now - start >= 60:
            start, count = now, 0
        self.counts[kind, sender] = (start, min(count + 1, limit))
        return int(start + 60 - now) + 1 if count >= limit else 0

    @staticmethod
    def send(destination, data):
        while data:
            try:
                data = data[destination.send(data):]
            except ssl.SSLWantReadError:
                select.select([destination], [], [])
            except ssl.SSLWantWriteError:
                select.select([], [destination], [])

    @staticmethod
    def end(connection):
        while True:
            try:
                connection.unwrap()
            except ssl.SSLWantWriteError:
                select.select([], [connection], [])
            except ssl.SSLWantReadError:
                return
            else:
                return

    @staticmethod
    def receive(sources, wake=None):
        """Yields each source with what has arrived, which is empty at its end. `wake` interrupts the waiting."""
        while True:
            is_idle = True
            for source in sources:
                try:
                    data = source.recv(65536)
                except ssl.SSLWantReadError:
                    continue
                is_idle = False
                yield source, data
            if is_idle and wake in select.select(sources + ([wake] if wake else []), [], [])[0]:
                wake.recv(1)
                yield wake, b""

    def control(self, client_side, server_side):
        session = ExtendedSession(self, client_side, server_side)
        buffers = {client_side: b"", server_side: b""}
        for source, data in self.receive([client_side, server_side], session.wake):
            if source is session.wake:
                session.flush()
                continue
            if not data:
                return session.close()
            *lines, buffers[source] = (buffers[source] + data).split(client.EOT)
            for line in lines:
                (session.receive_command if source is client_side else session.receive_message)(line)

    def transfer(self, client_side, server_side):
        claim = is_complete = None
        try:
            for source, data in self.receive([client_side, server_side]):
                if not data:
                    is_complete = source is server_side
                    break
                if data.startswith(b"TRANSFER ") and claim is None:
                    # There is none in a session that uses Wired 1.1.
                    claim = self.claims.pop(data.rstrip(client.EOT).partition(b" ")[2], ())
                self.send(server_side if source is client_side else client_side, data)
        finally:
            if claim:
                session, tag, path, is_upload = claim
                code = 0 if is_complete else 500
                if is_upload and self.folder and os.path.exists(self.folder + path + ".WiredTransfer"):
                    code = 521 if os.path.exists(self.folder + path) else 500
                session.end_transfer(tag, path, is_upload, code)
            # Also if the server doesn't take any more. Like the server itself, it doesn't wait for the answer of the client.
            self.end(client_side)


class Entry:
    def __init__(self, session, kind, text, style, answered=None):
        self.session, self.kind, self.text, self.style, self.answered = session, kind, text, style, answered
        self.is_deleted = False     # whether it only keeps the place, as others have answered it
        self.reactions = Reactions()
        self.nick, self.login, self.is_member = session.nick, session.login, session.is_member
        self.created = time.time()
        self.time, self.edited = joining.date(), None

    def is_by(self, session):
        return self.login == session.login if session.is_member else self.session is session

    def fields(self, number, session):
        """The entry as the session gets it."""
        reply = self.reply(session)
        if self.is_deleted:
            return ["c1", number, self.kind, self.time, "", "", "", "deleted=1"] + reply
        text, *attributes = session.formatted(self.text, self.style)
        return ["c1", number, self.kind, self.time, self.nick, self.login, text, "member=%d" % self.is_member] + (
            ["edited=" + self.edited] if self.edited else []) + attributes + reply

    def reply(self, session):
        return ["reply=%d" % self.answered] if self.answered and session.has_replies else []


class History:
    """The stored public chat. The server gets the number of an entry behind its text, and sends it back to everybody."""

    MARK = "\ue002".encode()    # a character that nobody uses, but which the server can store in a topic
    LINE_END = "\ue003".encode()    # the same for the end of a line, where the server would divide the text
    EDIT_TIME = 900
    LINES = 100

    def __init__(self):
        self.lock = threading.RLock()           # for everything here
        self.publishing = threading.Lock()      # held while a session says something, so that all get it in the same order
        self.duration = 604800
        self.reset()

    def reset(self):
        self.store = "Test%d" % time.monotonic_ns()
        self.last = 0
        self.pending = {}                       # what the server has not accepted yet
        self.entries = {}
        self.formats = []                       # of messages and private chats, which are not stored
        self.markers = {}                       # by login
        self.topic = None                       # the number of the current one

    def add(self, entry):
        with self.lock:
            self.last += 1
            self.pending[self.last] = entry
            return self.last

    def accept(self, number):
        with self.lock:
            if number in self.pending:
                self.entries[number] = self.pending.pop(number)
                if self.entries[number].kind == "topic":
                    self.topic = number

    def add_format(self, style):
        """Returns what is put behind a text on its way through the server."""
        with self.lock:
            self.formats.append(style)
            return self.MARK + b"f%d" % (len(self.formats) - 1)

    def expire(self):
        """Removes what is too old, except for the current topic. Nobody is told."""
        for number, entry in list(self.entries.items()):
            if number != self.topic and time.time() - entry.created > self.duration:
                del self.entries[number]

    def numbers(self, session):
        return [number for number in sorted(self.entries) if number >= session.bound] if self.duration else []

    def marker(self, session):
        marker = self.markers.get(session.login, 0)
        unread = [number for number in self.numbers(session)
                  if number > marker and self.entries[number].kind != "topic" and not self.entries[number].is_deleted and not self.entries[number].is_by(session)]
        return ["c1", marker, len(unread)]


class ExtendedSession:
    # The privilege that gives each right to those for whom it was not set, or whether everybody or only members have it.
    RIGHTS = {
        "invite": "create_accounts", "approve-accounts": "create_accounts", "change-password": "all", "page-sysop": "all",
        "answer-pages": "kick_users", "read-history": "members", "read-latest": "all", "style-text": "all", "edit-profile": "all",
        "read-connects": "members", "manage-boards": "edit_accounts", "moderate": "clear_news", "send-pictures": "upload",
        "react": "all", "read-boards": "all", "start-topics": "members", "write-replies": "members"}

    def __init__(self, extension, client_side, server_side):
        self.extension = extension
        self.capabilities = {}      # the version of each
        self.nick = self.login = ""
        self.is_member = False
        self.is_idle = False
        self.is_waiting = False     # whether somebody has to approve the account first
        self.bound = 0              # the first entry that can be seen
        self.has_latest = False     # whether the latest ones were among them
        self.publishing_count = 0   # how many of its commands with entries are not over
        self.client_side, self.server_side = client_side, server_side
        self.is_extended = False
        self.administration = extension.administration
        self.boards = extension.boards
        self.group = ""
        self.posts_news = False
        self.views = None           # what it knows about boards, after the first 602
        self.ends = queue.Queue()   # functions that other threads want to be called
        self.wake, self.waker = socket.socketpair()
        # For each ping what its command was: a function that is called at its end, or None if the ping is one of the client.
        self.expected = []
        self.error = b"0"           # of the current command
        self.privileges = []        # the fields of the last message about them
        self.rights = []
        self.transfers = {}         # tag and direction of the latest request, by path
        self.queued = {}            # tags by path

    @property
    def has_replies(self):
        return self.capabilities.get("change", 0) >= 2

    @property
    def knows_applications(self):
        return self.capabilities.get("account", 0) >= 2

    @property
    def history(self):
        return self.extension.history

    @staticmethod
    def message(code, *fields):
        return code + b" " + client.FS.join(map(client.encode, fields)) + client.EOT

    def send(self, code, *fields):
        self.extension.send(self.client_side, self.message(code, *fields))

    def send_later(self, code, *fields):
        """Sends a message that is caused by another thread."""
        self.call_later(lambda: self.send(code, *fields))

    def call_later(self, function):
        self.ends.put(function)
        self.waker.send(b"x")

    def flush(self):
        """Sends what other threads have caused before."""
        while not self.ends.empty():
            self.ends.get()()

    def end_transfer(self, tag, path, is_upload, code):
        self.send_later(b"405", path, int(is_upload), code, "tag=%s" % tag)

    def close(self):
        with self.history.lock:
            if self in self.extension.sessions:
                self.extension.sessions.remove(self)
                if self.extension.profiles:
                    self.extension.profiles.log_out(self)
        if self.publishing_count:
            self.history.publishing.release()

    def ping(self, end):
        self.expected.append(end)
        self.extension.send(self.server_side, b"PING" + client.EOT)

    def end(self, tag, usual_error=b"500", number=None):
        """Ends a command that the server has carried out. Many of its errors only say that it has failed."""
        error, self.error = self.error, b"0"
        attributes = ["id=%d" % number] if number in self.history.entries and "entries" in self.capabilities else []
        self.send(b"211", tag, usual_error if error == b"500" else error, *attributes)

    def answer(self, tag, handler, limit, fields):
        with self.history.lock:
            delay = self.extension.delay(*limit, self.login) if limit else 0
            topic = self.history.topic
            result = [541, "retry=%d" % delay] if delay else handler(self, [client.text(field) for field in fields])
            is_topic_gone = topic and topic not in self.history.entries
        if is_topic_gone:
            self.history.topic = None
            self.publish(None, b"TOPIC", b"", "")
            self.ping(lambda: self.send(b"211", tag, *result))
        else:
            # Before the answers to the next commands, which the server may have sent already.
            self.send(b"211", tag, *result)

    def receive_command(self, line):
        tag = None
        if self.is_extended and line.startswith(b"@"):
            tag, _, line = line[1:].partition(b" ")
        name, _, rest = line.partition(b" ")
        fields = rest.split(client.FS)
        if self.is_idle and name not in (b"PING", b"SEEN", b"MARKERS"):
            self.is_idle = False
            self.extension.announce_state(self)
        if name == b"CLIENT" and len(fields) > 1:
            if self.extension.agrees and client.text(fields[1]).startswith(Extension.HEADING + " "):
                self.is_extended = True
                offered = {name: int(version) for name, version in (item.split("=") for item in client.text(fields[1]).split()[1:])}
                known = Extension.CAPABILITIES + (("rights", "account", "page") if self.administration else ()) + (
                    ("boards",) if self.boards else ()) + (("profile",) if self.extension.profiles else ()) + (
                    ("files",) if self.extension.new_files else ())
                self.capabilities = {name: min(offered[name], Extension.VERSIONS.get(name, 1)) for name in known if name in offered}
                self.send(b"210", *self.extension.agreement(self.capabilities))
            line = name + b" " + fields[0]
        if tag and name in (b"GET", b"PUT"):
            self.transfers[client.text(fields[0])] = (client.text(tag), name == b"PUT")
        if name == b"NICK":
            self.nick = client.text(fields[0])
        if name == b"USER":
            self.login = client.text(fields[0])
        if name == b"PASS":
            self.is_member = self.login != "guest" and bool(rest)
            application = self.administration and self.administration.applications.get(self.login)
            self.is_waiting = bool(application) and self.knows_applications and application["password"] == client.text(rest)
        if tag and "boards" in self.capabilities and self.is_about_boards(name, fields):
            handler, *limit = self.boards.HANDLERS[name]
            if name == b"SEEN":
                # The client may close the connection right after it.
                with self.history.lock:
                    delay = self.extension.delay(*limit, self.login)
                    result = [541, "retry=%d" % delay] if delay else self.boards.handle(handler, self, [client.text(field) for field in fields])
                return self.ping(lambda: self.send(b"211", tag, *result))
            return self.ping(lambda: self.answer(tag, lambda session, fields: self.boards.handle(handler, session, fields), limit, fields))
        if name == b"POST" and self.boards and self.boards.news_board and self.posts_news:
            with self.history.lock:
                self.boards.add(self, self.boards.news_board, client.text(fields[0]))
        if tag and "profile" in self.capabilities and name in self.extension.profiles.HANDLERS:
            method, *limit = self.extension.profiles.HANDLERS[name]
            return self.ping(lambda: self.answer(tag, lambda session, fields: method(session.extension.profiles, session, fields), limit, fields))
        if tag and "files" in self.capabilities and name in self.extension.new_files.HANDLERS:
            list_files, *limit = self.extension.new_files.HANDLERS[name]
            return self.ping(lambda: self.answer(tag, lambda session, fields: list_files(session.extension.new_files, session, fields), limit, fields))
        handler, *limit = self.HANDLERS.get(name) or self.administration and self.ACCOUNT_HANDLERS.get(name) or [None]
        if tag and handler:
            return self.ping(lambda: self.answer(tag, handler, limit, fields))
        if tag and self.administration and name in self.ACCOUNT_COMMANDS:
            return self.change_account(tag, name, [client.text(field) for field in fields])
        if name in (b"SAY", b"ME", b"TOPIC", b"MSG"):
            style = client.text(self.options(fields[2:]).get(b"style", b"")) if tag and "style" in self.capabilities else ""
            error = self.style_error(fields[1], style)
            if error:
                return self.ping(lambda: self.send(b"211", tag, error))
            answered = self.options(fields[2:]).get(b"reply") if tag and self.has_replies and name in (b"SAY", b"ME") else None
            if answered and (fields[0] != b"1" or not self.can_answer(int(answered))):
                return self.ping(lambda: self.send(b"211", tag, 540))
            if fields[0] == b"1" and name != b"MSG":
                return self.publish(tag, name, fields[1], style, answered and int(answered))
            text = fields[1] if name == b"MSG" or not (tag and "entries" in self.capabilities) else fields[1].replace(b"\n", History.LINE_END)
            if self.has_too_many_lines(fields[1]) and name != b"MSG":
                return self.ping(lambda: self.send(b"211", tag, 542))
            line = name + b" " + fields[0] + client.FS + text + (self.history.add_format(style) if style else b"")
        if name == b"PING":
            self.expected.append(None)
        self.extension.send(self.server_side, line + client.EOT)
        if tag:
            is_too_long = name in (b"SAY", b"ME", b"MSG") and len(fields[1]) > 65536
            self.ping(lambda: self.end(tag, b"542" if is_too_long else b"500"))

    def is_about_boards(self, name, fields):
        if name in (b"EDIT", b"DELETEENTRY"):
            return fields[0].isdigit() and int(fields[0]) in self.boards.posts
        if name in (b"ENTRIES", b"SEEN"):
            return fields[0][:1] in (b"b", b"t")
        return name in self.boards.HANDLERS

    def post_news(self, text):
        """Plain sessions get the topics of the linked board from the server itself."""
        self.extension.send(self.server_side, b"POST " + client.encode(text) + client.EOT)

    def style_error(self, text, style):
        """Why a text can't have the formatting."""
        if not style:
            return 0
        return 516 if "style-text" not in self.rights else 0 if styles.is_valid(text, style) else 542

    def formatted(self, text, style):
        """The text and its formatting as this session gets it."""
        if not style:
            return [text]
        return [text, "style=" + style] if "style" in self.capabilities else [client.text(styles.fallback(text.encode(), style))]

    def has_too_many_lines(self, text):
        return "entries" in self.capabilities and text.count(b"\n") >= History.LINES

    def can_answer(self, number):
        with self.history.lock:
            return self.history.duration > 0 and number in self.history.entries and number >= self.bound

    def publish(self, tag, name, text, style, answered=None):
        is_whole = name == b"TOPIC" or tag and "entries" in self.capabilities
        lines = [text] if is_whole else [line for line in text.split(b"\n") if line]
        if len(text) > 65536 or tag and name != b"TOPIC" and (not text or self.has_too_many_lines(text)):
            return self.ping(lambda: self.send(b"211", tag, 542) if tag else self.send(b"500", "Command Failed"))
        if not self.publishing_count:
            self.history.publishing.acquire()
        self.publishing_count += 1
        kind = {b"SAY": "say", b"ME": "me", b"TOPIC": "topic"}[name]
        for line in lines:
            number = self.history.add(Entry(self, kind, client.text(line), style, answered))
            self.extension.send(self.server_side, name + b" 1" + client.FS + line.replace(b"\n", History.LINE_END) + History.MARK + b"%d" % number + client.EOT)
        self.ping(lambda: self.end_publishing(tag, number if lines else None))

    def end_publishing(self, tag, number):
        self.publishing_count -= 1
        if not self.publishing_count:
            self.history.publishing.release()
        if tag:
            self.end(tag, number=number)
        else:
            self.error = b"0"

    @staticmethod
    def options(fields):
        return dict(field.split(separator, 1) for field in fields for separator in ["=" if isinstance(field, str) else b"="] if separator in field)

    def list_entries(self, fields):
        options = self.options(fields[1:])
        if fields[0] != "c1":
            return [540]
        after, before, limit = int(options.get("after", 0)), int(options.get("before", 2 ** 63)), int(options.get("limit", 50))
        numbers = [number for number in self.history.numbers(self) if after < number < before]
        listed = numbers[:limit] if "after" in options else numbers[-limit:]
        for number in listed:
            entry = self.history.entries[number]
            self.send(b"350", *entry.fields(number, self), *entry.reactions.summary(self))
        return [0, "more=%d" % (len(listed) < len(numbers))]

    def refusal(self, number, may_moderate=False):
        """Why the entry can't be changed."""
        entry = self.history.entries.get(number)
        if not entry or entry.is_deleted or number < self.bound or not self.history.duration:
            return 540
        if may_moderate:
            return 0
        if not entry.is_by(self) or entry.kind == "topic":
            return 516
        return 546 if time.time() - entry.created > History.EDIT_TIME else 0

    def edit(self, fields):
        number, text = int(fields[0]), fields[1]
        style = self.options(fields[2:]).get("style", "") if "style" in self.capabilities else ""
        error = (542 if not text or self.has_too_many_lines(text.encode()) else 0) or self.refusal(number) or self.style_error(text.encode(), style)
        if not error:
            entry = self.history.entries[number]
            entry.text, entry.style, entry.edited = text, style, joining.date()
            self.announce(number, b"353", lambda session: entry.fields(number, session))
        return [error]

    def reactions(self, number):
        """The reactions to an entry of the chat or a board, and the sessions that can read it. None if there is no such entry."""
        if self.boards and number in self.boards.posts:
            post = self.boards.posts[number]
            if not self.boards.access(self, post.board)[0] or post.is_deleted:
                return None
            return post.reactions, self.boards.readers(post.board)
        if self.refusal(number, may_moderate=True):
            return None
        return self.history.entries[number].reactions, [session for session in self.extension.sessions if number >= session.bound]

    def react(self, fields):
        number, emoji, is_added = int(fields[0]), fields[1], fields[2]
        found = self.reactions(number)
        if not self.has_replies or not self.is_member or "react" not in self.rights:
            return [516]
        if not found:
            return [540]
        reactions, readers = found
        error, has_changed = reactions.change(self, emoji, is_added == "1")
        if has_changed:
            count = len(reactions.users.get(emoji, {}))
            for session in readers:
                if session.has_replies:
                    (session.send if session is self else session.send_later)(b"355", number, emoji, is_added, self.nick, self.login, count)
        return [error]

    def list_reactions(self, fields):
        found = self.reactions(int(fields[0]))
        if not found:
            return [540]
        for change in found[0].list(int(fields[0])):
            self.send(b"355", *change)
        return [0]

    def delete(self, fields):
        number = int(fields[0])
        error = self.refusal(number, may_moderate="moderate" in self.rights)
        if not error:
            self.remove(number)
        return [error]

    def remove(self, number):
        entries = self.history.entries
        entry = entries[number]
        if any(each.answered == number for each in entries.values()):
            entry.is_deleted, entry.nick, entry.login, entry.text, entry.style, entry.reactions = True, "", "", "", "", Reactions()
            return self.announce(number, b"353", lambda session: entry.fields(number, session))
        del entries[number]
        self.announce(number, b"354", lambda session: ["c1", number])
        answered = entries.get(entry.answered)
        if answered and answered.is_deleted and not any(each.answered == entry.answered for each in entries.values()):
            self.remove(entry.answered)

    def announce(self, number, code, fields):
        for session in self.extension.sessions:
            if "change" in session.capabilities and number >= session.bound:
                (self.send if session is self else session.send_later)(code, *fields(session))

    def see(self, fields):
        if not self.is_member:
            return [516]
        number = min(int(fields[1]), max(self.history.entries, default=0))
        if number > self.history.markers.get(self.login, 0):
            self.history.markers[self.login] = number
            for session in self.extension.sessions:
                if session is not self and session.is_member and session.login == self.login and "entries" in session.capabilities:
                    session.send_later(b"356", *self.history.marker(session))
        return [0]

    def list_markers(self, fields):
        if not self.is_member:
            return [516]
        self.send(b"356", *self.history.marker(self))
        if "boards" in self.capabilities:
            self.boards.list_markers(self)
        return [0]

    # With what is counted together, and how often this is allowed in a minute.
    HANDLERS = {b"ENTRIES": (list_entries, "entries", 60), b"EDIT": (edit, "changes", 30), b"DELETEENTRY": (delete, "changes", 30),
                b"REACT": (react, "changes", 30), b"REACTIONS": (list_reactions,),
                b"SEEN": (see, "markers", 120), b"MARKERS": (list_markers, "markers", 120)}

    # Accounts, codes and pages

    ACCOUNT_COMMANDS = {b"CREATEUSER": "user", b"EDITUSER": "user", b"DELETEUSER": "user",
                        b"CREATEGROUP": "group", b"EDITGROUP": "group", b"DELETEGROUP": "group"}

    def change_account(self, tag, name, fields):
        kind = self.ACCOUNT_COMMANDS[name]
        if name.startswith(b"DELETE"):
            error, apply = 0, lambda: self.delete_account(kind, fields[0], entries)
            entries = "entries=1" in fields[1:]
            if entries and "moderate" not in self.rights:
                error = 516
            del fields[1:]
        else:
            account = joining.Account(kind, fields)
            rights = self.options(fields[len(account.fields):]).get("rights", "") if "rights" in self.capabilities else ""
            is_online = any(session.is_member and session.login == fields[0] for session in self.extension.sessions)
            error, settings = self.administration.check(self, account, rights, is_online)
            apply = lambda: self.administration.settings.update({account.key: settings})
            fields = account.fields
        if error:
            return self.ping(lambda: self.send(b"211", tag, error))
        self.extension.send(self.server_side, name + b" " + client.FS.join(map(client.encode, fields)) + client.EOT)
        self.ping(lambda: self.end_account(tag, apply))

    def delete_account(self, kind, name, entries):
        self.administration.delete(kind, name)
        if self.boards:
            with self.history.lock:
                for board in self.boards.boards.values():
                    board.access.pop((kind, name), None)
                if entries:
                    self.boards.delete_author(self, name)

    def end_account(self, tag, apply):
        if self.error == b"0":
            apply()
            for session in list(self.extension.sessions):
                session.call_later(session.update_rights)
        self.end(tag)

    def update_rights(self):
        """The server sends a 602, which gets the rights on its way."""
        if self.is_extended and self.administration.rights(self) != self.rights:
            self.extension.send(self.server_side, b"PRIVILEGES" + client.EOT)
        elif self.boards:
            self.update_boards()

    def update_boards(self):
        account = self.administration.read("user", self.login)
        with self.history.lock:
            self.group = account.group if account else ""
            self.boards.update(self, self)

    def register(self, fields):
        if self.login or "account" not in self.capabilities:
            return [516]
        options = self.options(fields[2:])
        if not self.knows_applications:
            options.pop("text", None)
        result = self.administration.register(fields[0], fields[1], options)
        if "waiting=1" in result:
            for session in list(self.extension.sessions):
                if session.knows_applications and "approve-accounts" in session.rights:
                    session.send_later(b"641", *self.administration.application_fields(fields[0], session))
        return result

    def list_applications(self, _):
        if not self.knows_applications or "approve-accounts" not in self.rights:
            return [516]
        applications = self.administration.applications
        for login in sorted(applications, key=lambda login: applications[login]["time"]):
            self.send(b"640", *self.administration.application_fields(login, self))
        return [0]

    def decide(self, fields):
        if not self.knows_applications or "approve-accounts" not in self.rights:
            return [516]
        return self.administration.decide(fields[0], fields[1] == "1")

    def change_password(self, fields):
        if not self.is_member or "change-password" not in self.rights:
            return [516]
        return self.administration.change_password(self.login, *fields)

    def list_codes(self, _):
        if not {"invite", "approve-accounts"} & set(self.rights):
            return [516]
        for number, code in sorted(self.administration.valid_codes().items()):
            if "approve-accounts" in self.rights or code["creator"] == self.login:
                self.send(b"630", *self.administration.code_fields(number))
        return [0]

    def create_code(self, fields):
        if "invite" not in self.rights:
            return [516]
        number, result = self.administration.create_code(self, self.options(fields))
        if number:
            self.send(b"630", *self.administration.code_fields(number), "code=" + self.administration.codes[number]["code"])
        return result

    def delete_code(self, fields):
        if not {"invite", "approve-accounts"} & set(self.rights):
            return [516]
        code = self.administration.codes.get(int(fields[0]))
        if not code or code["creator"] != self.login and "approve-accounts" not in self.rights:
            return [540]
        del self.administration.codes[int(fields[0])]
        return [0]

    def page(self, fields):
        text = fields[0]
        if "page-sysop" not in self.rights:
            return [516]
        if not text.strip("\n") or len(client.encode(text)) > 1000:
            return [542]
        if self.administration.is_over_limit("page", self.login, self.administration.PAGES_PER_HOUR):
            return [541, "retry=3600"]
        self.administration.count("page", self.login)
        receivers = [session for session in self.extension.sessions if session is not self and "answer-pages" in self.administration.rights(session)]
        time = joining.date()
        number = self.administration.store_page(self, text, time)
        if not receivers and not number:
            return [541]
        for session in receivers:
            session.send_later(b"305", self.user_id, text, *["time=" + time] * ("entries" in session.capabilities),
                               *(["page=1"] + ["id=%d" % number] * bool(number)) * ("page" in session.capabilities))
        return [0, "stored=%d" % bool(number), "active=%d" % any(not session.is_idle for session in receivers)]

    def list_pages(self, _):
        if "answer-pages" not in self.rights:
            return [516]
        for number, page in sorted(self.administration.pages.items()):
            self.send(b"380", number, *page["fields"])
        return [0]

    def delete_page(self, fields):
        if "answer-pages" not in self.rights:
            return [516]
        return [0 if self.administration.pages.pop(int(fields[0]), None) else 540]

    ACCOUNT_HANDLERS = {b"REGISTER": (register,), b"PASSWORD": (change_password,), b"CODES": (list_codes,), b"CREATECODE": (create_code,),
                        b"DELETECODE": (delete_code,), b"APPLICATIONS": (list_applications,), b"DECIDE": (decide,), b"PAGE": (page,), b"PAGES": (list_pages,), b"DELETEPAGE": (delete_page,)}

    def begin(self):
        """The login has succeeded. The rights, which come later, tell which entries can be seen."""
        if self.administration:
            self.is_member = self.administration.read("user", self.login).is_member
        with self.history.lock:
            self.bound = self.history.last + 1
            self.extension.sessions.append(self)

    def fields_with_rights(self):
        """The privileges and rights. A right that is new shows older entries, and one that is gone counts at the next login."""
        given = {"all": True, "members": self.is_member, **{
            name: field == b"1" for name, field in zip(harness.PRIVILEGES, self.privileges)}}
        given["kick_users"] |= given["ban_users"]
        settings = self.extension.rights.get(self.login, {})
        self.rights = self.administration.rights(self) if self.administration else [
            name for name, source in self.RIGHTS.items() if settings.get(name, "1" if given[source] else "0") == "1"]
        numbers = sorted(self.history.entries)
        if "read-history" in self.rights:
            self.bound = 0
        elif "read-latest" in self.rights and not self.has_latest:
            self.bound = min(self.bound, numbers[-25] if len(numbers) >= 25 else 0)
        self.has_latest = "read-latest" in self.rights
        return self.privileges + ["effective=" + " ".join(self.rights)]

    def add_entry(self, code, fields):
        """Takes the number out of a message with text, which gets it as an attribute."""
        text, mark, number = fields[-1].partition(History.MARK)
        fields[-1] = text
        entry = None
        style = ""
        if number.startswith(b"f"):
            style = self.history.formats[int(number[1:])]
        elif mark:
            self.history.accept(int(number))
            entry = self.history.entries.get(int(number))
            style = entry.style if entry else ""
        fields[-1:] = self.formatted(client.text(text.replace(History.LINE_END, b"\n")), style)
        if "entries" in self.capabilities:
            if entry:
                fields += ["id=%s" % client.text(number), "time=" + entry.time] + (["member=%d" % entry.is_member] if code == b"341" else entry.reply(self))
            elif code != b"341":
                fields.append("time=" + joining.date())

    def receive_message(self, line):
        code, _, rest = line.partition(b" ")
        fields = rest.split(client.FS)
        if code == b"510" and self.is_waiting:
            return self.send(b"545", "Waiting For Approval")
        if code == b"201":
            self.user_id = client.text(fields[0])
            self.begin()
            if self.extension.profiles:
                attributes = self.extension.profiles.log_in(self)
                fields += attributes if "profile" in self.capabilities else []
        if code in (b"300", b"301", b"305", b"341"):
            self.add_entry(code, fields)
        if code == b"202":
            end = self.expected.pop(0)
            return end() if end else self.send(code, *fields)
        if code == b"602":
            self.posts_news = fields[harness.PRIVILEGES.index("post_news")] == b"1"
        if code == b"322" and "boards" in self.capabilities and self.boards.news_board:
            return None         # it is a topic
        if code in (b"300", b"301") and "entries" not in self.capabilities:
            for text in filter(None, fields[2].split("\n")):
                self.send(code, *fields[:2], text, *fields[3:])
            return None
        if not self.is_extended:
            return self.send(code, *fields)
        path = client.text(fields[0])
        if code.startswith(b"5"):
            if self.expected and self.expected[0]:
                if self.error == b"0":
                    self.error = code
                return
            if code == b"500" and len(self.queued) == 1:
                path, tag = self.queued.popitem()
                return self.send(b"405", path, int(self.transfers[path][1]), code, "tag=%s" % tag)
        elif code == b"602":
            self.privileges = fields
            with self.history.lock:
                fields = self.fields_with_rights()
            if not {"rights", "change"} & set(self.capabilities):
                fields.pop()
        elif code in (b"600", b"601") and self.administration:
            fields += self.administration.attributes("user" if code == b"600" else "group", path, self)
        elif code in (b"302", b"310"):
            fields += ["member=%d" % (fields[6] != b"guest"), "extended=1", "later"]
        elif code in (b"400", b"401") and path in self.transfers:
            tag, is_upload = self.transfers[path]
            self.queued.pop(path, None)
            if code == b"401":
                self.queued[path] = tag
            else:
                self.extension.claims[fields[2]] = (self, tag, path, is_upload)
            fields.append("tag=%s" % tag)
        self.send(code, *fields)
        if code == b"602" and self.boards:
            self.update_boards()


class Proxy:
    """Passes connections on to a server and the next port, until it is told to break them."""

    def __init__(self, target):
        self.port, self.lock = harness.reserve_ports()
        self.target = target
        self.faults = []
        self.released = threading.Event()
        self.passing = threading.Event()
        self.passing.set()
        self.connections = []
        self.transfers = []
        for offset in (0, 1):
            listener = socket.create_server(("127.0.0.1", self.port + offset))
            threading.Thread(target=self.accept, args=(listener, offset), daemon=True).start()

    def accept(self, listener, offset):
        while True:
            client_side, _ = listener.accept()
            server_side = socket.create_connection(("127.0.0.1", self.target + offset))
            pair = (client_side, server_side)
            self.connections.append(pair)
            fault = None
            if offset == 1:
                self.transfers.append(pair)
                if self.faults:
                    fault = self.faults[0] if self.faults[0][0] == "slow" else self.faults.pop(0)
            if fault and fault[0] == "reset":
                threading.Thread(target=self.reset, args=(*pair, fault[1]), daemon=True).start()
                continue
            ends = (threading.Event(), threading.Event())
            for (source, destination), (end, other_end) in zip((pair, pair[::-1]), (ends, ends[::-1])):
                threading.Thread(target=self.copy, args=(source, destination, fault, pair, end, other_end), daemon=True).start()

    def copy(self, source, destination, fault, pair, end, other_end):
        kind, limit = fault or (None, 0)
        count = 0
        try:
            while data := source.recv(65536):
                if kind == "slow":
                    time.sleep(len(data) / limit)
                rest = b""
                if kind in ("cut", "swallow", "hold"):
                    data, rest = data[:limit - count], data[limit - count:]
                self.passing.wait()
                destination.sendall(data)
                count += len(data)
                if kind not in (None, "slow") and count >= limit:
                    if kind == "cut":
                        return self.close(pair)
                    if kind == "swallow":
                        return self.swallow(source, pair)
                    self.released.wait()
                    destination.sendall(rest)
                    kind = None
            destination.shutdown(socket.SHUT_WR)
        except OSError:
            # What the other side said before it closed the connection must still arrive.
            end.set()
            other_end.wait(10)
            self.close(pair)
        finally:
            end.set()

    @staticmethod
    def reset(client_side, server_side, limit):
        count = 0
        try:
            while True:
                readable, _, _ = select.select([client_side, server_side], [], [])
                if server_side in readable:
                    data = server_side.recv(65536)
                    if not data:
                        break
                    if count < limit:
                        client_side.sendall(data)
                if client_side in readable:
                    data = client_side.recv(65536)
                    if not data:
                        break
                    count += len(data)
                    server_side.sendall(data)
        except OSError:
            pass
        client_side.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        client_side.close()
        server_side.close()

    @staticmethod
    def close(pair):
        for connection in pair:
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def swallow(self, source, pair):
        source.settimeout(0.5)
        try:
            while source.recv(65536):
                pass
        except TimeoutError:
            pass
        self.close(pair)

    def order(self, command, arguments):
        if command == "drop":
            self.drop()
        elif command == "lose":
            self.lose()
        elif command == "release":
            self.released.set()
        else:
            self.released.clear()
            self.faults = [(command, int(number)) for number in arguments]

    def drop(self):
        for pair in self.connections:
            self.close(pair)
        self.passing.set()

    def lose(self):
        """Ends the transfers, and nothing passes on other connections until these are dropped."""
        self.passing.clear()
        for pair in self.transfers:
            self.close(pair)


def run_proxied(version):
    wired = Wired(version)
    try:
        proxy = Proxy(wired.port)
        print(proxy.port, flush=True)
        print(wired.server.file(), flush=True)
        for line in sys.stdin:
            command, *arguments = line.split()
            if command == "new-guest":
                wired.set_default_guest()
            else:
                proxy.order(command, arguments)
            print("ok", flush=True)
    finally:
        wired.dispose()


class HostileFiles:
    """Files that do something wrong, each in the way that its name says."""

    CONTENT = b"content" * 1000

    def __init__(self, certificate=None):
        self.requested = set()      # paths
        self.described = set()
        self.claimed = set()
        self.server = hostileserver.HostileServer(transfer_certificate=certificate, transfer=self.transfer, replies={
            "PRIVILEGES": [(602, *[1] * 18, 0, 0, 0, 0, 1)],
            "LIST": self.list,
            "LISTRECURSIVE": self.list_recursively,
            "STAT": self.stat,
            "GET": self.get,
            "COMMENT": [(500, "Command Failed")],
            "SAY": [(500, "Command Failed")],
            "PUT": lambda arguments: [(400, arguments[0], 0 if "far" not in arguments[0] else 10 ** 12, arguments[0])],
        })

    @staticmethod
    def file(path):
        return (410, path, 0, 7000, "", "")

    def list(self, arguments):
        names = ["fine", "far", "endless", "short", "refused", "queued", "a\u202eb", "../outside", "sub/inside"]
        return [self.file("/" + name) for name in names] + [(410, "/folder", 1, 3, "", ""), (411, arguments[0], 0)]

    def list_recursively(self, arguments):
        folder = arguments[0]
        if folder == "/pair":
            return [self.file("/pair/fine"), self.file("/pair/dropped"), self.file("/pair/hurried slow"), (411, folder, 0)]
        paths = ["/fine", "/../../outside", "/..", "/sub/../../outside", "/link/outside", "/sub/deep/fine", "/./fine", "/a\u202eb"]
        return [self.file(folder + path) for path in paths] + [self.file("/elsewhere"), (411, folder, 0)]

    def content(self, path):
        return self.CONTENT * 2 if "growing" in path or "late" in path else self.CONTENT

    def stat(self, arguments):
        path = arguments[0]
        # It grows after the first look.
        content = self.content(path) if path in self.described else self.CONTENT
        self.described.add(path)
        return [(402, path, 0, len(content), "", "", hashlib.sha1(content).hexdigest(), "")]

    def get(self, arguments):
        path = arguments[0]
        is_first = path not in self.requested
        self.requested.add(path)
        if "full" in path and is_first:
            return [(523, "Queue Limit Exceeded")]
        if "failing" in path and is_first:
            threading.Timer(0.3, self.server.send, args=((500, "Command Failed"),)).start()
            return [(401, path, 1)]
        if "dropped" in path and is_first:
            threading.Timer(0.2, self.server.control.shutdown, args=(socket.SHUT_RDWR,)).start()
            return [(401, path, 1)]
        if "hurried" in path:
            return [(401, path, 1), (400, path, 0, path)]
        if "far" in path:
            return [(400, path, 10 ** 12, path)]
        if "refused" in path:
            return [(516, "Permission Denied")]
        if "patient" in path:
            return [(401, path, 1)] if is_first else [(516, "Permission Denied")]
        if "queued" in path:
            return [(401, path, 3), (401, "/nothing", 1), (400, "/nothing", 0, "x")]
        return [(400, path, 0, path)]

    def transfer(self, connection, data):
        path = client.text(data)
        if "short" in path:
            connection.sendall(self.CONTENT[:100])
        elif "endless" in path:
            for _ in range(200):
                connection.sendall(self.CONTENT)
        elif "late" in path and data not in self.claimed:
            self.claimed.add(data)
            connection.sendall(self.CONTENT)
            time.sleep(4)
        elif "slow" in path:
            connection.sendall(self.CONTENT[:100])
            time.sleep(1.5)
            connection.sendall(self.CONTENT[100:])
        else:
            connection.sendall(self.content(path))


def run_hostile(is_extended=False, certificate=None):
    files = HostileFiles(certificate)
    print(Extension(files.server.port).port if is_extended else files.server.port, flush=True)
    sys.stdin.read()
    # An impostor must not have got anything.
    received = files.server.transfers
    files.server.close()
    if certificate and any(received):
        sys.exit("a transfer was claimed: %r" % received)


def run_tracker():
    tracker = harness.Tracker({"allow multiple": "yes"}, categories="Chat\nRegional\nRegional/Europe\n")
    connections = []
    try:
        tracker.start()
        print(tracker.port, flush=True)
        for line in sys.stdin:
            connection = tracker.connect()
            connections.append(connection)
            connection.request("HELLO", reply=200)
            category, url, name, description = line.rstrip("\n").split("|")
            connection.request("REGISTER", category, url, name, "1000000", description, reply=700)
            print("ok", flush=True)
    finally:
        for connection in connections:
            connection.close()
        tracker.dispose()


def receive_upload(connection, data):
    """Takes what is uploaded, and ends the connection when nothing more comes, like the real server."""
    connection.settimeout(0.3)
    try:
        while data:
            data = connection.recv(65536)
    except TimeoutError:
        pass
    try:
        connection.unwrap()
    except OSError:
        pass    # the client doesn't answer that


def run_scripted():
    server = hostileserver.HostileServer(transfer=receive_upload)
    server.received = Output()
    server.replies = {}
    print(server.port, flush=True)
    for line in sys.stdin:
        try:
            if line.strip():
                server.send(base64.b64decode(line))
            else:
                server.control.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass    # the client has already closed the connection
    server.close()


def run_silent():
    port, lock = harness.reserve_ports()
    with lock, socket.create_server(("127.0.0.1", port)) as listener:
        print(port, flush=True)
        threading.Thread(target=wait_for_closing, args=(listener,), daemon=True).start()
        sys.stdin.read()


def wait_for_closing(listener):
    while True:
        try:
            connection, _ = listener.accept()
        except OSError:
            return
        while connection.recv(65536):
            pass
        print("closed", flush=True)


version = sys.argv[2] if len(sys.argv) > 2 else "plain"

{
    "wired": lambda: run_wired(version, *sys.argv[3:]),
    "joining": lambda: run_joining(*sys.argv[2:]),
    "trackerd": run_tracker,
    "proxied": lambda: run_proxied(version),
    "scripted": run_scripted,
    "hostile": lambda: run_hostile(version != "plain"),
    "impostor": lambda: run_hostile(certificate=os.path.join(REPOSITORY, "tests", "wire", "fixtures", "other-certificate.pem")),
    "silent": run_silent,
}[sys.argv[1]]()
