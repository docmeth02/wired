"""A minimal Wired server in Python. It tests the test client itself, without a daemon."""

import hashlib
import socket
import ssl
import threading

import client
from harness import CERTIFICATE


class FakeServer:
    """Serves login, PING, GET and PUT from a dictionary of files."""

    def __init__(self, files=None, fragment=None, legacy=False):
        self.files = dict(files or {})
        self.partial = {}
        self.fragment = fragment        # send control messages in pieces of this size
        self.transfers = {}
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.load_cert_chain(CERTIFICATE)
        if legacy:
            client.require_openssl()
            self.context.set_ciphers("ALL:COMPLEMENTOFALL:@SECLEVEL=0")
            self.context.minimum_version = ssl.TLSVersion.TLSv1
        self.control, self.transfer = self._listen()
        self.port = self.control.getsockname()[1]
        for listener, handler in ((self.control, self._control), (self.transfer, self._transfer)):
            threading.Thread(target=self._accept, args=(listener, handler), daemon=True).start()

    @staticmethod
    def _listen():
        while True:
            control = socket.create_server(("127.0.0.1", 0))
            try:
                return control, socket.create_server(("127.0.0.1", control.getsockname()[1] + 1))
            except (OSError, OverflowError):
                control.close()

    def close(self):
        self.control.close()
        self.transfer.close()

    def _accept(self, listener, handler):
        while True:
            try:
                raw, _ = listener.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(raw, handler), daemon=True).start()

    def _serve(self, raw, handler):
        try:
            with self.context.wrap_socket(raw, server_side=True) as connection:
                handler(connection)
        except OSError:
            raw.close()

    @staticmethod
    def _commands(connection):
        buffer = b""
        while True:
            while client.EOT in buffer:
                raw, _, buffer = buffer.partition(client.EOT)
                command, _, rest = raw.partition(b" ")
                yield client.text(command), [client.text(field) for field in rest.split(client.FS)], buffer
            data = connection.recv(65536)
            if not data:
                return
            buffer += data

    def _reply(self, connection, code, *fields):
        data = b"%d " % code + client.FS.join(map(client.encode, fields)) + client.EOT
        step = self.fragment or len(data)
        for start in range(0, len(data), step):
            connection.sendall(data[start:start + step])

    def _control(self, connection):
        for command, arguments, _ in self._commands(connection):
            if command == "HELLO":
                self._reply(connection, 200, "Fake/1.0", "1.1", "Fake", "", "", 0, 0)
            elif command == "PASS":
                if arguments == [""]:
                    self._reply(connection, 201, 7)
                else:
                    self._reply(connection, 510, "Login Failed")
            elif command == "PING":
                self._reply(connection, 202, "Pong")
            elif command == "GET":
                path, offset = arguments[0], int(arguments[1])
                if path in self.files:
                    self._ready(connection, path, offset, ("GET", path, offset))
                else:
                    self._reply(connection, 520, "File or Directory Not Found")
            elif command == "PUT":
                offset = len(self.partial.get(arguments[0], b""))
                self._ready(connection, arguments[0], offset, ("PUT", arguments[0], int(arguments[1])))

    def _ready(self, connection, path, offset, transfer):
        key = hashlib.sha1(repr((transfer, len(self.transfers))).encode()).hexdigest()
        self.transfers[key] = transfer
        self._reply(connection, 401, path, 1)
        self._reply(connection, 400, path, offset, key)

    def _transfer(self, connection):
        _, arguments, data = next(self._commands(connection))
        direction, path, number = self.transfers.pop(arguments[0])
        if direction == "GET":
            connection.sendall(self.files[path][number:])
            return
        data = self.partial.pop(path, b"") + data
        while len(data) < number:
            try:
                received = connection.recv(65536)
            except OSError:         # closed without a TLS shutdown
                received = b""
            if not received:
                self.partial[path] = data
                return
            data += received
        self.files[path] = data
