"""Runs a server for the Swift tests until its standard input ends.

  server.py wired | proxied | trackerd | scripted | hostile | impostor | silent [extended]
  server.py joining [invite | open | off]

The first line of output is the port. A scripted server says nothing by itself: a line of input is a
base64 encoded reply, and an empty one closes the connection. Every command that it receives is a
line of output, encoded in the same way.

A tracker registers a server for each line "category|url|name|description", and answers with "ok".

A proxied server is wired behind a proxy, and prints its folder with files after the port. These lines of input
say what happens to the next transfer connection, and "ok" is the answer to each:

  cut N      it breaks after N bytes of either side
  swallow N  the server gets N bytes, but the client can send everything before the connection ends
  hold N     nothing moves after N bytes, until the line "release"
  slow N     like all later ones, it moves at most N bytes in a second
  drop       all connections end, also those that exist

With "extended", clients can use Wired 1.2 with a wired, proxied or hostile server, and otherwise only Wired 1.1. What the
server doesn't do itself, an Extension in front of it does.

A joining server is wired for Wired 1.2 with rights, new accounts and pages, see joining.py. The group for new accounts is
"newcomers". A line of input is another mode for the registration, and "ok" is the answer. Whoever has the nick "Idle" is idle.

A hostile server answers everything by itself, see HostileFiles, and an impostor does the same with another
certificate for transfers. A silent server accepts connections, but no TLS, and prints
"closed" when one has ended.
"""

import base64
import hashlib
import os
import queue
import select
import socket
import ssl
import sys
import threading
import time

REPOSITORY = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path[:0] = [os.path.join(REPOSITORY, "tests", folder) for folder in ("integration", "wire")]

import boards
import client
import harness
import hostileserver
import joining
import styles


class Output(list):
    """Prints the commands that a server adds."""

    def append(self, item):
        command, arguments = item
        line = b" ".join([client.encode(command)] + ([client.FS.join(map(client.encode, arguments))] if any(arguments) else []))
        print(base64.b64encode(line).decode(), flush=True)


def run_wired(is_extended):
    server = harness.WiredServer()
    try:
        server.start()
        print(port_for_version(server, is_extended), flush=True)
        sys.stdin.read()
    finally:
        server.dispose()


def run_joining(mode="invite", *options):
    newcomers = harness.group_fields("newcomers", get_user_info=1, download=1)
    server = harness.WiredServer(groups=harness.account_line(newcomers))
    try:
        server.start()
        administration = joining.Administration(server, mode)
        extension = Extension(server.port, server.file(), administration=administration)
        if "boards" in options:
            extension.boards = boards.Boards(administration, extension.history, administration.news())
        print(extension.port, flush=True)
        for line in sys.stdin:
            order, *arguments = line.split()
            with extension.history.lock:
                if order == "fill":
                    author = next(session for session in extension.history.sessions if session.nick == arguments[0])
                    extension.boards.fill(arguments[1], int(arguments[2]), int(arguments[3]), author)
                elif order == "outdate":
                    for session in extension.boards.readers(extension.boards.boards[int(arguments[0])], "change"):
                        session.send_later(b"357", "b" + arguments[0])
                else:
                    administration.mode = order
                    for session in list(extension.history.sessions):
                        if session.is_extended:
                            session.send_later(b"210", *session.agreement())
            print("ok", flush=True)
    finally:
        server.dispose()


def port_for_version(server, is_extended):
    """The port where the server uses Wired 1.2 if the client offers it, or never does."""
    with server.connect() as connection:
        connection.hello()
        connection.send("CLIENT", "Test/1.0", Extension.HEADING)
        connection.send("PING")
        knows_extensions = connection.wait_for(202, 210).code == 210
    return server.port if knows_extensions == is_extended else Extension(server.port, server.file(), is_extended).port


class Extension:
    """Speaks Wired 1.2 with clients that offer it, for a server that only knows Wired 1.1. Or it hides what clients offer.

    It has the framework "x1" with some capabilities. After each command with a tag it sends a ping of its own to the
    server, whose reply is the end of the command.
    """

    HEADING = "x1 draft=1"
    CAPABILITIES = ("rights", "transfers", "entries", "change", "style")
    PARAMETERS = "protocol=1.2 command=262144 text=65536 store=Test1 history=604800 latest=25 edit=900 styles=256 later=1"

    def __init__(self, target, folder=None, agrees=True, administration=None):
        self.port, self.lock = harness.reserve_ports()
        self.target = target
        self.agrees = agrees
        self.folder = folder        # with the files of the server, if they exist
        self.administration = administration    # what it knows about accounts, if it does
        self.boards = None
        self.claims = {}            # what the transfers are about, by hash
        self.history = History()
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
        client_side.setblocking(True)
        client_side.unwrap()


class Entry:
    def __init__(self, session, kind, text, style):
        self.session, self.kind, self.text, self.style = session, kind, text, style
        self.nick, self.login, self.is_member = session.nick, session.login, session.is_member
        self.created = time.time()
        self.time, self.edited = joining.date(), None

    def is_by(self, session):
        return self.login == session.login if session.is_member else self.session is session

    def fields(self, number, session):
        """The entry as the session gets it."""
        text, *attributes = session.formatted(self.text, self.style)
        return ["c1", number, self.kind, self.time, self.nick, self.login, text, "member=%d" % self.is_member] + (
            ["edited=" + self.edited] if self.edited else []) + attributes


class History:
    """The stored public chat. The server gets the number of an entry behind its text, and sends it back to everybody."""

    MARK = b"\x02"

    def __init__(self):
        self.lock = threading.RLock()           # for everything here
        self.publishing = threading.Lock()      # held while a session says something, so that all get it in the same order
        self.last = 0
        self.pending = {}                       # what the server has not accepted yet
        self.entries = {}
        self.formats = []                       # of messages and private chats, which are not stored
        self.markers = {}                       # by login
        self.sessions = []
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

    def numbers(self, session):
        return [number for number in sorted(self.entries) if number >= session.bound]

    def marker(self, session):
        marker = self.markers.get(session.login, 0)
        unread = [number for number in self.numbers(session) if number > marker and not self.entries[number].is_by(session)]
        return ["c1", marker, len(unread)]


class ExtendedSession:
    def __init__(self, extension, client_side, server_side):
        self.extension = extension
        self.history = extension.history
        self.capabilities = ()
        self.nick = self.login = ""
        self.is_member = False
        self.bound = 0              # the first entry that can be seen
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
        self.rights = []
        self.transfers = {}         # tag and direction of the latest request, by path
        self.queued = {}            # tags by path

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

    def agreement(self):
        """The fields of a 210."""
        parameters = Extension.PARAMETERS + (" register=" + self.administration.mode if "account" in self.capabilities else "")
        return " ".join([Extension.HEADING] + [name + "=1" for name in self.capabilities]), parameters

    def end_transfer(self, tag, path, is_upload, code):
        self.send_later(b"405", path, int(is_upload), code, "tag=%s" % tag)

    def close(self):
        with self.history.lock:
            if self in self.history.sessions:
                self.history.sessions.remove(self)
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

    def answer(self, tag, handler, fields):
        with self.history.lock:
            topic = self.history.topic
            code, *attributes = handler([client.text(field) for field in fields])
            is_topic_gone = topic and topic not in self.history.entries
        if is_topic_gone:
            self.history.topic = None
            self.publish(None, b"TOPIC", b"", "")
        self.send(b"211", tag, code, *attributes)

    def receive_command(self, line):
        tag = None
        if self.is_extended and line.startswith(b"@"):
            tag, _, line = line[1:].partition(b" ")
        name, _, rest = line.partition(b" ")
        fields = rest.split(client.FS)
        if name == b"CLIENT" and len(fields) > 1:
            if self.extension.agrees and client.text(fields[1]).startswith(Extension.HEADING + " "):
                self.is_extended = True
                offered = client.text(fields[1]).split()
                known = Extension.CAPABILITIES + (("account", "page") if self.administration else ()) + (("boards",) if self.boards else ())
                self.capabilities = [name for name in known if name + "=1" in offered]
                self.send(b"210", *self.agreement())
            line = name + b" " + fields[0]
        if tag and name in (b"GET", b"PUT"):
            self.transfers[client.text(fields[0])] = (client.text(tag), name == b"PUT")
        if name == b"NICK":
            self.nick = client.text(fields[0])
        if name == b"USER":
            self.login = client.text(fields[0])
            self.is_member = self.login != "guest"
        if tag and "boards" in self.capabilities and self.is_about_boards(name, fields):
            handler = self.boards.HANDLERS.get(name) or self.ENTRY_HANDLERS[name]
            if name == b"SEEN":
                # The client may close the connection right after it.
                with self.history.lock:
                    result = self.boards.handle(handler, self, [client.text(field) for field in fields])
                return self.ping(lambda: self.send(b"211", tag, *result))
            return self.ping(lambda: self.answer(tag, lambda fields: self.boards.handle(handler, self, fields), fields))
        if name == b"POST" and self.boards and self.boards.news_board and self.posts_news:
            with self.history.lock:
                self.boards.add(self, self.boards.news_board, client.text(fields[0]))
        handler = self.HANDLERS.get(name) or self.administration and self.ACCOUNT_HANDLERS.get(name)
        if tag and handler:
            return self.ping(lambda: self.answer(tag, handler.__get__(self), fields))
        if tag and self.administration and name in self.ACCOUNT_COMMANDS:
            return self.change_account(tag, name, [client.text(field) for field in fields])
        if name in (b"SAY", b"ME", b"TOPIC", b"MSG"):
            style = client.text(self.options(fields[2:]).get(b"style", b"")) if tag and "style" in self.capabilities else ""
            error = self.style_error(fields[1], style)
            if error:
                return self.ping(lambda: self.send(b"211", tag, error))
            if fields[0] == b"1" and name != b"MSG":
                return self.publish(tag, name, fields[1], style)
            line = name + b" " + fields[0] + client.FS + fields[1] + (self.history.add_format(style) if style else b"")
        if name == b"PING":
            self.expected.append(None)
        self.extension.send(self.server_side, line + client.EOT)
        if tag:
            is_too_long = name in (b"SAY", b"ME", b"MSG") and len(fields[1]) > 65536
            self.ping(lambda: self.end(tag, b"542" if is_too_long else b"500"))

    ENTRY_HANDLERS = {b"ENTRIES": boards.Boards.list_entries, b"EDIT": boards.Boards.edit, b"DELETEENTRY": boards.Boards.delete,
                      b"SEEN": boards.Boards.see}

    def is_about_boards(self, name, fields):
        if name in (b"EDIT", b"DELETEENTRY"):
            return fields[0].isdigit() and int(fields[0]) in self.boards.posts
        return name in self.boards.HANDLERS or name in self.ENTRY_HANDLERS and fields[0][:1] in (b"b", b"t")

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

    def publish(self, tag, name, text, style):
        lines = [text] if name == b"TOPIC" else [line for line in text.split(b"\n") if line]
        if len(text) > 65536 or tag and "entries" in self.capabilities and lines != [text]:
            return self.ping(lambda: self.send(b"211", tag, 542) if tag else self.send(b"500", "Command Failed"))
        if not self.publishing_count:
            self.history.publishing.acquire()
        self.publishing_count += 1
        kind = {b"SAY": "say", b"ME": "me", b"TOPIC": "topic"}[name]
        for line in lines:
            number = self.history.add(Entry(self, kind, client.text(line), style))
            self.extension.send(self.server_side, name + b" 1" + client.FS + line + History.MARK + b"%d" % number + client.EOT)
        self.ping(lambda: self.end_publishing(tag, number if lines else None))

    def end_publishing(self, tag, number):
        self.publishing_count -= 1
        if not self.publishing_count:
            self.history.publishing.release()
        if tag:
            self.end(tag, number=number)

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
            self.send(b"350", *self.history.entries[number].fields(number, self))
        return [0, "more=%d" % (len(listed) < len(numbers))]

    def refusal(self, number, may_moderate=False):
        """Why the entry can't be changed."""
        entry = self.history.entries.get(number)
        if not entry or number < self.bound:
            return 540
        if may_moderate:
            return 0
        if not entry.is_by(self) or entry.kind == "topic":
            return 516
        return 546 if time.time() - entry.created >= 900 else 0

    def edit(self, fields):
        number, text = int(fields[0]), fields[1]
        style = self.options(fields[2:]).get("style", "") if "style" in self.capabilities else ""
        error = self.refusal(number) or (542 if not text or "\n" in text else 0) or self.style_error(text.encode(), style)
        if not error:
            entry = self.history.entries[number]
            entry.text, entry.style, entry.edited = text, style, joining.date()
            self.announce(number, b"353", lambda session: entry.fields(number, session))
        return [error]

    def delete(self, fields):
        number = int(fields[0])
        error = self.refusal(number, may_moderate="moderate" in self.rights)
        if not error:
            del self.history.entries[number]
            self.announce(number, b"354", lambda session: ["c1", number])
        return [error]

    def announce(self, number, code, fields):
        for session in self.history.sessions:
            if "change" in session.capabilities and number >= session.bound:
                (self.send if session is self else session.send_later)(code, *fields(session))

    def see(self, fields):
        if not self.is_member:
            return [516]
        number = min(int(fields[1]), max(self.history.entries, default=0))
        if number > self.history.markers.get(self.login, 0):
            self.history.markers[self.login] = number
            for session in self.history.sessions:
                if session is not self and session.login == self.login and "entries" in session.capabilities:
                    session.send_later(b"356", *self.history.marker(session))
        return [0]

    def list_markers(self, fields):
        if not self.is_member:
            return [516]
        self.send(b"356", *self.history.marker(self))
        if "boards" in self.capabilities:
            self.boards.list_markers(self)
        return [0]

    HANDLERS = {b"ENTRIES": list_entries, b"EDIT": edit, b"DELETEENTRY": delete, b"SEEN": see, b"MARKERS": list_markers}

    # Accounts, codes and pages

    ACCOUNT_COMMANDS = {b"CREATEUSER": "user", b"EDITUSER": "user", b"DELETEUSER": "user",
                        b"CREATEGROUP": "group", b"EDITGROUP": "group", b"DELETEGROUP": "group"}

    def change_account(self, tag, name, fields):
        kind = self.ACCOUNT_COMMANDS[name]
        if name.startswith(b"DELETE"):
            error, apply = 0, lambda: self.delete_account(kind, fields[0])
        else:
            account = joining.Account(kind, fields)
            rights = self.options(fields[len(account.fields):]).get("rights", "") if "rights" in self.capabilities else ""
            error, settings = self.administration.check(self, account, rights)
            apply = lambda: self.administration.settings.update({account.key: settings})
            fields = account.fields
        if error:
            return self.ping(lambda: self.send(b"211", tag, error))
        self.extension.send(self.server_side, name + b" " + client.FS.join(map(client.encode, fields)) + client.EOT)
        self.ping(lambda: self.end_account(tag, apply))

    def delete_account(self, kind, name):
        self.administration.delete(kind, name)
        if self.boards:
            with self.history.lock:
                for board in self.boards.boards.values():
                    board.access.pop((kind, name), None)
                if kind == "user":
                    self.boards.delete_author(self, name)

    def end_account(self, tag, apply):
        if self.error == b"0":
            apply()
            for session in list(self.history.sessions):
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
        return self.administration.register(fields[0], fields[1], self.options(fields[2:]))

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
        number, error = self.administration.create_code(self.login, self.options(fields))
        if number:
            self.send(b"630", *self.administration.code_fields(number), "code=" + self.administration.codes[number]["code"])
        return [error]

    def delete_code(self, fields):
        if not {"invite", "approve-accounts"} & set(self.rights):
            return [516]
        code = self.administration.valid_codes().get(int(fields[0]))
        if not code or code["creator"] != self.login and "approve-accounts" not in self.rights:
            return [540]
        del self.administration.codes[int(fields[0])]
        return [0]

    def page(self, fields):
        text = fields[0]
        if "page-sysop" not in self.rights:
            return [516]
        if not text or len(client.encode(text)) > 1000:
            return [542]
        if self.administration.is_over_limit("page", self.login, self.administration.PAGES_PER_HOUR):
            return [541, "retry=3600"]
        receivers = [session for session in self.history.sessions if session is not self and "answer-pages" in self.administration.rights(session)]
        is_stored = all(session.nick == "Idle" for session in receivers) and self.administration.store_page(self, text)
        if not receivers and not is_stored:
            return [541]
        self.administration.count("page", self.login)
        for session in receivers:
            session.send_later(b"305", self.user_id, text, *["page=1"] * ("page" in session.capabilities))
        return [0, "stored=%d" % is_stored]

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

    ACCOUNT_HANDLERS = {b"REGISTER": register, b"PASSWORD": change_password, b"CODES": list_codes, b"CREATECODE": create_code,
                        b"DELETECODE": delete_code, b"PAGE": page, b"PAGES": list_pages, b"DELETEPAGE": delete_page}

    def begin(self):
        """The login has succeeded. Guests only see the latest entries."""
        if self.administration:
            self.is_member = self.administration.read("user", self.login).is_member
        with self.history.lock:
            numbers = sorted(self.history.entries)
            self.bound = 0 if self.is_member or len(numbers) < 25 else numbers[-25]
            self.history.sessions.append(self)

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
        fields[-1:] = self.formatted(client.text(text), style)
        if "entries" in self.capabilities:
            if entry:
                fields += ["id=%s" % client.text(number), "time=" + entry.time] + (["member=%d" % entry.is_member] if code == b"341" else [])
            elif code != b"341":
                fields.append("time=" + joining.date())

    def receive_message(self, line):
        code, _, rest = line.partition(b" ")
        fields = rest.split(client.FS)
        if code == b"201":
            self.user_id = client.text(fields[0])
            self.begin()
        if code in (b"300", b"301", b"305", b"341"):
            self.add_entry(code, fields)
        if code == b"202":
            end = self.expected.pop(0)
            return end() if end else self.send(code, *fields)
        if code == b"602":
            self.posts_news = fields[harness.PRIVILEGES.index("post_news")] == b"1"
        if code == b"322" and "boards" in self.capabilities and self.boards.news_board:
            return None         # it is a topic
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
        elif code == b"602" and "rights" in self.capabilities:
            if self.administration:
                self.rights = self.administration.rights(self)
            else:
                self.rights = ["read-latest"] + ["read-history"] * self.is_member + ["moderate"] * (fields[3] == b"1") + (
                    ["style-text"] * (self.nick != "Plain"))
            fields.append("effective=" + " ".join(self.rights))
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
        self.fault = None
        self.released = threading.Event()
        self.connections = []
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
                fault = self.fault
                if fault and fault[0] != "slow":
                    self.fault = None
            for source, destination in (pair, pair[::-1]):
                threading.Thread(target=self.copy, args=(source, destination, fault, pair), daemon=True).start()

    def copy(self, source, destination, fault, pair):
        kind, limit = fault or (None, 0)
        count = 0
        try:
            while data := source.recv(65536):
                if kind == "slow":
                    time.sleep(len(data) / limit)
                if kind == "swallow":
                    data = data[:limit - count]
                destination.sendall(data)
                count += len(data)
                if kind not in (None, "slow") and count >= limit:
                    if kind == "cut":
                        return self.close(pair)
                    if kind == "swallow":
                        return self.swallow(source, pair)
                    self.released.wait()
                    kind = None
            destination.shutdown(socket.SHUT_WR)
        except OSError:
            self.close(pair)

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
        elif command == "release":
            self.released.set()
        else:
            self.released.clear()
            self.fault = (command, int(arguments[0]))

    def drop(self):
        for pair in self.connections:
            self.close(pair)


def run_proxied(is_extended):
    server = harness.WiredServer()
    try:
        server.start()
        proxy = Proxy(port_for_version(server, is_extended))
        print(proxy.port, flush=True)
        print(server.file(), flush=True)
        for line in sys.stdin:
            command, *arguments = line.split()
            proxy.order(command, arguments)
            print("ok", flush=True)
    finally:
        server.dispose()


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
    """Takes what is uploaded, and closes the connection when nothing more comes."""
    connection.settimeout(0.3)
    try:
        while data:
            data = connection.recv(65536)
    except TimeoutError:
        pass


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


is_extended = sys.argv[2:] == ["extended"]

{
    "wired": lambda: run_wired(is_extended),
    "joining": lambda: run_joining(*sys.argv[2:]),
    "trackerd": run_tracker,
    "proxied": lambda: run_proxied(is_extended),
    "scripted": run_scripted,
    "hostile": lambda: run_hostile(is_extended),
    "impostor": lambda: run_hostile(certificate=os.path.join(REPOSITORY, "tests", "wire", "fixtures", "other-certificate.pem")),
    "silent": run_silent,
}[sys.argv[1]]()
