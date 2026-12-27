"""Runs a server for the Swift tests until its standard input ends.

  server.py wired | proxied | trackerd | scripted | hostile | impostor | silent [extended]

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

import client
import harness
import hostileserver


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

    It has the framework "x1" with the capability "transfers". After each command with a tag it sends a ping of its own to
    the server, whose reply is the end of the command.
    """

    HEADING = "x1 draft=1"
    PARAMETERS = "protocol=1.2 command=262144 text=65536 later=1"

    def __init__(self, target, folder=None, agrees=True):
        self.port, self.lock = harness.reserve_ports()
        self.target = target
        self.agrees = agrees
        self.folder = folder        # with the files of the server, if they exist
        self.claims = {}            # what the transfers are about, by hash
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
                self.send(client_side, session.ends.get())
                continue
            if not data:
                return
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


class ExtendedSession:
    def __init__(self, extension, client_side, server_side):
        self.extension = extension
        self.client_side, self.server_side = client_side, server_side
        self.is_extended = False
        self.ends = queue.Queue()   # messages about transfers from their threads
        self.wake, self.waker = socket.socketpair()
        self.expected = []          # for each ping the tag and usual error of its command, or None if it is one of the client
        self.error = b"0"           # of the current command
        self.transfers = {}         # tag and direction of the latest request, by path
        self.queued = {}            # tags by path

    @staticmethod
    def message(code, *fields):
        return code + b" " + client.FS.join(map(client.encode, fields)) + client.EOT

    def send(self, code, *fields):
        self.extension.send(self.client_side, self.message(code, *fields))

    def end_transfer(self, tag, path, is_upload, code):
        self.ends.put(self.message(b"405", path, int(is_upload), code, "tag=%s" % tag))
        self.waker.send(b"x")

    def receive_command(self, line):
        tag = None
        if self.is_extended and line.startswith(b"@"):
            tag, _, line = line[1:].partition(b" ")
        name, _, rest = line.partition(b" ")
        fields = rest.split(client.FS)
        if name == b"CLIENT" and len(fields) > 1:
            if self.extension.agrees and client.text(fields[1]).startswith(Extension.HEADING + " "):
                self.is_extended = True
                self.send(b"210", Extension.HEADING + " transfers=1", Extension.PARAMETERS)
            line = name + b" " + fields[0]
        if tag and name in (b"GET", b"PUT"):
            self.transfers[client.text(fields[0])] = (client.text(tag), name == b"PUT")
        if name == b"PING":
            self.expected.append(None)
        if tag:
            is_too_long = name in (b"SAY", b"ME", b"MSG") and len(fields[1]) > 65536
            self.expected.append((tag, b"542" if is_too_long else b"500"))
            line += client.EOT + b"PING"
        self.extension.send(self.server_side, line + client.EOT)

    def receive_message(self, line):
        code, _, rest = line.partition(b" ")
        fields = rest.split(client.FS)
        if not self.is_extended:
            return self.send(code, *fields)
        path = client.text(fields[0])
        if code == b"202":
            command = self.expected.pop(0)
            if command:
                tag, _ = command
                error, self.error = self.error, b"0"
                return self.send(b"211", tag, error)
        elif code.startswith(b"5"):
            if self.expected and self.expected[0]:
                if self.error == b"0":
                    self.error = self.expected[0][1] if code == b"500" else code
                return
            if code == b"500" and len(self.queued) == 1:
                path, tag = self.queued.popitem()
                return self.send(b"405", path, int(self.transfers[path][1]), code, "tag=%s" % tag)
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
    "trackerd": run_tracker,
    "proxied": lambda: run_proxied(is_extended),
    "scripted": run_scripted,
    "hostile": lambda: run_hostile(is_extended),
    "impostor": lambda: run_hostile(certificate=os.path.join(REPOSITORY, "tests", "wire", "fixtures", "other-certificate.pem")),
    "silent": run_silent,
}[sys.argv[1]]()
