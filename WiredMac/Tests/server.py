"""Runs a server for the Swift tests until its standard input ends.

  server.py wired | proxied | trackerd | scripted | hostile | impostor | silent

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

A hostile server answers everything by itself, see HostileFiles, and an impostor does the same with another
certificate for transfers. A silent server accepts connections, but no TLS, and prints
"closed" when one has ended.
"""

import base64
import hashlib
import os
import socket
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


def run_daemon(daemon):
    try:
        daemon.start()
        print(daemon.port, flush=True)
        sys.stdin.read()
    finally:
        daemon.dispose()


class Proxy:
    """Passes connections on to a server and the next port, until it is told to break them."""

    def __init__(self, target):
        self.port, self.lock = harness.reserve_ports()
        self.target = target
        self.fault = None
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
                rest = b""
                if kind in ("swallow", "hold"):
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
        elif command == "lose":
            self.lose()
        elif command == "release":
            self.released.set()
        else:
            self.released.clear()
            self.fault = (command, int(arguments[0]))

    def drop(self):
        for pair in self.connections:
            self.close(pair)
        self.passing.set()

    def lose(self):
        """Ends the transfers, and nothing passes on other connections until these are dropped."""
        self.passing.clear()
        for pair in self.transfers:
            self.close(pair)


def run_proxied():
    server = harness.WiredServer()
    try:
        server.start()
        proxy = Proxy(server.port)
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


def run_hostile(certificate=None):
    files = HostileFiles(certificate)
    print(files.server.port, flush=True)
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


def run_scripted():
    server = hostileserver.HostileServer()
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


{
    "wired": lambda: run_daemon(harness.WiredServer()),
    "trackerd": run_tracker,
    "proxied": run_proxied,
    "scripted": run_scripted,
    "hostile": run_hostile,
    "impostor": lambda: run_hostile(os.path.join(REPOSITORY, "tests", "wire", "fixtures", "other-certificate.pem")),
    "silent": run_silent,
}[sys.argv[1]]()
