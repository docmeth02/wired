"""Starts a copy of Wired Classic with uidriver.dylib and controls it.

The copy has its own bundle identifier and home folder, so that it neither sees nor changes the
settings of the user.
"""

import json
import os
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "integration"))

import harness

IDENTIFIER = "com.zanka.WiredClientTest"
START_TIMEOUT = 30.0

LANGUAGES = {"en": "English", "de": "German", "fr": "French", "it": "Italian", "ja": "Japanese"}

SETTINGS = {
    "WCNick": "Tester",
    "WCShowConnectAtStartup": False,
    "WCShowDockAtStartup": False,
    "WCShowTrackersAtStartup": False,
    "WCConfirmDisconnect": False,
}


class ClientError(Exception):
    """The client raised an exception while it executed a command."""


def path(name):
    """An argument that names an object in the client."""
    return {"path": name}


class Client:
    def __init__(self, language="en", home_files=None, **settings):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix="uitest-", dir="/tmp"))
        self.identifier = "%s.%s" % (IDENTIFIER, uuid.uuid4().hex[:12])
        self.downloads = os.path.join(self.root, "Downloads")
        self.log_path = os.path.join(self.root, "output.log")
        self.process = None
        self.stream = None
        try:
            self._start(language, home_files or {}, {**SETTINGS, "WCDownloadFolder": self.downloads, **settings})
        except BaseException:
            self.dispose()
            raise

    def _start(self, language, home_files, settings):
        app = os.path.join(self.root, "Wired Classic.app")
        home = os.path.join(self.root, "home")
        os.makedirs(self.downloads)
        os.makedirs(os.path.join(home, "Library", "Preferences"))

        for name, data in home_files.items():
            os.makedirs(os.path.dirname(os.path.join(home, name)), exist_ok=True)
            with open(os.path.join(home, name), "wb") as file:
                file.write(data)

        # Cloned, not copied, on APFS.
        subprocess.run(["cp", "-Rc", os.environ["CLIENT_APP"], app], check=True)
        info_path = os.path.join(app, "Contents", "Info.plist")
        with open(info_path, "rb") as file:
            info = plistlib.load(file)
        info.update(CFBundleIdentifier=self.identifier, LSUIElement=True)
        info.pop("CFBundleURLTypes", None)
        with open(info_path, "wb") as file:
            plistlib.dump(info, file)
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True, capture_output=True)
        subprocess.run(["defaults", "import", self.identifier, "-"], input=plistlib.dumps(settings), check=True)

        socket_path = os.path.join(self.root, "driver")
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(socket_path)
            listener.listen()
            listener.setblocking(False)
            environment = harness.Daemon.environment()
            environment.update(CFFIXED_USER_HOME=home, UIDRIVER_SOCKET=socket_path,
                               DYLD_INSERT_LIBRARIES=os.environ["UIDRIVER_LIBRARY"])
            with open(self.log_path, "wb") as log:
                self.process = subprocess.Popen(
                    [os.path.join(app, "Contents", "MacOS", "Wired Classic"),
                     "-AppleLanguages", "(%s)" % language, "-AppleLocale", language, "-ApplePersistenceIgnoreState", "YES"],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=environment, cwd=self.root)

            def accept():
                if self.process.poll() is not None:
                    raise AssertionError("the client exited with status %s at startup\n%s"
                                         % (self.process.returncode, self.log_tail()))
                try:
                    return listener.accept()
                except BlockingIOError:
                    return None

            connection, _ = harness.wait_until(accept, START_TIMEOUT, "the client did not start")
        connection.settimeout(START_TIMEOUT)
        self.stream = connection.makefile("rw", encoding="utf-8", newline="\n")
        connection.close()

    def dispose(self):
        try:
            if self.stream:
                try:
                    self.stream.close()
                except OSError:
                    pass
            if self.process:
                try:
                    self.process.wait(5)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait()
        finally:
            subprocess.run(["defaults", "delete", self.identifier], capture_output=True)
            preferences = os.path.expanduser("~/Library/Preferences/%s.plist" % self.identifier)
            if os.path.exists(preferences):
                os.unlink(preferences)
            shutil.rmtree(self.root, ignore_errors=True)

    def log(self):
        with open(self.log_path, encoding="utf-8", errors="replace") as file:
            return file.read()

    def log_tail(self):
        return "--- output of the client\n%s\n---" % "\n".join(self.log().splitlines()[-60:])

    def check(self):
        """Raise an AssertionError if the client died or reported an error."""
        problems = [line for line in self.log().splitlines()
                    if harness.ERROR_REPORT.search(line) or "*** " in line or "unrecognized selector" in line]
        if problems or self.process.poll() is not None:
            raise AssertionError("the client failed (status %s): %s\n%s"
                                 % (self.process.poll(), problems[:3], self.log_tail()))

    # Commands

    def execute(self, operation, **arguments):
        try:
            self.stream.write(json.dumps({"do": operation, **arguments}) + "\n")
            self.stream.flush()
            line = self.stream.readline()
        except OSError as error:
            raise AssertionError("the client does not answer %s %s: %s\n%s"
                                 % (operation, arguments, error, self.log_tail())) from None
        if not line:
            raise AssertionError("the client has ended during %s %s\n%s" % (operation, arguments, self.log_tail()))
        reply = json.loads(line)
        if "error" in reply:
            raise ClientError("%s %s: %s" % (operation, arguments, reply["error"]))
        return reply["value"]

    def get(self, name):
        return self.execute("get", path=name)

    def call(self, target, selector, *arguments, **options):
        return self.execute("call", path=target, selector=selector, arguments=list(arguments), **options)

    def action(self, target, selector, *arguments):
        """Call a method without waiting for it, because it may open a modal dialog."""
        self.call(target, selector, *(arguments or (None,)), later=True)

    def setting(self, key, value):
        self.call("WCSettings.settings", "setObject:forKey:", value, key)

    def drag(self, table_view, *rows, variable="drag"):
        """Start to drag rows; the variable can be dropped."""
        self.execute("drag", path=table_view, rows=rows, **{"as": variable})

    def appearance(self, name):
        self.execute("appearance", name=name)

    # Windows

    def windows(self, name=None, **properties):
        return [window for window in self.execute("windows")
                if name in (None, window["name"]) and all(window[key] == value for key, value in properties.items())]

    def window(self, name):
        """Wait for a window of this controller."""
        return harness.wait_until(lambda: self.windows(name), message="no window of %s" % name)[0]

    def sheet(self, parent=None):
        """Wait for a sheet, optionally on the window of a controller."""
        def find():
            return [window for window in self.windows(sheet=True) if parent in (None, window["parent"])]
        return harness.wait_until(find, message="no sheet on %s" % parent)[0]

    def wait_no_sheet(self):
        harness.wait_until(lambda: not self.windows(sheet=True), message="the sheet did not close")

    def press(self, window, button):
        """Click a button, given by its title or its action."""
        self.execute("press", window=window["number"], button=button)

    def save(self, window, file, scale=2):
        """Save an image of a window and its sheet; return the average brightness."""
        return self.execute("save", window=window["number"], file=os.path.abspath(file), scale=scale)

    @staticmethod
    def texts(window):
        return [control["text"] for control in window["controls"]]

    # Connections

    def open(self, server, user="guest", password="", variable="connection", host="127.0.0.1"):
        """Start to connect; the connection can be used as `variable`."""
        self.call("WIURL", "URLWithString:", "wired://%s:%s@%s:%d/" % (user, password, host, server.port), **{"as": "url"})
        self.call("WCServerConnection", "serverConnectionWithURL:", path("url"), **{"as": variable})
        self.call(variable, "showWindow:", None)
        self.call(variable, "connect")

    def login(self, server, user="guest", password="", variable="connection", host="127.0.0.1"):
        """Connect and wait until the login is complete."""
        if user == "admin" and not password:
            password = "secret"
        self.open(server, user, password, variable, host)
        self.wait_connected(variable)

    def wait_connected(self, variable="connection"):
        harness.wait_until(lambda: self.get(variable + ".isConnected") and self.windows("WCPublicChat")
                           and self.get(variable + ".chat._userListTableView.numberOfRows"), message="no login")

    def type_text(self, text_view, text):
        """Replace the text and press return."""
        self.call(text_view, "setString:", text)
        self.call(text_view, "doCommandBySelector:", "insertNewline:")

    def select(self, table_view, *rows):
        self.call(table_view, "selectRowIndexes:byExtendingSelection:", {"rows": rows}, False)
