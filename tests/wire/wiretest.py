"""Runs wire in a pseudo terminal, with a home folder of its own."""

import codecs
import fcntl
import glob
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time

import harness
from screen import Screen

TIMEOUT = 15.0
HERE = os.path.dirname(os.path.abspath(__file__))
OTHER_CERTIFICATE = os.path.join(HERE, "fixtures", "other-certificate.pem")

ESCAPE = re.compile(r"\x1b\[[?>]?[0-9;]*[@-~]|\x1b[()][0-9A-Za-z]|\x1b[=>78MDEHc]")

# Makes the pseudo terminal the controlling terminal, so that Ctrl-C and changes of the size arrive as signals.
LAUNCHER = ("import fcntl, os, sys, termios; os.setsid(); fcntl.ioctl(0, termios.TIOCSCTTY, 0); "
            "os.execv(sys.argv[1], sys.argv[1:])")


class Wire:
    """A running wire. `output` is everything it has written, without escape sequences."""

    def __init__(self, binary, home, rows=24, columns=200, term="xterm-256color", arguments=(), **environment):
        self.home = home
        self.screen = Screen(rows, columns)
        self.output = ""
        self.raw = b""
        self.position = 0
        self.changed = threading.Condition()
        self.master, slave = os.openpty()
        self.initial_modes = termios.tcgetattr(self.master)
        self._set_size(rows, columns)
        report = os.path.join(home, "sanitizer")
        variables = {"HOME": home, "TERM": term, "PATH": os.environ["PATH"],
                     "ASAN_OPTIONS": "detect_leaks=0:handle_segv=2:handle_sigbus=2:handle_abort=2:handle_sigill=2:"
                                     "log_path=" + report,
                     "UBSAN_OPTIONS": "print_stacktrace=1:log_path=" + report}
        variables.update(environment)
        self.process = subprocess.Popen([sys.executable, "-I", "-S", "-c", LAUNCHER, binary, *arguments],
                                        stdin=slave, stdout=slave, stderr=slave, cwd=home,
                                        env={name: value for name, value in variables.items() if value is not None})
        self.slave = slave
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    def _set_size(self, rows, columns):
        fcntl.ioctl(self.master, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))

    def _read(self):
        decoder = codecs.getincrementaldecoder("utf-8")("replace")
        pending = ""
        while True:
            try:
                data = os.read(self.master, 65536)
            except OSError:
                return
            if not data:
                return
            text = decoder.decode(data)
            with self.changed:
                self.raw += data
                self.screen.feed(text)
                pending += text
                cut = pending.rfind("\x1b")
                complete = len(pending) if cut < 0 or ESCAPE.match(pending, cut) else cut
                self.output += ESCAPE.sub("", pending[:complete])
                pending = pending[complete:]
                self.changed.notify_all()

    # Input

    def type(self, text):
        os.write(self.master, text.encode() if isinstance(text, str) else text)

    def command(self, line):
        self.type(line + "\r")

    def resize(self, rows, columns):
        with self.changed:
            self.screen.resize(rows, columns)
        self._set_size(rows, columns)

    # Output

    def _wait(self, condition, message, timeout):
        deadline = time.monotonic() + timeout
        with self.changed:
            while True:
                value = condition()
                if value:
                    return value
                remaining = deadline - time.monotonic()
                if remaining <= 0 or (self.process.poll() is not None and not self.changed.wait(0.3)):
                    value = condition()
                    if value:
                        return value
                    raise AssertionError("%s; exit status %s, screen:\n%s\n%s"
                                         % (message, self.process.poll(), self.screen.text(), self.reports()))
                self.changed.wait(min(remaining, 0.5))

    def expect(self, text, timeout=TIMEOUT):
        """Wait until the text appears in the output after what was expected before."""
        def found():
            index = self.output.find(text, self.position)
            if index < 0:
                return False
            self.position = index + len(text)
            return True
        self._wait(found, "%r did not appear" % text, timeout)

    def expect_screen(self, condition, timeout=TIMEOUT):
        """Wait until the condition, or the text, is true for the lines on the screen."""
        if isinstance(condition, str):
            text = condition
            self._wait(lambda: text in self.screen.text(), "%r is not on the screen" % text, timeout)
        else:
            self._wait(lambda: condition(self.screen.lines()), "the screen did not become as expected", timeout)

    def sync(self):
        """Wait until wire has handled everything that was typed so far."""
        Wire.marker = getattr(Wire, "marker", 0) + 1
        marker = "marker%d" % Wire.marker
        self.command("/echo " + marker)
        self.expect("[wire] " + marker)

    def transfer(self, command, *messages):
        """Start transfers and wait for the messages. The output is cleared first, because wire
        displays older lines again whenever the list of transfers changes its height."""
        self.command("/clear")
        self.sync()
        self.command(command)
        start = self.position
        for message in messages:
            self.position = start
            self.expect(message)

    # Process

    def reports(self):
        reports = ""
        for path in glob.glob(os.path.join(self.home, "sanitizer.*")):
            with open(path, errors="replace") as file:
                reports += file.read()[:6000]
        return reports

    def wait_exit(self, timeout=TIMEOUT):
        return self.process.wait(timeout)

    def quit(self):
        self.command("/quit")
        return self.wait_exit()

    def dispose(self):
        try:
            if self.process.poll() is None:
                self.process.send_signal(signal.SIGTERM)
                try:
                    self.process.wait(TIMEOUT)
                except subprocess.TimeoutExpired:
                    raise AssertionError("wire did not stop on TERM, screen:\n" + self.screen.text()) from None
            reports = self.reports()
            if reports:
                raise AssertionError("sanitizer report:\n" + reports)
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            os.close(self.slave)
            self.reader.join(2.0)
            os.close(self.master)


class WireTestCase(harness.DaemonTestCase):
    def setUp(self):
        super().setUp()
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="wire-home-"))
        self.addCleanup(shutil.rmtree, self.home, True)

    def start_wire(self, home=None, **options):
        binary = os.environ.get("WIRE_BIN")
        if not binary:
            self.skipTest("WIRE_BIN is not set; it must name the wire binary to test")
        wire = Wire(binary, home or self.home, **options)
        self.addCleanup(wire.dispose)
        return wire

    def open(self, wire, port, login="admin", password="secret"):
        """Connect and log in."""
        wire.command("/open -l %s -p %s -P %d 127.0.0.1" % (login, password or '""', port))
        wire.expect("Logged")

    def start_connected(self, config=None, files=None, **options):
        server = self.start_server(config, files=files)
        wire = self.start_wire(**options)
        self.open(wire, server.port)
        # the user list is the last answer to the login
        wire.expect("Users currently online:")
        return server, wire

    def path(self, *components):
        return os.path.join(self.home, *components)

    def write(self, name, data, mode=None):
        path = self.path(name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as file:
            file.write(data)
        if mode is not None:
            os.chmod(path, mode)
        return path

    def read(self, *components):
        with open(self.path(*components), "rb") as file:
            return file.read()
