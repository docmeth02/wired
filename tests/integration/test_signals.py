"""Signals, reloading the configuration, stopping, and command line options."""

import os
import re
import signal
import socket
import ssl
import struct
import threading
import time
import unittest

import client
import system
from harness import ALL_PRIVILEGES, DaemonTestCase, FULL_VERSION, PRIVILEGES, account_line, user_fields, wait_until


class ResetTest(DaemonTestCase):
    """Clients that are gone before the server has answered them. Without any login, they ended the server on macOS."""

    def reset_connections(self, port, count=100):
        hello = ssl.MemoryBIO()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname = False
        with self.assertRaises(ssl.SSLWantReadError):
            context.wrap_bio(ssl.MemoryBIO(), hello).do_handshake()
        hello = hello.read()

        def run():
            for _ in range(count):
                try:
                    with socket.create_connection(("127.0.0.1", port)) as connection:
                        connection.sendall(hello)
                        connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                except OSError:
                    # The server may refuse one; whether it still runs is checked at the end.
                    pass

        threads = [threading.Thread(target=run) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()

    def test_server(self):
        server = self.start_server()
        # From then on, macOS has threads of its own in the server.
        self.login(server).list("/")
        for port in (server.port, server.port + 1):
            self.reset_connections(port)
        self.assertIsNone(server.process.poll())
        self.assertNotIn("Signal PIPE", server.log())

    def test_tracker(self):
        tracker = self.start_tracker()
        self.reset_connections(tracker.port)
        self.assertIsNone(tracker.process.poll())
        self.assertNotIn("Signal PIPE", tracker.log())


class SignalTest(DaemonTestCase):
    def test_reload_name(self):
        server = self.start_server()
        guest = self.login(server)
        self.reload(server, name="Renamed", description="Changed")
        self.assertEqual(["Renamed", "Changed"], guest.wait_for(200).fields[2:4])
        with server.connect() as connection:
            self.assertEqual(["Renamed", "Changed"], connection.hello().fields[2:4])
        self.assert_alive(server)

    def test_pipe_signal_after_a_folder_was_created(self):
        """macOS then has threads of its own in the server. While the main thread was busy, one of them got the signal,
        which ended the server."""
        server = self.start_server()
        for number in range(10):
            self.assertEqual([], self.login(server, "admin").codes("FOLDER", "/%d" % number))
            self.reload(server, description=number)
        self.assert_alive(server)

    @unittest.skipIf(system.WINDOWS, "Windows has no named pipes among the files")
    def test_reload_while_starting(self):
        """Wired Classic Server.app sends the signal as soon as the process exists."""
        server = self.start_server({"banner": "banner.png"}, start=False)
        os.mkfifo(server.path("banner.png"))

        def answer():
            # The server waits for the banner until the file is closed.
            with open(server.path("banner.png"), "wb") as file:
                os.unlink(server.path("banner.png"))
                server.write("banner.png", b"image")
                wait_until(lambda: server.process, message="the process is not known")
                server.send_signal(signal.SIGHUP)
                file.write(b"image")

        thread = threading.Thread(target=answer)
        thread.start()
        server.start()
        thread.join()
        server.wait_log("Signal HUP received")
        self.assert_alive(server)

    def start_with_ignored_signals(self, start):
        """As with nohup. It gets the signal all the time until it has started."""
        daemon = start(start=False)
        command = daemon.command()
        daemon.command = lambda: ["/bin/sh", "-c", 'trap "" HUP USR1 USR2; : > ignored; exec "$@"', "sh", *command]

        def send():
            wait_until(lambda: daemon.process and os.path.exists(daemon.path("ignored")))
            while daemon.running and not os.path.exists(daemon.path(daemon.name + ".pid")):
                daemon.send_signal(signal.SIGHUP)
                time.sleep(0.001)

        thread = threading.Thread(target=send)
        thread.start()
        daemon.start()
        thread.join()
        return daemon

    @unittest.skipIf(system.WINDOWS, "Windows has no signals that could be ignored")
    def test_ignored_signals(self):
        """Whoever starts the server may ignore them. Only the server can say what they do."""
        server = self.start_with_ignored_signals(self.start_server)
        self.reload(server, name="Renamed")
        with server.connect() as connection:
            self.assertEqual("Renamed", connection.hello().fields[2])
        server.send_signal(signal.SIGUSR1)
        server.wait_log("USR1 ignored")
        server.send_signal(signal.SIGUSR2)
        server.wait_log("USR2 ignored")
        self.assert_alive(server)

    @unittest.skipIf(system.WINDOWS, "Windows has no signals that could be ignored")
    def test_ignored_signals_of_the_tracker(self):
        """It has no use for the other ones, which must not end it."""
        tracker = self.start_with_ignored_signals(self.start_tracker)
        tracker.send_signal(signal.SIGUSR1)
        tracker.send_signal(signal.SIGUSR2)
        self.reload(tracker, name="Renamed")
        with tracker.connect() as connection:
            self.assertEqual("Renamed", connection.request("HELLO", reply=200).fields[2])
        self.assertIsNone(tracker.process.poll())

    def test_reload_accounts(self):
        """Accounts edited by hand apply to users who are logged in."""
        server = self.start_server()
        guest = self.login(server)
        identity = "id=" + server.identities()["guest"]
        server.write("users", account_line(user_fields("guest", files="", broadcast=1) + [identity]))
        self.reload(server)
        self.assertEqual("1", guest.wait_for(602).named(PRIVILEGES)["broadcast"])
        self.assertEqual([309], guest.codes("BROADCAST", "text"))
        self.assert_error(516, guest, "POST", "text")

    def test_reload_limits_and_banner(self):
        server = self.start_server({"client downloads": 1}, files={"banner.png": b"image"})
        guest = self.login(server)
        self.reload(server, client_downloads=2, banner="banner.png")
        guest.wait_for(602)
        self.assertEqual(["aW1hZ2U="], guest.request("BANNER", reply=203).fields)
        for path in ("/readme.txt", "/folder/inner.txt"):
            guest.send("GET", path, 0)
            guest.wait_transfer(path)

    def test_reload_with_broken_config(self):
        server = self.start_server()
        guest = self.login(server)
        config = server.read(server.config_path).replace("name = Test Server", "name = Renamed")
        self.assertIn("name = Renamed", config)
        # On Windows any user is the one that runs the server.
        user = "ban time = x" if system.WINDOWS else "user = no-such-user"
        for number, line in enumerate(("nonsense", "port = 99999999", user, "bandwidth = fast"), 1):
            server.write(server.config_path, config + line + "\n")
            server.send_signal(signal.SIGHUP)
            server.wait_log("Keeping the previous settings", number)
            self.assertRegex(server.log(), r'Error: Could not interpret the setting "%s" at .* line \d+: '
                             % line.split(" =")[0])
        os.unlink(server.config_path)
        server.send_signal(signal.SIGHUP)
        server.wait_log("Keeping the previous settings", 5)
        guest.sync()
        self.assertEqual([], [code for code in guest.codes("PING") if code == 602])
        with server.connect() as connection:
            self.assertEqual("Test Server", connection.hello().fields[2])
        # a setting of another version is no reason to refuse the file
        server.write(server.config_path, config + "= x\nno such setting = 1\n")
        server.send_signal(signal.SIGHUP)
        guest.wait_for(602)
        with server.connect() as connection:
            self.assertEqual("Renamed", connection.hello().fields[2])
        server.check()

    def test_reload_under_load(self):
        server = self.start_server()
        guests = [self.login(server) for _ in range(4)]
        for number in range(20):
            self.begin_reload(server, name="Name %d" % number)
            for guest in guests:
                guest.exchange("SAY", 1, "text")
                guest.exchange("PRIVILEGES")
        self.reload(server)
        with server.connect() as connection:
            self.assertEqual("Name 19", connection.hello().fields[2])
        self.assert_alive(server)

    def test_reload_does_not_disturb_requests(self):
        """wi_settings_read_file (wi-settings.c) clears all settings before it reads them again, without a lock, so
        requests at that moment see no files folder ("Could not open (null)") or use a freed string."""
        server = self.start_server()
        guest = self.login(server)
        errors = []
        try:
            for _ in range(100):
                server.send_signal(signal.SIGHUP)
                for _ in range(5):
                    errors += [code for code in guest.codes("STAT", "/readme.txt") if 500 <= code < 600]
        except (client.ProtocolError, OSError):
            pass        # assert_alive shows the reason
        self.assert_alive(server)
        self.assertEqual([], errors)

    def test_reload_without_paths(self):
        """Settings that are not in the file have no default ("users" is NULL): crash at the next use."""
        server = self.start_server()
        guest = self.login(server)
        self.reload(server, users=None)
        try:
            guest.sync()
        except (client.ProtocolError, OSError):
            pass        # assert_alive shows the reason
        self.assert_alive(server)

    def test_usr1_without_trackers(self):
        server = self.start_server()
        server.send_signal(signal.SIGUSR1)
        server.wait_log("USR1 ignored")
        self.assert_alive(server)

    def assert_stops_cleanly(self, server, number=signal.SIGTERM):
        self.assertEqual(0, server.stop(number))
        server.check()
        for name in ("wired.pid", "wired.status"):
            self.assertFalse(os.path.exists(server.path(name)), name)
        with self.assertRaises(ConnectionRefusedError):
            socket.create_connection(("127.0.0.1", server.port), 5)

    def test_stop(self):
        for number in (signal.SIGTERM, signal.SIGINT):
            with self.subTest(number.name):
                self.assert_stops_cleanly(self.start_server(), number)

    def test_stop_with_clients(self):
        server = self.start_server()
        clients = [self.login(server) for _ in range(5)] + [self.connect(server)]
        self.assert_stops_cleanly(server)
        for connection in clients:
            connection.wait_closed()

    def stop_during_transfers(self):
        server = self.start_server(files={"files/slow.bin": bytes(5000000)},
                                   slow=dict(ALL_PRIVILEGES, download_speed=20000, upload_speed=20000))
        slow = self.login(server, "slow")
        download = slow.start_download("/slow.bin")
        self.assertTrue(download.read_some(1))
        upload, _ = slow.start_upload("/up.bin", bytes(5000000))
        upload.write(bytes(8192))
        wait_until(lambda: server.status()["uploads"] == 1)
        self.assertEqual(0, server.stop())
        server.check()
        self.assertFalse(os.path.exists(server.path("wired.pid")))
        return server

    def test_stop_during_transfers(self):
        self.stop_during_transfers()

    def test_stop_during_transfers_removes_status_file(self):
        """main (main.c) deletes wired.status while transfer threads are still ending, which write it again. This is
        a race, therefore several attempts."""
        for _ in range(8):
            self.assertFalse(os.path.exists(self.stop_during_transfers().path("wired.status")))

    def update_status(self, daemon):
        """Have the status written a few times, which happens at most once in a second."""
        for _ in range(3):
            with daemon.connect() as connection:
                if daemon.name == "wired":
                    connection.login()
                else:
                    connection.request("HELLO", reply=200)
                    connection.request("REGISTER", "Chat", "wired://127.0.0.1/", "Name", 64000, "", reply=700)
            time.sleep(1.1)

    def test_default_pid_and_status(self):
        """wired.conf and trackerd.conf document these defaults, and wiredctl and trackerdctl rely on them."""
        for start in (self.start_server, self.start_tracker):
            with self.subTest(start.__name__):
                daemon = start(start=False)
                del daemon.settings["pid"], daemon.settings["status"]
                daemon.write_config()
                daemon.start()
                paths = [daemon.path(daemon.name + suffix) for suffix in (".pid", ".status")]
                # The second one is written right after the first one, for which start() waits.
                wait_until(lambda: all(map(os.path.exists, paths)))
                self.assertEqual(0, daemon.stop())
                self.assertEqual([False, False], [os.path.exists(path) for path in paths])

    def test_empty_pid_and_status(self):
        """Nothing is written then, and nothing is wrong."""
        for start in (self.start_server, self.start_tracker):
            with self.subTest(start.__name__):
                daemon = start({"pid": "", "status": ""})
                files = set(os.listdir(daemon.root))
                self.update_status(daemon)
                self.assertFalse([name for name in files | set(os.listdir(daemon.root))
                                  if name.endswith((".pid", ".status", "~"))])
                self.assertEqual(0, daemon.stop())
                self.assertNotRegex(daemon.log(), "Could not (write|delete)")

    def test_unwritable_status(self):
        """The daemons are still useful without this file, so they only warn, and not at each update."""
        for start in (self.start_server, self.start_tracker):
            with self.subTest(start.__name__):
                daemon = start({"status": "missing/status"})
                message = "Could not write to missing/status: No such file or directory"
                self.update_status(daemon)
                self.assertEqual(1, daemon.log().count(message), daemon.log_tail())
                os.mkdir(daemon.path("missing"))
                self.update_status(daemon)
                self.assertTrue(os.path.exists(daemon.path("missing", "status")))
                os.rename(daemon.path("missing"), daemon.path("moved"))
                self.update_status(daemon)
                self.assertEqual(2, daemon.log().count(message), daemon.log_tail())
                self.assertEqual(0, daemon.stop())

    def test_unwritable_pid_and_status(self):
        """The server is still useful without these files, so it only warns."""
        server = self.start_server()
        self.reload(server, pid="missing/wired.pid", status="missing/wired.status")
        self.login(server)
        server.wait_log("Could not write to missing/wired.status")
        self.reload(server, status="other/wired.status")
        self.login(server)
        server.wait_log("Could not write to other/wired.status")
        self.assert_alive(server)
        self.assertEqual(0, server.stop())

    def test_restart_uses_same_ports(self):
        server = self.start_server()
        guest = self.login(server)
        guest.download("/readme.txt")
        server.restart()
        self.login(server).download("/readme.txt")


class UnfinishedResetTest(DaemonTestCase):
    def test_start(self):
        """Wired Classic Server moves files. As long as some are old and others new, no server uses them."""
        server = self.start_server(start=False)
        folder = server.path("Replaced Files", "2027-01-04 20.15.00")
        os.makedirs(folder + ".unfinished")
        result = server.run_to_completion()
        self.assertNotEqual(0, result.returncode)
        self.assertIn("2027-01-04 20.15.00.unfinished\"", result.stdout + result.stderr)
        self.assertFalse(os.path.exists(server.path("database")))
        self.assertEqual(0, server.run_to_completion("-t").returncode)
        # Nor does anything else change the files.
        before = {name: server.read(name) for name in ("users", "groups", "banlist")}
        for command in (("backup-database", "copy"), ("restore-database",), ("restore-accounts", "-y"), ("lift-bans",)):
            with self.subTest(command=command):
                result = server.run_to_completion(*command)
                self.assertEqual(1, result.returncode, result.stdout + result.stderr)
                self.assertIn("2027-01-04 20.15.00.unfinished\"", result.stderr)
        self.assertFalse(os.path.exists(server.path("copy")))
        self.assertEqual(before, {name: server.read(name) for name in before})
        os.rename(folder + ".unfinished", folder)
        server.start()
        self.assert_alive(server)


class CommandLineTest(DaemonTestCase):
    def test_config_test(self):
        server = self.start_server(start=False)
        result = server.run_to_completion("-t")
        self.assertEqual((0, "Config OK\n"), (result.returncode, result.stdout), result.stderr)

    def test_broken_config(self):
        for start in (self.start_server, self.start_tracker):
            for line in ("nonsense", "user = no-such-user", "group = no-such-group", "port = none"):
                if system.WINDOWS and line.startswith(("user", "group")):
                    continue        # it is always the one that runs the server
                with self.subTest(start=start.__name__, line=line):
                    daemon = start(start=False)
                    config = daemon.read(daemon.config_path) + "no such setting = 1\n"
                    daemon.write(daemon.config_path, config)
                    self.assertEqual(0, daemon.run_to_completion("-t").returncode)
                    daemon.write(daemon.config_path, config + line + "\n")
                    for options in (("-t",), ()):
                        result = daemon.run_to_completion(*options)
                        self.assertNotEqual(0, result.returncode)
                        self.assertNotIn("Config OK", result.stdout)
                        self.assertIn("line %d: " % (config.count("\n") + 1), result.stdout + result.stderr)

    def test_version(self):
        for start, name, protocol in ((self.start_server, "Wired Classic", "1.1 and 1.2"),
                                      (self.start_tracker, "Wired Tracker", "1.0")):
            result = start(start=False).run_to_completion("-v")
            self.assertRegex(result.stderr, r"(?m)^%s %s, protocol %s," % (name, FULL_VERSION, re.escape(protocol)))

    def test_missing_config(self):
        server = self.start_server(start=False)
        os.unlink(server.config_path)
        self.assertNotEqual(0, server.run_to_completion().returncode)

    def test_port_in_use(self):
        server = self.start_server(start=False)
        with socket.create_server(("127.0.0.1", server.port)):
            result = server.run_to_completion()
        self.assertNotEqual(0, result.returncode)
        self.assertIn("No addresses available", result.stderr)
