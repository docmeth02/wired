"""Runs a server for the Swift tests until its standard input ends.

  server.py wired | trackerd | scripted | silent

The first line of output is the port. A scripted server says nothing by itself: a line of input is a
base64 encoded reply, and an empty one closes the connection. Every command that it receives is a
line of output, encoded in the same way. A silent server accepts connections, but no TLS.
"""

import base64
import os
import socket
import sys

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


def run_scripted():
    server = hostileserver.HostileServer()
    server.received = Output()
    server.replies = {}
    print(server.port, flush=True)
    for line in sys.stdin:
        if line.strip():
            server.send(base64.b64decode(line))
        else:
            server.control.shutdown(socket.SHUT_RDWR)
    server.close()


def run_silent():
    port, lock = harness.reserve_ports()
    with lock, socket.create_server(("127.0.0.1", port)):
        print(port, flush=True)
        sys.stdin.read()


{
    "wired": lambda: run_daemon(harness.WiredServer()),
    "trackerd": lambda: run_daemon(harness.Tracker()),
    "scripted": run_scripted,
    "silent": run_silent,
}[sys.argv[1]]()
