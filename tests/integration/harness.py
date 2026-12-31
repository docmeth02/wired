"""Starts wired and trackerd for a test, each in its own temporary root and on its own ports."""

import contextlib
import functools
import os
import random
import re
import shutil
import signal
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
import unittest

import client
import system

HERE = os.path.dirname(os.path.abspath(__file__))
REPOSITORY = os.path.dirname(os.path.dirname(HERE))
CERTIFICATE = os.path.join(HERE, "fixtures", "test-certificate.pem")

with open(os.path.join(REPOSITORY, "CMakeLists.txt"), encoding="utf-8") as file:
    VERSION = re.search(r"project\(Wired VERSION ([\d.]+)", file.read()).group(1)

# As the programs show it, with the revision if there is one.
FULL_VERSION = re.escape(VERSION) + r"(?: \([1-9]\d*\))?"

START_TIMEOUT = 20.0
STOP_TIMEOUT = 10.0

# Below the ephemeral ports (32768 and up on Linux, 49152 on macOS), so that outgoing connections cannot collide.
PORT_RANGE = range(20000, 32000, 2)

FILE, FOLDER, UPLOADS, DROPBOX = 0, 1, 2, 3

# The order of the privileges in the users and groups files and in messages.
PRIVILEGES = (
    "get_user_info", "broadcast", "post_news", "clear_news", "download", "upload", "upload_anywhere",
    "create_folders", "alter_files", "delete_files", "view_dropboxes", "create_accounts", "edit_accounts",
    "delete_accounts", "elevate_privileges", "kick_users", "ban_users", "cannot_be_kicked",
    "download_speed", "upload_speed", "download_limit", "upload_limit", "set_topic")
LIMITS = ("download_speed", "upload_speed", "download_limit", "upload_limit")
ALL_PRIVILEGES = {name: 1 for name in PRIVILEGES if name not in LIMITS}

LOG_LINE = re.compile(r"\w{3} [ \d]\d [\d:]{8} (?:wired|trackerd)\[\d+\]: ")
ERROR_REPORT = re.compile(
    r"^.*(?:ERROR: \w*Sanitizer|runtime error:|WARNING: \w*Sanitizer|Assertion failed|is not for clients of Wired 1\.1).*$", re.MULTILINE)


def privilege_fields(privileges):
    unknown = set(privileges) - set(PRIVILEGES)
    if unknown:
        raise ValueError("unknown privileges: %s" % ", ".join(sorted(unknown)))
    return [str(int(privileges.get(name, 0))) for name in PRIVILEGES]


def user_fields(name, password="", group="", files=None, **privileges):
    """The fields of a user, as in the users file and in CREATEUSER and EDITUSER."""
    fields = [name, client.password_hash(password), group] + privilege_fields(privileges)
    return fields + ([files] if files is not None else [])


def group_fields(name, **privileges):
    return [name] + privilege_fields(privileges)


def account_line(fields):
    return ":".join(fields) + "\n"


def wait_until(condition, timeout=client.TIMEOUT, message="condition not met"):
    deadline = time.monotonic() + timeout
    while True:
        value = condition()
        if value:
            return value
        if time.monotonic() > deadline:
            raise AssertionError("%s within %.0f s" % (message, timeout))
        time.sleep(0.02)


@functools.lru_cache(maxsize=None)
def slowness():
    """How many times slower than an ordinary computer this one is, for limits of time; 1 for all that are not.

    It takes the processor time of some work in SQLite, on which other processes have little effect. Real computers
    need 0.05 to 0.14 s for it, the latter as a background process; one that is emulated needs more than 0.7 s.
    """
    def work():
        start = time.process_time()
        with contextlib.closing(sqlite3.connect(":memory:")) as database:
            database.execute("CREATE TABLE numbers (number INTEGER PRIMARY KEY, text TEXT)")
            database.execute("CREATE INDEX texts ON numbers (text)")
            database.execute("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 50000) "
                             "INSERT INTO numbers SELECT i, i * 7919 % 50021 || 'text' FROM n")
            database.execute("DELETE FROM numbers WHERE number % 2")
        return time.process_time() - start

    return max(1.0, min(work() for _ in range(3)) / 0.15)


def reserve_ports():
    """Return a free port whose successor is free too, and a lock that reserves both.

    The lock keeps test processes that run at the same time from choosing the same ports. The Swift tests of the
    server app use the same ones.
    """
    directory = os.path.join(tempfile.gettempdir(), "wired-integration-ports-%d" % system.user_id())
    os.makedirs(directory, exist_ok=True)
    for port in random.sample(PORT_RANGE, 200):
        lock = open(os.path.join(directory, str(port)), "w")
        try:
            system.lock(lock)
            for number in (port, port + 1):
                for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
                    with socket.socket(socket.AF_INET, kind) as probe:
                        probe.bind(("127.0.0.1", number))
            return port, lock
        except OSError:
            lock.close()
    raise RuntimeError("no free ports")


def link_local_address():
    """The address of the loopback interface that needs a scope id."""
    return "fe80::1%%%s" % ("lo0" if sys.platform == "darwin" else "lo")


def has_address(address):
    try:
        with socket.socket(socket.AF_INET6 if ":" in address else socket.AF_INET) as probe:
            probe.bind(client.own_address(address))
            return True
    except OSError:
        return False


class Daemon:
    """A daemon process in the foreground, with its own root folder."""

    name = None
    binary_variable = None

    def __init__(self, config=None, **files):
        """`config` overrides settings (None removes one, a list repeats it).

        `files` maps names in the root folder to their content.
        """
        self.process = None
        self.failure = None
        self.root = os.path.realpath(tempfile.mkdtemp(prefix="itest-%s-" % self.name))
        self.port, self._port_lock = reserve_ports()
        self.config_path = self.path(self.name + ".conf")
        self.log_path = self.path("output.log")
        self.settings = self.default_settings()
        self.settings.update(config or {})
        self.write_config()
        for name, content in {**self.default_files(), **files}.items():
            self.write(name, content)

    def default_settings(self):
        raise NotImplementedError

    def default_files(self):
        raise NotImplementedError

    def path(self, *components):
        return os.path.join(self.root, *map(system.stored_name, components))

    def write(self, name, content):
        path = self.path(name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as file:
            file.write(client.encode(content))

    def read(self, name):
        with system.patiently(open, self.path(name), "rb") as file:
            return client.text(file.read())

    def write_config(self):
        lines = []
        for name, value in self.settings.items():
            values = value if isinstance(value, list) else [value]
            lines += ["%s = %s\n" % (name, item) for item in values if item is not None]
        # Replace the file at once; the daemon may be reading it.
        self.write(self.config_path + ".new", "".join(lines))
        system.patiently(os.replace, self.config_path + ".new", self.config_path)

    # Process

    def command(self, *options):
        # -L also keeps the messages out of the syslog of the machine.
        return [os.environ[self.binary_variable], "-D", "-d", self.root, "-f", self.config_path,
                "-L", self.path("daemon.log"), *options]

    @classmethod
    def has_sanitizer(cls):
        """Whether the binary was built with AddressSanitizer and UndefinedBehaviorSanitizer."""
        with open(os.environ[cls.binary_variable], "rb") as file:
            content = file.read()
        return b"__asan_init" in content and b"__ubsan_handle" in content

    @staticmethod
    def environment():
        environment = dict(os.environ)
        # The daemon installs its own crash handlers; 2 keeps those of the sanitizer.
        environment["ASAN_OPTIONS"] = ("detect_leaks=0:handle_segv=2:handle_sigbus=2:handle_abort=2:"
                                       "handle_sigill=2:handle_sigfpe=2")
        environment["UBSAN_OPTIONS"] = "print_stacktrace=1"
        environment["TSAN_OPTIONS"] = "suppressions=" + os.path.join(REPOSITORY, "tests", "tsan.supp")
        return environment

    def start(self):
        pid_name = self.settings.get("pid", self.name + ".pid")
        pid_path = self.path(pid_name)
        with open(self.log_path, "ab") as log:
            self.process = subprocess.Popen(self.command(), stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                            env=self.environment(), cwd=self.root)

        def started():
            if self.process.poll() is not None:
                raise AssertionError("%s exited with status %s at startup\n%s"
                                     % (self.name, self.process.returncode, self.log_tail()))
            if not pid_name:
                with socket.socket() as probe:
                    return probe.connect_ex(("127.0.0.1", self.port)) == 0
            # Written once the listen threads run.
            return os.path.exists(pid_path) and self.read(pid_path).strip() == str(self.process.pid)

        wait_until(started, START_TIMEOUT, "%s did not start" % self.name)
        return self

    def run_to_completion(self, *options):
        """Run the daemon with options that make it exit by itself."""
        return subprocess.run(self.command(*options), stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              errors="replace", env=self.environment(), cwd=self.root, timeout=START_TIMEOUT)

    @property
    def running(self):
        return self.process is not None and self.process.poll() is None

    def send_signal(self, number):
        system.send_signal(self.process, number)

    def stop(self, number=signal.SIGTERM):
        """Stop the daemon with a signal and return its exit status."""
        self.send_signal(number)
        return self.process.wait(STOP_TIMEOUT)

    def stop_with_peak_memory(self):
        """Stop the daemon and return the most bytes that it has used."""
        ended = []

        def has_ended():
            ended[:] = os.wait4(self.process.pid, os.WNOHANG)
            return ended[0] != 0

        self.send_signal(signal.SIGTERM)
        wait_until(has_ended, STOP_TIMEOUT, "%s did not stop" % self.name)
        self.process.returncode = os.waitstatus_to_exitcode(ended[1])
        self.check()
        return ended[2].ru_maxrss * (1 if sys.platform == "darwin" else 1024)

    def restart(self):
        status = self.stop()
        if status != 0:
            raise AssertionError("%s exited with status %d" % (self.name, status))
        return self.start()

    def check(self):
        """Raise an AssertionError if the daemon died or reported an error.

        Every problem is raised only once, so that it is not reported again when the test ends.
        """
        problem = None
        match = ERROR_REPORT.search(self.log())
        if match:
            problem = "%s reported: %s" % (self.name, match.group())
        elif self.process is not None and not self.running and self.process.returncode != 0:
            problem = "%s died with status %d" % (self.name, self.process.returncode)
        if problem and problem != self.failure:
            self.failure = problem
            raise AssertionError("%s\n%s" % (problem, self.log_tail()))

    def dispose(self):
        """Stop the daemon if it still runs, check it and remove its root folder."""
        try:
            if self.running and not self.failure:
                try:
                    self.stop()
                except subprocess.TimeoutExpired:
                    raise AssertionError("%s did not stop on TERM\n%s" % (self.name, self.log_tail())) from None
            self.check()
        finally:
            if self.running:
                self.process.kill()
                self.process.wait()
            self._port_lock.close()
            shutil.rmtree(self.root, ignore_errors=True)

    # Log

    def log(self):
        return self.read(self.log_path) if os.path.exists(self.log_path) else ""

    def log_tail(self, lines=60):
        """The last lines of the log, or the first error report if there is one."""
        log = self.log()
        match = ERROR_REPORT.search(log)
        if match:
            report = log[match.start():].splitlines()
            selected = log[:match.start()].splitlines()[-5:] + report[:1] + [
                line for line in report[1:] if not LOG_LINE.match(line)][:lines]
        else:
            selected = log.splitlines()[-lines:]
        return "--- output of %s\n%s\n---" % (self.name, "\n".join(selected))

    def wait_log(self, string, count=1, timeout=client.TIMEOUT):
        wait_until(lambda: self.log().count(string) >= count, timeout, "%r did not appear in the log" % string)


class WiredServer(Daemon):
    name = "wired"
    binary_variable = "WIRED_BIN"

    def default_settings(self):
        return {
            "name": "Test Server", "description": "Integration test",
            "address": "127.0.0.1", "port": self.port,
            "user": system.user_id(), "group": system.group_id(),
            "idle time": 600, "ban time": 1800,
            "zeroconf": "no", "register": "no",
            "files": "files", "search method": "live",
            # Without the folder that the server would add to those of each test.
            "attachments": "no",
            "total downloads": 20, "total uploads": 20, "client downloads": 5, "client uploads": 5,
            "pid": "wired.pid", "status": "wired.status",
            "users": "users", "groups": "groups", "news": "news", "banlist": "banlist",
            "certificate": CERTIFICATE,
        }

    def default_files(self):
        return {
            "users": account_line(user_fields("admin", "secret", **ALL_PRIVILEGES))
                     + account_line(user_fields("guest", get_user_info=1, post_news=1, download=1, upload=1)),
            "groups": "", "news": "", "banlist": "",
            "files/readme.txt": "Hello, Wired\n",
            "files/folder/inner.txt": "inner\n",
            "files/folder/deep/deeper.txt": "deeper\n",
            "files/Uploads/.wired/type": "%d\n" % UPLOADS,
            "files/Drop Box/.wired/type": "%d\n" % DROPBOX,
            "files/Drop Box/dropped.txt": "dropped\n",
        }

    def connect(self, **options):
        return client.ControlConnection(self.port, **options)

    def file(self, *components):
        return self.path("files", *components)

    def read_accounts(self, name):
        """The users or groups file without the identities, which the server adds to every line."""
        return re.sub(r":id=[0-9a-f]{32}(?=[:\n])", "", self.read(name))

    def identities(self, name="users"):
        """The identity of each account in the users or groups file."""
        return dict(re.findall(r"^([^#:\n][^:\n]*):.*:id=([0-9a-f]{32})(?=[:\n])", self.read(name), re.MULTILINE))

    def status(self):
        names = ("started", "users", "total_users", "downloads", "total_downloads", "uploads", "total_uploads",
                 "downloaded", "uploaded")
        return dict(zip(names, map(int, self.read("wired.status").split())))


class Tracker(Daemon):
    name = "trackerd"
    binary_variable = "TRACKERD_BIN"

    def default_settings(self):
        return {
            "name": "Test Tracker", "description": "Integration test tracker",
            "address": "127.0.0.1", "port": self.port,
            "user": system.user_id(), "group": system.group_id(),
            "min update time": 300, "max update time": 10,
            "lookup": "yes", "reverse lookup": "no", "strict lookup": "no", "allow multiple": "no",
            "pid": "trackerd.pid", "status": "trackerd.status",
            "banlist": "banlist", "categories": "categories", "servers": "servers",
            "certificate": CERTIFICATE,
        }

    def default_files(self):
        return {"banlist": "", "categories": "Chat\nFiles\n"}

    def connect(self, **options):
        return client.Connection(self.port, **options)


class DaemonTestCase(unittest.TestCase):
    """Base class: daemons and connections of a test are always cleaned up."""

    maxDiff = 4000

    def setUp(self):
        self.daemons = []

    def _start(self, daemon_class, config, files, start):
        variable = daemon_class.binary_variable
        binary = os.environ.get(variable)
        if not binary:
            self.skipTest("%s is not set; it must name the %s binary to test" % (variable, daemon_class.name))
        if not os.access(binary, os.X_OK):
            self.fail("%s names %s, which is not an executable" % (variable, binary))
        daemon = daemon_class(config, **files)
        self.daemons.append(daemon)
        self.addCleanup(daemon.dispose)
        if start:
            daemon.start()
        return daemon

    def start_server(self, config=None, start=True, files=None, **accounts):
        """Start wired. `files` replaces files in the root, `accounts` adds users with these privileges."""
        files = dict(files or {})
        if accounts:
            lines = "".join(account_line(user_fields(name, **fields)) for name, fields in accounts.items())
            files["users"] = files.get("users", self._default_users()) + lines
        return self._start(WiredServer, config, files, start)

    @staticmethod
    def _default_users():
        return WiredServer.default_files(None)["users"]

    def start_tracker(self, config=None, start=True, files=None):
        return self._start(Tracker, config, dict(files or {}), start)

    def clock_environment(self, path):
        """For a program with a clock of its own: its difference to that of the system is in this file."""
        if "CLOCK_LIBRARY" not in os.environ:
            self.skipTest("needs CLOCK_LIBRARY, the library testclock of a build on macOS")
        with open(path, "wb") as file:
            file.write(bytes(8))
        return {"DYLD_INSERT_LIBRARIES": os.environ["CLOCK_LIBRARY"], "WIRED_TEST_CLOCK": path}

    @staticmethod
    def set_clock(path, hours):
        with open(path, "r+b", buffering=0) as file:
            os.pwrite(file.fileno(), struct.pack("q", hours * 3600), 0)

    def start_with_clock(self, daemon):
        """Returns a function that sets the clock of the daemon forward by some hours, compared with that of the system."""
        environment = {**daemon.environment(), **self.clock_environment(daemon.path("clock"))}
        daemon.environment = lambda: environment
        daemon.start()
        return functools.partial(self.set_clock, daemon.path("clock"))

    def connect(self, daemon, **options):
        connection = daemon.connect(**options)
        self.addCleanup(connection.close)
        return connection

    # Nobody can ban their own address, so whoever bans others in a test comes from the second one.
    BOTH_ADDRESSES = {"address": ["127.0.0.1", "::1"]}
    OTHER_ADDRESS = {"host": "::1"}

    def login(self, server, user="guest", password="", ends={}, **options):
        if user == "admin" and not password:
            password = "secret"
        return self.connect(server, **ends).login(user, password, **options)

    def reload(self, daemon, **settings):
        """Change settings, named with _ in place of spaces, and wait until the daemon uses them."""
        self.begin_reload(daemon, **settings)
        # A daemon handles one signal after the other, so it has finished when it says that it ignores the next one.
        count = daemon.log().count("Signal PIPE received")
        daemon.send_signal(signal.SIGPIPE)
        daemon.wait_log("Signal PIPE received", count + 1)

    def begin_reload(self, daemon, **settings):
        """The same, but only wait until the daemon begins to read them, for tests of what happens meanwhile."""
        daemon.settings.update({name.replace("_", " "): value for name, value in settings.items()})
        daemon.write_config()
        count = daemon.log().count("Signal HUP received")
        daemon.send_signal(signal.SIGHUP)
        daemon.wait_log("Signal HUP received", count + 1)

    def assert_alive(self, server):
        """The server still runs without error reports and serves a new client."""
        server.check()
        try:
            with server.connect() as connection:
                connection.login()
                connection.sync()
        except (OSError, client.ProtocolError):
            # A crash explains the failure better than the lost connection does.
            time.sleep(0.2)
            server.check()
            raise
        server.check()

    def require_plain_sessions(self, reason):
        """For tests of what only Wired 1.1 does, which are the same in a run with tags or make no sense there."""
        if client.TAGGED:
            self.skipTest("only for plain sessions: " + reason)

    def require_sanitizer(self, daemon):
        """For errors that only a build with sanitizers detects reliably."""
        if not daemon.has_sanitizer():
            self.skipTest("needs a build with AddressSanitizer and UndefinedBehaviorSanitizer")

    def assert_error(self, code, connection, command, *arguments):
        self.assertEqual([code], connection.codes(command, *arguments), "%s %s" % (command, arguments))
