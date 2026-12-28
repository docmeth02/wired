"""Client for the Wired 1.x text protocol, used by the integration tests.

Client to server:  COMMAND arg<FS>arg<EOT>
Server to client:  NNN arg<FS>arg<EOT>

After negotiate(), a session is an extended one. Commands can have a tag then, and messages attributes.
"""

import collections
import hashlib
import socket
import ssl
import struct
import sys
import time
import unittest

EOT = b"\x04"
FS = b"\x1c"
GS = b"\x1d"
RS = b"\x1e"

TIMEOUT = 30.0
CHECKSUM_SIZE = 1024 * 1024     # WD_FILES_CHECKSUM_SIZE
# The original clients send uploads in writes of this size.
UPLOAD_CHUNK = 8192

# Fields of a 302 (join) and 310 (user list) message.
USER_FIELDS = ("cid", "uid", "idle", "admin", "icon", "nick", "login", "ip", "host", "status", "image")
# Fields of a 304 (status change) message.
STATUS_FIELDS = ("uid", "idle", "admin", "icon", "nick", "status")
# Fields of a 308 (user info) message.
INFO_FIELDS = ("uid", "idle", "admin", "icon", "nick", "login", "ip", "host", "version", "cipher", "bits",
               "login_time", "idle_time", "downloads", "uploads", "status", "image")
# Fields of 410 (list) and 420 (search) messages.
FILE_FIELDS = ("path", "type", "size", "created", "modified")
STAT_FIELDS = FILE_FIELDS + ("checksum", "comment")
# Fields of a 350 (entry), 352 (new entry) and 353 (changed entry) message.
ENTRY_FIELDS = ("conversation", "id", "type", "time", "nick", "login", "text")
# Fields of a 720 (tracker server list) message.
TRACKER_FIELDS = ("category", "url", "name", "users", "bandwidth", "guest", "download", "files", "size",
                  "description")


# The extension of a client for all that the server implements, and of one that only wants tags.
EXTENSION = "x1 draft=1 transfers=1 entries=1 style=1 change=2 rights=1 account=2 page=1 boards=1 profile=1 files=1 settings=1 monitor=1 events=1"
TAGS_ONLY = "x1 draft=1"
# Fields before the attributes, in the messages that can have some in an extended session.
FIELDS_BEFORE_ATTRIBUTES = {201: 1, 211: 2, 300: 3, 301: 3, 302: 11, 305: 2, 310: 11, 341: 6, 350: 7, 352: 7, 353: 7, 354: 2, 355: 6, 356: 3,
                            357: 1, 360: 2, 361: 2, 362: 1, 370: 3, 371: 1, 380: 5, 400: 3, 401: 2, 403: 2, 404: 2, 405: 3, 420: 5, 600: 26, 601: 24, 602: 23, 630: 4, 640: 3, 641: 3,
                            650: 2, 651: 2, 660: 4, 661: 4, 662: 3, 670: 3}
ERRORS = {500: "Command Failed", 501: "Command Not Recognized", 503: "Syntax Error", 510: "Login Failed", 511: "Banned",
          512: "Client Not Found", 513: "Account Not Found", 514: "Account Exists", 515: "Cannot Be Disconnected",
          516: "Permission Denied", 520: "File or Directory Not Found", 521: "File or Directory Exists",
          522: "Checksum Mismatch", 523: "Queue Limit Exceeded", 540: "Not Found", 541: "Too Many Requests",
          542: "Content Refused", 543: "Invalid Invitation", 544: "Registration Closed", 545: "Waiting for Approval", 546: "Too Late"}

# Set by `run.py --tagged`: login() negotiates tags, and every command after it gets one. For the tests, the results look
# like the replies to commands without a tag.
TAGGED = False


class ProtocolError(Exception):
    pass


class ConnectionClosed(ProtocolError):
    """The server closed the connection."""


class ReplyTimeout(ProtocolError):
    """The expected message did not arrive in time."""


class CommandFailed(ProtocolError):
    """The server sent an error (5xx) nobody was waiting for."""

    def __init__(self, message):
        super().__init__("server replied %s" % (message,))
        self.code = message.code


class Message(collections.namedtuple("Message", "code fields")):
    """`attributes` is only used in extended sessions."""

    attributes = {}

    @classmethod
    def parse(cls, raw, extended=False):
        code, _, rest = raw.partition(b" ")
        if not code.isdigit():
            raise ProtocolError("malformed message %r" % raw[:200])
        fields = [text(field) for field in rest.split(FS)]
        count = FIELDS_BEFORE_ATTRIBUTES.get(int(code), len(fields)) if extended else len(fields)
        message = cls(int(code), fields[:count])
        pairs = [field.partition("=") for field in fields[count:]]
        message.attributes = {key: value for key, _, value in pairs}
        if len(message.attributes) != len(pairs) or not all(key and separator for key, separator, _ in pairs):
            raise ProtocolError("malformed attributes in %r" % raw[:200])
        return message

    def named(self, names):
        if len(names) != len(self.fields):
            raise ProtocolError("expected %d fields (%s), got %s" % (len(names), ", ".join(names), self))
        return dict(zip(names, self.fields))


def text(data):
    return data.decode("utf-8", "surrogateescape")


def encode(value):
    if isinstance(value, bytes):
        return value
    return str(value).encode("utf-8", "surrogateescape")


def password_hash(password):
    """Clients send SHA-1 in hex; an empty password is sent as an empty string."""
    return hashlib.sha1(encode(password)).hexdigest() if password else ""


def file_checksum(data):
    return hashlib.sha1(data[:CHECKSUM_SIZE]).hexdigest()


def require_openssl():
    """For tests of what the ssl module of Python can only do with OpenSSL: TLS 1.3, and to offer weak ciphers."""
    if "LibreSSL" in ssl.OPENSSL_VERSION:
        raise unittest.SkipTest("needs a Python with OpenSSL, but %s has %s" % (sys.executable, ssl.OPENSSL_VERSION))


def tls_context():
    """TLS 1.2 or later. Servers use self-signed certificates, so nothing is verified."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    return context


def own_address(host):
    """What bind() needs for any free port of an address, which may have a scope id."""
    return socket.getaddrinfo(host, 0)[0][4]


class Connection:
    """A TLS connection that exchanges Wired messages."""

    def __init__(self, port, context=None, timeout=TIMEOUT, host="127.0.0.1", source=None):
        """`source` is the own address of the connection, for hosts that have several."""
        self.port = port
        self.options = {"context": context, "host": host, "source": source}     # its transfers use the same
        self.buffer = b""
        self.pending = []           # received, but not yet asked for
        raw = socket.create_connection((host, port), timeout, source and own_address(source))
        # Otherwise small commands wait for the delayed ACK of the previous one.
        raw.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        try:
            self.socket = (context or tls_context()).wrap_socket(raw)
        except BaseException:
            raw.close()
            raise

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self.socket.close()

    def reset(self):
        """Drop the connection with a TCP reset, like a crashed client."""
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        self.socket.close()

    # Sending

    def send_raw(self, data):
        self.socket.sendall(data)

    def send(self, command, *arguments):
        data = encode(command)
        if arguments:
            data += b" " + FS.join(encode(argument) for argument in arguments)
        self.send_raw(data + EOT)

    # Receiving

    def _receive(self, deadline):
        return Message.parse(self.receive_raw(deadline))

    def receive_raw(self, deadline):
        """Read from the network until at least one message is complete, and return it without its end."""
        while EOT not in self.buffer:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ReplyTimeout("no complete message; received so far: %r" % self.buffer[:200])
            self.socket.settimeout(remaining)
            try:
                data = self.socket.recv(65536)
            except socket.timeout:      # not a TimeoutError before Python 3.10
                continue
            except (ConnectionError, ssl.SSLError) as error:
                raise ConnectionClosed(str(error)) from error
            if not data:
                raise ConnectionClosed("connection closed by the server")
            self.buffer += data
        raw, _, self.buffer = self.buffer.partition(EOT)
        return raw

    def wait_for(self, *codes, timeout=TIMEOUT, match=None):
        """Return the first message with one of the codes; others stay in `pending`.

        An error reply that was not asked for raises CommandFailed.
        """
        deadline = time.monotonic() + timeout

        def wanted(message):
            return message.code in codes and (match is None or match(message))

        for index, message in enumerate(self.pending):
            if wanted(message):
                return self.pending.pop(index)
        while True:
            try:
                message = self._receive(deadline)
            except ProtocolError as error:
                raise type(error)("while waiting for %s: %s; other messages: %s"
                                  % (codes, error, self.pending[-10:])) from None
            if wanted(message):
                return message
            if 500 <= message.code < 600:
                raise CommandFailed(message)
            self.pending.append(message)

    def request(self, command, *arguments, reply, timeout=TIMEOUT):
        """Send a command and return the message with the code (or codes) `reply`."""
        self.send(command, *arguments)
        codes = reply if isinstance(reply, tuple) else (reply,)
        return self.wait_for(*codes, timeout=timeout)

    def request_list(self, command, *arguments, item, end):
        """Send a command that is answered by any number of items and an end message."""
        self.send(command, *arguments)
        items = []
        while True:
            message = self.wait_for(item, end)
            if message.code == end:
                return items, message
            items.append(message)

    def wait_closed(self, timeout=TIMEOUT):
        """Wait until the server closes the connection; return what it sent before that."""
        deadline = time.monotonic() + timeout
        messages, self.pending = self.pending, []
        while True:
            try:
                messages.append(self._receive(deadline))
            except ConnectionClosed:
                return messages


Result = collections.namedtuple("Result", "code attributes messages")


class ControlConnection(Connection):
    """A connection to the control port of a server."""

    uid = None
    extension = None        # what the server has granted
    parameters = None
    tag = 0                 # the last one
    tagging = False         # whether every command gets one

    # Extended sessions

    def negotiate(self, extension=EXTENSION, version="Test/1.0 (Test; 1.0; none)"):
        """Send CLIENT after HELLO; returns whether the session is an extended one now."""
        self.send("CLIENT", version, extension)
        for message in self.sync():
            if message.code == 210:
                self._set_parameters(message)
            else:
                self.pending.append(message)
        return self.extension is not None

    def _set_parameters(self, message):
        self.extension, parameters = message.fields
        self.parameters = dict(parameter.split("=", 1) for parameter in parameters.split(" "))

    def send_tagged(self, command, *arguments):
        """Send a command with a new tag and return the tag."""
        self.tag += 1
        Connection.send(self, b"@%d " % self.tag + encode(command), *arguments)
        return str(self.tag)

    def result(self, tag, timeout=TIMEOUT):
        """Wait for the end of a command; `messages` are all that have arrived before it."""
        deadline = time.monotonic() + timeout
        messages, self.pending = self.pending, []
        while True:
            message = self._receive(deadline)
            if message.code == 211:
                if message.fields[0] != tag:
                    raise ProtocolError("expected the end of command %s, got %s" % (tag, message))
                return Result(int(message.fields[1]), message.attributes, messages)
            messages.append(message)

    def run(self, command, *arguments, timeout=TIMEOUT):
        """Send a tagged command and wait for its end."""
        return self.result(self.send_tagged(command, *arguments), timeout)

    def send(self, command, *arguments):
        if self.tagging:
            self.unfinished.append((self.send_tagged(command, *arguments), command, arguments))
        else:
            super().send(command, *arguments)

    def _receive(self, deadline):
        while True:
            message = Message.parse(self.receive_raw(deadline), self.extension is not None)
            if self.tagging and message.code == 210:
                continue
            if not self.tagging or message.code != 211:
                return message
            message = self._untagged(message)
            if message:
                return message

    def _untagged(self, message):
        """What the client would have received without the tag, or None."""
        tag, code = message.fields
        if not self.unfinished or self.unfinished[0][0] != tag:
            raise ProtocolError("unexpected end of a command: %s; unfinished: %s" % (message, self.unfinished))
        _, command, arguments = self.unfinished.popleft()
        code = int(code)
        # Wired 1.1 ignores these commands.
        ignored = code == 540 or code == 516 and (command in ("HELLO", "CLIENT", "USER", "PASS") or
                                                  (command, *map(str, arguments)) == ("LEAVE", "1"))
        return None if code == 0 or ignored else Message(code, [ERRORS[code]])

    def exchange(self, command, *arguments, timeout=TIMEOUT):
        """Send a command and return every message that arrives before the reply to a PING.

        The server handles the commands of a connection in order, so an empty list means that the
        command was ignored. Other users who join or leave the public chat are not part of the
        result; those messages stay in `pending`.
        """
        self.send(command, *arguments)
        messages = self.sync(timeout)
        self.pending = [message for message in messages if self._is_traffic(message)]
        return [message for message in messages if not self._is_traffic(message)]

    @staticmethod
    def _is_traffic(message):
        return message.code in (302, 303) and message.fields[0] == "1"

    def sync(self, timeout=TIMEOUT):
        messages, self.pending = self.pending, []
        self.send("PING")
        deadline = time.monotonic() + timeout
        while True:
            message = self._receive(deadline)
            if message.code == 202:
                return messages
            messages.append(message)

    def codes(self, command, *arguments):
        """The server also sends 200 to everybody when its totals change; it only answers HELLO."""
        return [message.code for message in self.exchange(command, *arguments)
                if message.code != 200 or command == "HELLO"]

    def hello(self):
        return self.request("HELLO", reply=200)

    def login(self, user="guest", password="", nick=None, version="Test/1.0 (Test; 1.0; none)"):
        self.hello()
        if TAGGED and self.extension is None:
            self.tagging = self.negotiate(TAGS_ONLY, version)
            self.unfinished = collections.deque()       # tags and commands
        self.send("NICK", nick or user)
        if self.extension is None:
            self.send("CLIENT", version)
        self.send("USER", user)
        self.uid = int(self.request("PASS", password_hash(password), reply=201).fields[0])
        self.request("PING", reply=202)     # the server joins the public chat after the reply
        return self

    # Files

    def list(self, path, recursive=False):
        """Return {path: fields} and the free space reported for the folder."""
        items, end = self.request_list("LISTRECURSIVE" if recursive else "LIST", path, item=410, end=411)
        files = [item.named(FILE_FIELDS) for item in items]
        return collections.OrderedDict((entry["path"], entry) for entry in files), int(end.fields[1])

    def search(self, query):
        items, _ = self.request_list("SEARCH", query, item=420, end=421)
        return {item.fields[0]: item.named(FILE_FIELDS) for item in items}

    def stat(self, path):
        return self.request("STAT", path, reply=402).named(STAT_FIELDS)

    def users(self, cid=1):
        items, _ = self.request_list("WHO", cid, item=310, end=311)
        return {int(item.fields[1]): item.named(USER_FIELDS) for item in items}

    def info(self, uid):
        return self.request("INFO", uid, reply=308).named(INFO_FIELDS)

    # Transfers

    def wait_transfer(self, path, timeout=TIMEOUT):
        """Wait until the server is ready for a transfer; return (offset, hash)."""
        ready = self.wait_for(400, timeout=timeout, match=lambda message: message.fields[0] == path)
        return int(ready.fields[1]), ready.fields[2]

    def start_download(self, path, offset=0, timeout=TIMEOUT):
        self.send("GET", path, offset)
        _, key = self.wait_transfer(path, timeout)
        return TransferConnection(self.port + 1, key, **self.options)

    def download(self, path, offset=0):
        with self.start_download(path, offset) as transfer:
            return transfer.read_all()

    def start_upload(self, path, data):
        """Return the transfer connection and the offset from which the server wants data."""
        self.send("PUT", path, len(data), file_checksum(data))
        offset, key = self.wait_transfer(path)
        return TransferConnection(self.port + 1, key, **self.options), offset

    def upload(self, path, data):
        """Upload the part of the data the server does not have yet; return the start offset."""
        transfer, offset = self.start_upload(path, data)
        with transfer:
            transfer.write(data[offset:])
            transfer.wait_finished()
        return offset


class TransferConnection(Connection):
    """A connection to the transfer port, claimed with the hash from the control connection."""

    def __init__(self, port, key, **options):
        super().__init__(port, **options)
        self.send("TRANSFER", key)

    def read_some(self, length, timeout=TIMEOUT):
        """Read exactly `length` bytes, or fewer if the server ends the transfer."""
        chunks = []
        deadline = time.monotonic() + timeout
        while length > 0:
            self.socket.settimeout(max(0.01, deadline - time.monotonic()))
            try:
                data = self.socket.recv(int(min(length, 65536)))
            except (ConnectionError, ssl.SSLError) as error:
                if isinstance(error, socket.timeout):
                    raise
                break
            if not data:
                break
            chunks.append(data)
            length -= len(data)
        return b"".join(chunks)

    def read_all(self, timeout=30.0):
        return self.read_some(float("inf"), timeout)

    def write(self, data, chunk=UPLOAD_CHUNK):
        self.socket.settimeout(TIMEOUT)
        for start in range(0, len(data), chunk):
            self.socket.sendall(data[start:start + chunk])

    def wait_finished(self, timeout=TIMEOUT):
        """The server closes the connection when the file is in its final place."""
        self.read_some(1, timeout)
