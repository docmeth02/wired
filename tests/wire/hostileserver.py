"""A server that says whatever a test wants."""

import socket
import ssl
import threading

import client
import harness

HELLO = ("Fake/1.0", "1.1", "Fake", "A test server", "2026-01-01T00:00:00+00:00", 3, 4)


class HostileServer:
    """Answers the login like a real server. `replies` maps commands to what it sends instead.

    A reply is a list of messages, or a function that is called with the arguments of the
    command and returns one. A message is a tuple of a code and fields, or raw bytes. For the
    transfer port, `transfer` is called with the connection and what it received.
    """

    def __init__(self, certificate=harness.CERTIFICATE, transfer_certificate=None, transfer=None, replies=None):
        self.received = []          # (command, arguments) on the control port
        self.transfers = []         # what arrived on the transfer port
        self.connections = []
        self.transfer = transfer
        self._sending = threading.Lock()    # tests send while the login is answered
        self.replies = {
            "HELLO": [(200, *HELLO)],
            "PASS": [(201, 7)],
            "WHO": lambda arguments: [(310, arguments[0], 7, 0, 1, 0, "caesar", "guest", "127.0.0.1", "", "", ""),
                                      (310, arguments[0], 8, 0, 0, 0, "brutus", "guest", "127.0.0.1", "", "", ""),
                                      (311, arguments[0])],
            "PING": [(202, "Pong")],
        }
        self.replies.update(replies or {})
        control, transfers = self._bind()
        self.listeners = [
            self._listen(control, certificate, self._control),
            self._listen(transfers, transfer_certificate or certificate, self._transfer)]

    def _bind(self):
        """Other programs don't know the reservation, and may take a port before it is bound."""
        for attempt in range(5):
            self.port, self._lock = harness.reserve_ports()
            listeners = []
            try:
                for port in (self.port, self.port + 1):
                    listeners.append(socket.create_server(("127.0.0.1", port)))
                return listeners
            except OSError:
                for listener in listeners:
                    listener.close()
        raise RuntimeError("no free ports")

    def _listen(self, listener, certificate, handler):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate)
        threading.Thread(target=self._accept, args=(listener, context, handler), daemon=True).start()
        return listener

    def _accept(self, listener, context, handler):
        while True:
            try:
                raw, _ = listener.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(raw, context, handler), daemon=True).start()

    def _serve(self, raw, context, handler):
        try:
            # Like the real server; otherwise every message waits for the delayed ACK of the one before it.
            raw.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            with context.wrap_socket(raw, server_side=True) as connection:
                self.connections.append(connection)
                handler(connection)
        except (OSError, ValueError):
            raw.close()

    def close(self):
        # Each connection is closed by its own thread. If it were closed here, Linux would not end the call
        # of that thread, which could then go on with the next connection that gets the same descriptor.
        for listener in self.listeners:
            self._shutdown(listener)
            listener.close()
        for connection in self.connections:
            self._shutdown(connection)
        self._lock.close()

    @staticmethod
    def _shutdown(connection):
        try:
            connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def _control(self, connection):
        self.control = connection
        buffer = b""
        while True:
            data = connection.recv(65536)
            if not data:
                return
            buffer += data
            while client.EOT in buffer:
                raw, _, buffer = buffer.partition(client.EOT)
                command, _, rest = raw.partition(b" ")
                command, arguments = client.text(command), [client.text(field) for field in rest.split(client.FS)]
                self.received.append((command, arguments))
                reply = self.replies.get(command, [])
                for message in reply(arguments) if callable(reply) else reply:
                    self.send(message)

    def _transfer(self, connection):
        data = connection.recv(65536)
        self.transfers.append(data)
        if self.transfer:
            self.transfer(connection, data)

    def send(self, message):
        """Send a message on the newest control connection."""
        if not isinstance(message, bytes):
            message = b"%d " % message[0] + client.FS.join(map(client.encode, message[1:])) + client.EOT
        with self._sending:
            self.control.sendall(message)

    def commands(self, name):
        return [arguments for command, arguments in list(self.received) if command == name]

    def wait_command(self, name, count=1):
        harness.wait_until(lambda: len(self.commands(name)) >= count, message="%s did not arrive" % name)
        return self.commands(name)[-1]
