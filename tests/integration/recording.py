"""Records what a server sends to several clients, step by step, as text that is the same in every run.

A step is one command of one client. It is over when all clients have received everything that belongs to it, so the
order of the messages never depends on time. Bytes are written as in Python, one message in each line:

  > admin: SAY 1\\x1cHello\\x04
  < admin: 300 1\\x1c1\\x1cHello\\x04
  < guest: 300 1\\x1c1\\x1cHello\\x04

Only values that differ between runs or computers are replaced, by names in braces, and only where they are expected and
have the right form. Everything else stays byte by byte.
"""

import re
import socket
import ssl
import time

import client

# Not the times from 2000 to 2009 in files of the tests, which have to arrive unchanged.
TIME = (r"^(?!200)\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:\d\d)$", "{time}")
HOST = ("^%s$" % re.escape(socket.getnameinfo(("127.0.0.1", 0), 0)[0]), "{host}")
VERSION = (r"^Wired/\d+(\.\d+)+ \([^;()]+; [^;()]+; [^;()]+\) \([^;()]+(; CoreFoundation [\d.]+)?\)$", "{version}")
# The speed is the last value of a transfer in 308. One that has not sent anything yet has the speed 0.
SPEED = (r"(\\x1e\d+\\x1e\d+\\x1e)[1-9]\d*", r"\1{speed}")

# The fields that are replaced, by the code of the message.
VARIABLE = {
    b"200": {0: VERSION, 4: TIME},
    b"302": {8: HOST},
    b"308": {7: HOST, 11: TIME, 12: TIME, 13: SPEED, 14: SPEED},
    b"310": {8: HOST},
    b"320": {1: TIME},
    b"322": {1: TIME},
    b"341": {4: TIME},
    b"400": {2: ("^[0-9a-f]{40}$", "{key}")},
    b"402": {3: TIME, 4: TIME},
    b"410": {3: TIME, 4: TIME},
    b"411": {1: (r"^[1-9]\d*$", "{free space}")},
    b"420": {3: TIME, 4: TIME},
}
CHAT_MESSAGES = (b"300", b"301", b"302", b"303", b"310", b"311", b"330", b"331", b"332", b"341")
PONG = b"202 Pong"

# What clients with an extension also receive, anywhere in a field.
EXTENDED = ((r"(?!200)\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(Z|[+-]\d\d:\d\d)", "{time}"), (r"\bstore=\w+", "store={store}"),
            (r"^code=[A-Z2-7]{16}$", "code={code}"))
MAX_SHOWN = 1000        # of a command; what is received is always complete


def printable(data):
    """All bytes as text, without a brace that could be taken for a replaced value."""
    return "".join(chr(byte) if 32 <= byte < 127 and byte not in b"\\{}" else "\\x%02x" % byte for byte in data)


def tls_context():
    """The same cipher everywhere, as it is part of 308."""
    context = client.tls_context()
    context.maximum_version = ssl.TLSVersion.TLSv1_2
    context.set_ciphers("ECDHE-RSA-AES256-GCM-SHA384")
    return context


class Recording:
    def __init__(self, server):
        self.server = server
        self.lines = []
        self.clients = {}
        self.chats = {}         # the random numbers of private chats and their names
        self.keys = {}          # of the latest transfer of each client
        self.extended = set()   # names of clients

    @property
    def text(self):
        return "".join(line + "\n" for line in self.lines)

    def comment(self, text):
        self.lines += ["", "# " + text]

    # Clients

    def connect(self, name, ends={}):
        self.lines.append("+ %s" % name)
        self.clients[name] = self.server.connect(context=tls_context(), **ends)
        self._finish()

    def login(self, name, user="guest", password="", status=None, extension=None, ends={}):
        self.connect(name, ends)
        self.send(name, "HELLO")
        self.send(name, "NICK", name)
        if extension:
            self.extended.add(name)
        self.send(name, "CLIENT", "Wired Client/1.5 (Mac OS X; 10.6; i386)", *([extension] if extension else []))
        if status:
            self.send(name, "STATUS", status)
        self.send(name, "USER", user)
        self.send(name, "PASS", client.password_hash(password))

    def private_chat(self, name):
        """Returns the number of a new private chat, which commands accept as an argument."""
        self.send(name, "PRIVCHAT")
        return list(self.chats)[-1]

    def disconnect(self, name, until=None):
        self.lines.append("- %s" % name)
        self.clients.pop(name).close()
        self._finish(until)

    def close(self):
        for connection in self.clients.values():
            connection.close()

    # Steps

    def send(self, name, command, *arguments, until=None, closes=()):
        """Send a command and record what everybody receives.

        The server is done with a command before it answers the next one, so nothing is missed. Only for messages from
        other threads of the server, `until` must name their codes for each client, and `closes` the clients that lose
        their connection.
        """
        shown = client.FS.join(client.encode(argument) for argument in arguments)
        shown = printable(client.encode(command) + (b" " + shown if arguments else b"") + client.EOT)
        for argument in arguments:
            if argument in self.chats:
                shown = shown.replace(str(argument), self.chats[argument])
        if len(shown) > MAX_SHOWN:
            shown = "%s... (%d characters)" % (shown[:20], len(shown))
        self.lines.append("> %s: %s" % (name, shown))
        connection = self.clients[name]
        connection.send(command, *arguments)
        self._finish(until, closes, first=name, pongs=1 if command.upper() == "PING" else 0)

    def signal(self, number, until):
        self.lines.append("> signal %s" % number.name)
        self.server.send_signal(number)
        self._finish(until)

    def wait(self, reason, until, timeout):
        self.comment(reason)
        self._finish(until, timeout=timeout)

    # Transfers

    def start_transfer(self, name):
        """Claim the latest transfer of a client."""
        self.lines.append("> %s, transfer: TRANSFER {key}\\x04" % name)
        return client.TransferConnection(self.server.port + 1, self.keys.pop(name), context=tls_context())

    def download(self, name, until=None):
        with self.start_transfer(name) as transfer:
            self.lines += ["< %s, transfer: %s" % (name, printable(transfer.read_all())), "< %s, transfer closed" % name]
        self._finish(until)

    def upload(self, name, data, until=None):
        with self.start_transfer(name) as transfer:
            self.lines.append("> %s, transfer: %s" % (name, printable(data)))
            transfer.write(data)
            received = transfer.read_all()
            self.lines += ["< %s, transfer: %s" % (name, printable(received)), "< %s, transfer closed" % name]
        self._finish(until)

    def wait_transferred(self, name, uid, count):
        """Wait until INFO shows this number of bytes for a transfer of a user, without recording it."""
        connection = self.clients[name]
        deadline = time.monotonic() + client.TIMEOUT
        while client.RS + b"%d" % count + client.RS not in connection.request("INFO", uid, reply=308).fields[13].encode():
            if time.monotonic() > deadline:
                raise AssertionError("no transfer with %d bytes" % count)
            time.sleep(0.02)

    # Messages

    def _finish(self, until=None, closes=(), first=None, pongs=0, timeout=client.TIMEOUT):
        """Record all messages that have been sent so far, and those of `until`."""
        deadline = time.monotonic() + timeout
        messages = {name: [] for name in self.clients}
        missing = {name: list(codes) for name, codes in (until or {}).items()}

        def receive(name):
            raw = self.clients[name].receive_raw(deadline)
            code = raw.partition(b" ")[0].decode("ascii", "replace")
            if code in missing.get(name, ()):
                missing[name].remove(code)
            messages[name].append(raw)
            return raw

        # Once the client that sent the command has its answer, all others have their messages in line.
        for name in sorted(self.clients, key=lambda name: name != first):
            if name in closes:
                try:
                    while True:
                        receive(name)
                except client.ConnectionClosed:
                    continue
            while missing.get(name):
                receive(name)
            self.clients[name].send("PING")
            for _ in range(1 + (pongs if name == first else 0)):
                while receive(name) != PONG:
                    pass
            messages[name].pop()

        for raw in (raw for received in messages.values() for raw in received):
            if raw.startswith(b"330 ") and raw != b"330 1":
                self.chats[int(raw[4:])] = "{chat %d}" % (len(self.chats) + 1)
        for name, received in messages.items():
            self.lines += ["< %s: %s\\x04" % (name, self._message(name, raw)) for raw in received]
            if name in closes:
                self.lines.append("< %s closed" % name)
                self.clients.pop(name).close()

    def _message(self, name, raw):
        code, separator, rest = raw.partition(b" ")
        fields = rest.split(client.FS)
        if code == b"400":
            self.keys[name] = fields[2]
        shown = [printable(field) for field in fields]
        for index, (pattern, replacement) in VARIABLE.get(code, {}).items():
            if index < len(shown):
                shown[index] = re.sub(pattern, replacement, shown[index])
        for pattern, replacement in EXTENDED if name in self.extended else ():
            shown = [re.sub(pattern, replacement, field) for field in shown]
        if code in CHAT_MESSAGES and fields[0].isdigit():
            shown[0] = self.chats.get(int(fields[0]), shown[0])
        return printable(code + separator) + "\\x1c".join(shown)
