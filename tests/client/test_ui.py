"""Uses the Mac client like a person would, and checks the result in the client and on the server."""

import base64
import hashlib
import os
import plistlib
import re
import signal
import socket
import ssl
import struct
import subprocess
import threading
import time
import types
import unittest
import zlib

import client as protocol
import driver
import fakeserver
import harness
from driver import path
from harness import wait_until

MEGABYTE = 1024 * 1024

# WCTransferState
FINISHED = 11
STOPPED = 8
DROPBOX = 3

# Images of all windows are saved here if it is set.
IMAGES = os.environ.get("UITEST_IMAGES")
HAS_CONSOLE = os.environ.get("CLIENT_CONSOLE", "1") == "1"  # only in debug builds


def certificate_fingerprint(certificate):
    with open(certificate) as file:
        text = file.read()
    start = text.index("-----BEGIN CERTIFICATE-----")
    end = text.index("-----END CERTIFICATE-----")
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(text[start:end] + "-----END CERTIFICATE-----\n")).hexdigest()


def create_certificate(certificate):
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=other",
                    "-keyout", certificate + ".key", "-out", certificate + ".crt"], check=True, capture_output=True)
    with open(certificate, "w") as file:
        for part in (certificate + ".key", certificate + ".crt"):
            with open(part) as source:
                file.write(source.read())


def black_png(width, height):
    """Has one bit per pixel, so a huge image is a small file."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    row = bytes(1 + (width + 7) // 8)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 1, 0, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))


def numbers(size):
    return [int(float(number)) for number in re.findall(r"[\d.]+", str(size))][-2:]


class ClientTestCase(harness.DaemonTestCase):
    def start_client(self, language="en", **settings):
        for variable in ("CLIENT_APP", "UIDRIVER_LIBRARY"):
            if not os.environ.get(variable):
                self.skipTest("%s is not set" % variable)
        client = driver.Client(language, **settings)
        self.daemons.append(client)
        self.addCleanup(client.dispose)
        # Runs before the client is disposed of.
        self.addCleanup(client.check)
        return client

    def start_both(self, user="guest", config=None, files=None, accounts=None, **settings):
        server = self.start_server(config, files=files, **(accounts or {}))
        client = self.start_client(**settings)
        client.login(server, user)
        return server, client

    def expect_other_certificate(self, client, port):
        """Make the client remember a certificate that the server does not have."""
        client.call("WIURL", "URLWithString:", "wired://127.0.0.1:%d/" % port, **{"as": "url"})
        client.call("WCSettings.settings", "setCertificateFingerprint:forURL:", "00" * 32, path("url"))

    def wait_text(self, client, text_view, text):
        wait_until(lambda: text in client.get(text_view + ".string"), message="%r did not appear in %s" % (text, text_view))


class LoginTest(ClientTestCase):
    def test_first_connection(self):
        """The fingerprint is remembered and shown."""
        server, client = self.start_both()
        fingerprint = certificate_fingerprint(harness.CERTIFICATE)
        self.wait_text(client, "connection.chat._chatOutputTextView", fingerprint)
        self.assertEqual({"127.0.0.1:%d" % server.port: fingerprint},
                         client.call("WCSettings.settings", "objectForKey:", "WCCertificateFingerprints"))
        client.action("connection.serverInfo", "showWindow:")
        self.assertIn(fingerprint, client.texts(client.window("WCServerInfo")))

        client.call("connection.chat._chatOutputTextView", "setString:", "")
        client.call("connection", "disconnect")
        wait_until(lambda: not client.get("connection.isConnected"))
        client.call("connection", "reconnect")
        client.wait_connected()
        self.assertNotIn(fingerprint, client.get("connection.chat._chatOutputTextView.string"))

    def test_certificate_key(self):
        client = self.start_client()
        for url, key in (("wired://Example.COM", "example.com:2000"), ("wired://[2001:DB8::1]:3000", "[2001:db8::1]:3000")):
            client.call("WIURL", "URLWithString:", url, **{"as": "url"})
            self.assertEqual(key, client.call("WCSettings", "_certificateKeyForURL:", path("url")))

    def test_unreadable_certificates(self):
        server = self.start_server()
        client = self.start_client(WCCertificateFingerprints="damaged")
        client.open(server)
        client.press(client.sheet(), "OK")
        client.wait_no_sheet()
        wait_until(lambda: client.get("connection._link") is None)
        self.assertFalse(client.get("connection.isConnected"))

    def test_unsaved_certificate(self):
        """A certificate that could not be remembered is not trusted later either."""
        server = self.start_server()
        client = self.start_client()
        client.call("NSString", "stringWithString:", "yes", **{"as": "preferencesFail"})
        client.open(server)
        client.press(client.sheet(), "OK")
        client.wait_no_sheet()
        wait_until(lambda: client.get("connection._link") is None)
        self.assertEqual({}, client.call("WCSettings.settings", "objectForKey:", "WCCertificateFingerprints"))

    def test_changed_certificate(self):
        server, client = self.start_both("admin")
        other = server.path("other.pem")
        create_certificate(other)
        server.stop()
        client.press(client.sheet("WCPublicChat"), "OK")
        client.wait_no_sheet()
        server.settings["certificate"] = other
        server.write_config()
        server.start()

        client.call("connection", "reconnect")
        alert = client.sheet()
        texts = " ".join(client.texts(alert)).replace("\n", "")
        self.assertIn(certificate_fingerprint(harness.CERTIFICATE), texts)
        self.assertIn(certificate_fingerprint(other), texts)
        client.press(alert, "Disconnect")
        client.wait_no_sheet()
        wait_until(lambda: client.get("connection._link") is None)
        self.assertFalse(client.get("connection.isConnected"))

        client.call("connection", "reconnect")
        client.press(client.sheet(), "Accept New Certificate")
        client.wait_connected()

    def test_close_chat_after_refused_certificate(self):
        """The window of the connection is open then, and closes with the chat."""
        server, client = self.start_both()
        client.call("connection", "disconnect")
        wait_until(lambda: client.get("connection._link") is None)
        self.expect_other_certificate(client, server.port)
        client.call("connection", "reconnect")
        client.call("connection", "showWindow:", None)
        client.press(client.sheet(), "Disconnect")
        client.wait_no_sheet()
        wait_until(lambda: client.get("connection._link") is None)
        client.call("connection.news", "self", **{"as": "news"})
        owners = client.get("news.retainCount")
        client.call("connection.chat", "close")
        wait_until(lambda: not client.windows("WCPublicChat") and not client.windows("WCServerConnection"))
        time.sleep(0.5)
        self.assertEqual(owners - 1, client.get("news.retainCount"), "not released exactly once")

    def test_nothing_is_sent_before_the_check(self):
        """Not even to a server that sends messages without being asked."""
        client = self.start_client()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(harness.CERTIFICATE)
        port, lock = harness.reserve_ports()
        self.addCleanup(lock.close)
        with socket.create_server(("127.0.0.1", port)) as listener:
            listener.settimeout(harness.START_TIMEOUT)
            self.expect_other_certificate(client, port)
            client.call("WIURL", "URLWithString:", "wired://admin:secret@127.0.0.1:%d/" % port, **{"as": "url"})
            client.call("WCServerConnection", "serverConnectionWithURL:", path("url"), **{"as": "connection"})
            client.call("connection", "showWindow:", None)
            client.call("connection", "connect")
            with context.wrap_socket(listener.accept()[0], server_side=True) as connection:
                connection.sendall(b"200 1.3\x1c1.1\x1cEvil\x1cEvil\x1c2020-01-01T00:00:00+00:00\x1c0\x1c0\x04")
                alert = client.sheet()
                connection.settimeout(1.0)
                with self.assertRaises(TimeoutError):
                    connection.recv(1)
                client.press(alert, "Accept New Certificate")
                connection.settimeout(10.0)
                self.assertEqual(b"HELLO\x04", connection.recv(100))
        # The connection has been closed.
        wait_until(lambda: client.get("connection._link") is None)

    def test_connection_lost_during_check(self):
        server = self.start_server()
        client = self.start_client()
        self.expect_other_certificate(client, server.port)
        client.open(server)
        client.sheet()
        server.stop()
        wait_until(lambda: client.get("connection._certificateAlert") is None, message="the alert is still open")

    def test_other_certificate_for_transfer(self):
        server, client = self.start_both(files={"files/empty.txt": ""})
        client.call("connection", "_trustCertificateFingerprint:", "00")
        client.action("connection.chat", "files:")
        client.window("WCFiles")
        wait_until(lambda: client.get("@WCFiles._filesTableView.numberOfRows") == 5)
        for name in ("readme.txt", "empty.txt"):
            download(client, name)
            wait_until(lambda: any("Certificate Mismatch" in client.texts(window) for window in client.windows()),
                       message="no error")
            client.press(client.sheet("WCTransfers"), "OK")
            client.wait_no_sheet()
        self.assertEqual([], [name for name in os.listdir(client.downloads) if not name.endswith(".WiredTransfer")])

    def test_wrong_password(self):
        server = self.start_server()
        client = self.start_client()
        client.open(server, "admin", "wrong")
        wait_until(lambda: any("Login Failed" in client.texts(window) for window in client.windows()), message="no error")
        wait_until(lambda: not client.get("connection.isConnected"))

    def test_reconnect(self):
        server, client = self.start_both(WCAutoReconnect=True)
        server.restart()
        output = "connection.chat._chatOutputTextView"
        self.wait_text(client, output, "Reconnecting to")
        # Instead of the 10 to 30 seconds that the client waits.
        client.call("connection", "autoReconnect")
        self.wait_text(client, output, "Reconnected to")
        wait_until(lambda: client.get("connection.chat._userListTableView.numberOfRows") == 1)
        client.wait_connected()


class AddressTest(ClientTestCase):
    """A name can have several addresses, not all of which the server listens on."""

    def closed_port(self):
        port, lock = harness.reserve_ports()
        self.addCleanup(lock.close)
        return port

    def test_name_with_both_kinds_of_addresses(self):
        """Transfers use the same address as the connection, and a reconnect chooses it again."""
        server = self.start_server({"address": "::1"}, files={"files/first.txt": "1", "files/second.txt": "2"})
        client = self.start_client()
        client.login(server, host="localhost")
        for name, address in (("first.txt", "::1"), ("second.txt", "127.0.0.1")):
            self.assertEqual(address, client.get("connection.socket.address.string"))
            client.call("WCFile", "fileWithListArguments:", ["/" + name, "0", "1", "", ""], **{"as": "file"})
            client.call("connection.transfers", "downloadFile:", path("file"))
            wait_until(lambda: os.path.exists(os.path.join(client.downloads, name)), message="%s from %s" % (name, address))
            if address == "::1":
                server.stop()
                wait_until(lambda: not client.get("connection.isConnected"))
                server.settings["address"] = "127.0.0.1"
                server.write_config()
                server.start()
                client.call("connection", "reconnect")
                client.wait_connected()

    def test_refused_at_all_addresses(self):
        client = self.start_client()
        client.open(types.SimpleNamespace(port=self.closed_port()), host="localhost")
        [message] = [text for text in client.texts(client.sheet()) if "Connection refused" in text]
        for address in ("127.0.0.1", "::1"):
            self.assertIn(address, message)

    def test_wired_2(self):
        """A computer without this server that listens on the port of Wired 2.0."""
        address = harness.link_local_address()      # not the one of the other tests
        with socket.socket(socket.AF_INET6) as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(protocol.own_address(address)[:1] + (4871,) + protocol.own_address(address)[2:])
            listener.listen()
            client = self.start_client()
            client.open(types.SimpleNamespace(port=self.closed_port()), host="[%s]" % address)
            self.assertIn("Incompatible Server", client.texts(client.sheet()))

    def test_give_up(self):
        """The end of an attempt neither waits for an answer nor shows an error."""
        with socket.create_server(("127.0.0.1", 0)) as silent:
            # The lookup of the name takes a few seconds, the first address does not answer at all, and the second one
            # not to the TLS handshake.
            for host, port in (("no-such-computer.local", self.closed_port()), ("127.0.0.2", self.closed_port()), ("127.0.0.1", silent.getsockname()[1])):
                for selector in ("disconnect", "terminate"):
                    with self.subTest(host=host, selector=selector):
                        client = self.start_client()
                        client.open(types.SimpleNamespace(port=port), host=host)
                        time.sleep(0.5)
                        self.assertTrue(client.get("connection.isConnected"))       # or on the way to it
                        client.call("connection", selector)
                        # What the link thread reports if it got an answer just before that.
                        client.call("connection", "connectionDidConnect:", None)
                        wait_until(lambda: not client.get("connection.isConnected"), 3, "the attempt did not end")
                        time.sleep(0.5)
                        self.assertFalse(client.windows(sheet=True))


class ChatTest(ClientTestCase):
    def test_public_chat(self):
        server, client = self.start_both()
        other = self.login(server, nick="Björn")
        wait_until(lambda: client.get("connection.chat._userListTableView.numberOfRows") == 2)
        output = "connection.chat._chatOutputTextView"
        client.type_text("connection.chat._chatInputTextView", "Hallo, 世界")
        self.assertEqual("Hallo, 世界", other.wait_for(300).fields[2])
        self.wait_text(client, output, "Hallo, 世界")
        other.send("SAY", 1, "Grüße zurück")
        self.wait_text(client, output, "Grüße zurück")
        client.type_text("connection.chat._chatInputTextView", "/me waves")
        self.assertEqual("waves", other.wait_for(301).fields[2])

    def test_links(self):
        """Others must not be able to open programs or mount servers with a click."""
        server, client = self.start_both()
        links = {"file:///System/Applications/Calculator.app": None, "smb://127.0.0.1/share": None,
                 "https://127.0.0.1/": "<NSURL>", "wired://127.0.0.1/": "<NSURL>"}
        text = "links " + " and ".join(links) + " end"
        other = self.login(server)
        other.send("SAY", 1, text)
        other.send("POST", text)
        for view in ("connection.chat._chatOutputTextView", "connection.news._newsTextView"):
            self.wait_text(client, view, "end")
            shown = client.get(view + ".string")
            for link, expected in links.items():
                self.assertEqual(expected, client.call(view + ".textStorage", "attribute:atIndex:effectiveRange:", "NSLink",
                                                       shown.index(link), None), link)
            self.assertIsNotNone(client.get(view + ".delegate"))

    def test_icons(self):
        server = self.start_server({"banner": "banner.png"}, files={"banner.png": black_png(200, 32)})
        client = self.start_client()
        client.login(server)
        wait_until(lambda: client.get("connection.server.banner") is not None)
        self.assertEqual([200, 32], numbers(client.call("connection.server.banner", "size")))
        other = self.login(server, nick="Other")
        for size, expected in ((32, 32), (16, 16), (200, 32), (5000, None)):
            other.send("ICON", 0, base64.b64encode(black_png(size, size)).decode())
            other.send("SAY", 1, "size %d" % size)
            self.wait_text(client, "connection.chat._chatOutputTextView", "size %d" % size)
            if expected:
                self.assertEqual([expected] * 2, numbers(client.call("connection.chat._shownUsers.1.icon", "size")))
            else:
                self.assertIsNone(client.get("connection.chat._shownUsers.1.icon"))

    def test_scrollback(self):
        server, client = self.start_both()
        output = "connection.chat._chatOutputTextView"
        client.call("@WCPublicChat", "_printString:", "first " + "x" * 1000000)
        client.call("@WCPublicChat", "_printString:", "second " + "x" * 900000)
        self.assertIn("first", client.get(output + ".string")[:1000])
        client.call("@WCPublicChat", "_printString:", "third " + "x" * 900000)
        client.call("@WCPublicChat", "_printString:", "last")
        text = client.get(output + ".string")
        self.assertNotIn("first", text)
        self.assertTrue(text.startswith("second") or text.startswith("third"))
        self.assertTrue(text.endswith("last"))

    def test_invitations(self):
        """One window for each user and chat, and not more than ten."""
        server, client = self.start_both()
        other = self.login(server, nick="Other")
        uid = client.get("connection.userID")
        chats = []
        for _ in range(12):
            other.send("PRIVCHAT")
            chats.append(other.wait_for(330).fields[0])
        for cid in chats[:1] * 5 + chats:
            other.send("INVITE", uid, cid)
        other.send("SAY", 1, "invited")
        self.wait_text(client, "connection.chat._chatOutputTextView", "invited")
        invites = client.windows("WCPrivateChatInvite")
        self.assertEqual(10, len(invites))
        client.press(invites[0], "decline:")
        wait_until(lambda: len(client.windows("WCPrivateChatInvite")) == 9)
        other.send("INVITE", uid, chats[-1])
        wait_until(lambda: len(client.windows("WCPrivateChatInvite")) == 10)

    def test_private_message(self):
        server, client = self.start_both()
        other = self.login(server, nick="Other")
        other.send("MSG", client.get("connection.userID"), "psst")
        wait_until(lambda: client.get("connection.messages._allMessages.count") == 1)
        client.action("connection.chat", "messages:")
        client.window("WCMessages")
        client.select("connection.messages._conversationsOutlineView", 1)
        client.select("connection.messages._messagesTableView", 0)
        self.wait_text(client, "connection.messages._messageTextView", "psst")
        client.action("connection.messages", "reply:")
        client.call("connection.messages._replyTextView", "setString:", "yes?")
        client.press(client.sheet("WCMessages"), "Send")
        self.assertEqual("yes?", other.wait_for(305).fields[1])

    def test_private_chat(self):
        server, client = self.start_both()
        other = self.login(server, nick="Other")
        other.send("PRIVCHAT")
        cid = other.wait_for(330).fields[0]
        other.send("INVITE", client.get("connection.userID"), cid)
        client.press(client.window("WCPrivateChatInvite"), "join:")
        client.window("WCPrivateChat")
        other.wait_for(302, match=lambda message: message.fields[0] == cid)
        client.type_text("@WCPrivateChat._chatInputTextView", "secret")
        message = other.wait_for(300)
        self.assertEqual((cid, "secret"), (message.fields[0], message.fields[2]))

    def test_private_chat_ends(self):
        """The server forgets private chats, and may use their IDs again."""
        server, client = self.start_both("admin")
        client.call("WCPrivateChat", "privateChatWithConnection:", path("connection"), **{"as": "private"})
        client.call("connection", "sendCommand:", "PRIVCHAT")
        client.window("WCPrivateChat")
        wait_until(lambda: client.get("private.shownUsers.count") == 1)
        client.call("connection", "disconnect")
        self.wait_text(client, "private._chatOutputTextView", "The private chat has ended")
        self.assertFalse(client.get("private._chatInputTextView.isEditable"))
        for chat in ("private", "connection.chat"):
            self.assertEqual(0, client.get(chat + "._userListTableView.numberOfRows"))
        client.call("connection", "reconnect")
        client.wait_connected()
        wait_until(lambda: client.get("connection.accounts._shownAccounts.count") == 2)
        self.assertEqual(0, client.get("private.chatID"))
        self.assertEqual(0, client.get("private.shownUsers.count"))
        client.call("private", "close")
        wait_until(lambda: not client.windows("WCPrivateChat"))
        self.assertTrue(client.get("connection.isConnected"))

    def test_large_chat_id(self):
        """The server uses the whole range of 32 bits."""
        client = self.start_client()
        client.call("NSString", "stringWithString:", "4000000000", **{"as": "id"})
        self.assertEqual(4000000000, client.get("id.unsignedIntValue"))

    def test_save_chat(self):
        """Text saved from a dark window is readable on white."""
        server, client = self.start_both()
        client.appearance("dark")
        client.type_text("connection.chat._chatInputTextView", "remember this")
        self.wait_text(client, "connection.chat._chatOutputTextView", "remember this")
        for chat_format, name in enumerate(("chat.txt", "chat.rtf", "chat.rtfd")):
            file = os.path.join(client.root, name)
            client.call("connection.chat", "_saveChatToPath:format:encoding:", file, chat_format, 4)
            if name.endswith("rtfd"):
                file = os.path.join(file, "TXT.rtf")
            with open(file, "rb") as saved:
                content = saved.read()
            self.assertIn(b"remember this", content)
            self.assertNotIn(b"\\red255\\green255\\blue255;}", content.replace(b"\\red255\\green255\\blue255;\\red", b""))

    def test_save_chat_with_other_characters(self):
        server, client = self.start_both()
        client.type_text("connection.chat._chatInputTextView", "snow \u2603")
        self.wait_text(client, "connection.chat._chatOutputTextView", "snow")
        file = os.path.join(client.root, "chat.txt")
        client.call("connection.chat", "_saveChatToPath:format:encoding:", file, 0, 1)
        with open(file, "rb") as saved:
            self.assertIn(b"snow ?", saved.read())

    def test_disconnected(self):
        """What was typed is kept when it can not be sent."""
        server, client = self.start_both("admin")
        client.action("connection.chat", "news:")
        client.window("WCNews")
        client.action("connection.news", "postNews:")
        sheet = client.sheet("WCNews")
        client.call("connection.news._postTextView", "setString:", "long text")
        client.call("WCAccountEditor", "accountEditorWithConnection:", path("connection"))
        editor = client.window("WCAccountEditor")
        client.call("@WCAccountEditor._nameTextField", "setStringValue:", "new")
        client.call("connection", "disconnect")
        wait_until(lambda: not client.get("connection.isConnected"))
        client.type_text("connection.chat._chatInputTextView", "hello?")
        self.assertIn("Server Disconnected", client.texts(client.sheet("WCPublicChat")))
        client.press(client.sheet("WCPublicChat"), "OK")
        self.assertEqual("hello?", client.get("connection.chat._chatInputTextView.string"))
        client.press(editor, "Add")
        self.assertIn("Server Disconnected", client.texts(client.sheet("WCAccountEditor")))
        client.press(client.sheet("WCAccountEditor"), "OK")
        self.assertEqual("new", client.get("@WCAccountEditor._nameTextField.stringValue"))
        client.press(sheet, "Post")
        wait_until(lambda: any("Server Disconnected" in client.texts(window) for window in client.windows(sheet=True)))
        for window in client.windows(sheet=True):
            if "Server Disconnected" in client.texts(window):
                client.press(window, "OK")
        wait_until(lambda: len(client.windows(sheet=True)) == 1)
        self.assertEqual("long text", client.get("connection.news._postTextView.string"))
        client.call("connection", "reconnect")
        wait_until(lambda: client.get("connection.isLoggedIn"))
        client.press(sheet, "Post")
        self.wait_text(client, "connection.news._newsTextView", "long text")

    def test_selected_user(self):
        """The same user stays selected when others leave."""
        server, client = self.start_both("admin")
        users = "connection.chat._userListTableView"
        others = []
        for name in ("One", "Two", "Three"):
            others.append(self.login(server, nick=name))
            wait_until(lambda: client.get(users + ".numberOfRows") == len(others) + 1)
        client.select(users, 2)
        others[0].close()
        wait_until(lambda: client.get(users + ".numberOfRows") == 3)
        self.assertEqual("Two", client.get("connection.chat.selectedUser.nick"))
        client.action("connection.chat", "kick:")
        self.assertIn('Disconnect Message for "Two":', client.texts(client.sheet("WCPublicChat")))
        others[1].close()
        wait_until(lambda: client.get(users + ".numberOfRows") == 2)
        self.assertEqual(-1, client.get(users + ".selectedRow"))
        client.press(client.sheet("WCPublicChat"), "submitSheet:")
        wait_until(lambda: "Client Not Found" in client.texts(client.sheet("WCPublicChat")))
        client.press(client.sheet("WCPublicChat"), "OK")
        client.wait_no_sheet()
        self.assertEqual(2, client.get(users + ".numberOfRows"))

    def test_reply_after_restart(self):
        """The server gives the IDs to other users after a restart."""
        server, client = self.start_both()
        other = self.login(server, nick="Other")
        other.send("MSG", client.get("connection.userID"), "psst")
        wait_until(lambda: client.get("connection.messages._allMessages.count") == 1)
        client.call("connection.messages._allMessages.0", "retain", **{"as": "message"})
        uid = client.get("message.userID")
        server.restart()
        wait_until(lambda: not client.get("connection.isConnected"))
        others = [self.login(server, nick="Stranger") for _ in range(uid)]
        for window in client.windows(sheet=True):
            client.press(window, "OK")
        client.call("connection", "reconnect")
        wait_until(lambda: client.get("connection.isLoggedIn")
                   and client.get("connection.chat._userListTableView.numberOfRows") == len(others) + 1)
        client.action("connection.chat", "messages:")
        client.window("WCMessages")
        client.select("connection.messages._conversationsOutlineView", 1)
        client.select("connection.messages._messagesTableView", 0)
        client.action("connection.messages", "reply:")
        self.assertIn("Client Not Found", client.texts(client.sheet("WCMessages")))

    def test_reply_after_reconnect(self):
        """Only the same person gets it, not another one with the same nickname."""
        server, client = self.start_both("admin", accounts={"other": {}, "stranger": {}})
        messages = "connection.messages"
        client.action("connection.chat", "messages:")
        client.window("WCMessages")
        other = self.login(server, "other", nick="Other")
        other.send("MSG", client.get("connection.userID"), "psst")
        wait_until(lambda: client.get(messages + "._allMessages.count") == 1)
        client.select(messages + "._conversationsOutlineView", 1)
        client.select(messages + "._messagesTableView", 0)

        def reply():
            client.action(messages, "reply:")
            return client.sheet("WCMessages")

        def wait_users(count):
            wait_until(lambda: client.get("connection.chat._userListTableView.numberOfRows") == count)

        client.press(reply(), "cancelSheet:")
        client.wait_no_sheet()
        # In the same session the nickname can change.
        other.send("NICK", "Renamed")
        wait_until(lambda: client.get("connection.chat._shownUsers.1.nick") == "Renamed")
        client.press(reply(), "cancelSheet:")
        client.wait_no_sheet()
        other.send("NICK", "Other")
        wait_until(lambda: client.get("connection.chat._shownUsers.1.nick") == "Other")
        other.close()
        wait_users(1)
        uid = client.get(messages + "._allMessages.0.userID")
        server.restart()
        wait_until(lambda: not client.get("connection.isConnected"))
        for window in client.windows(sheet=True):
            client.press(window, "OK")
        strangers = [self.login(server, "stranger", nick="Other") for _ in range(uid)]
        client.call("connection", "reconnect")
        wait_until(lambda: client.get("connection.isLoggedIn"))
        wait_users(len(strangers) + 1)
        sheet = reply()
        self.assertIn("Client Not Found", client.texts(sheet))
        client.press(sheet, "OK")
        client.wait_no_sheet()
        # The same person has another ID now.
        other = self.login(server, "other", nick="Other")
        wait_users(len(strangers) + 2)
        sheet = reply()
        client.call(messages + "._replyTextView", "setString:", "yes?")
        client.press(sheet, "Send")
        self.assertEqual("yes?", other.wait_for(305).fields[1])

    def test_news_reloaded_twice(self):
        server, client = self.start_both()
        client.action("connection.chat", "news:")
        client.window("WCNews")
        self.login(server).send("POST", "only once")
        self.wait_text(client, "connection.news._newsTextView", "only once")
        count = client.get("connection.news._posts.count")
        for _ in range(3):
            client.call("connection.news", "reloadNews:", None)
        client.type_text("connection.chat._chatInputTextView", "done")
        self.wait_text(client, "connection.chat._chatOutputTextView", "done")
        self.assertEqual(count, client.get("connection.news._posts.count"))
        self.assertEqual(1, client.get("connection.news._newsTextView.string").count("only once"))

    def test_news(self):
        server, client = self.start_both()
        client.action("connection.chat", "news:")
        client.window("WCNews")
        client.action("connection.news", "postNews:")
        client.sheet("WCNews")
        client.call("connection.news._postTextView", "setString:", "Extra, extra: Ümläut")
        client.press(client.sheet("WCNews"), "Post")
        self.wait_text(client, "connection.news._newsTextView", "Extra, extra: Ümläut")
        wait_until(lambda: "Extra, extra: Ümläut" in server.read("news"))


def file_rows(client):
    return {client.get("@WCFiles.shownFiles.%d.name" % row): row for row in range(client.get("@WCFiles.shownFiles.count"))}


def download(client, name):
    rows = wait_until(lambda: name in file_rows(client) and file_rows(client), message="%s is not listed" % name)
    client.select("@WCFiles._filesTableView", rows[name])
    client.action("@WCFiles", "download:")


class FilesTest(ClientTestCase):
    def open_files(self, client):
        client.action("connection.chat", "files:")
        client.window("WCFiles")

    def wait_transfers(self, client, count=1):
        def finished():
            transfers = "connection.transfers._transfers"
            return (client.get(transfers + ".count") == count
                    and all(client.get("%s.%d.state" % (transfers, i)) == FINISHED for i in range(count)))
        wait_until(finished, 20, "the transfer did not finish")

    def upload(self, client, local, folder):
        client.call("WCFile", "fileWithDirectory:", folder, **{"as": "folder"})
        client.call("connection.transfers", "uploadPath:toFolder:", local, path("folder"))

    def test_listing(self):
        server, client = self.start_both("admin")
        self.open_files(client)
        wait_until(lambda: len(file_rows(client)) == 4)
        self.assertEqual({"readme.txt", "folder", "Uploads", "Drop Box"}, set(file_rows(client)))
        client.select("@WCFiles._filesTableView", file_rows(client)["folder"])
        client.action("@WCFiles", "open:")
        wait_until(lambda: set(file_rows(client)) == {"deep", "inner.txt"})
        client.action("@WCFiles", "back:")
        wait_until(lambda: "readme.txt" in file_rows(client))
        client.action("@WCFiles", "createFolder:")
        sheet = client.sheet("WCFiles")
        client.call("@WCFiles._createFolderTextField", "setStringValue:", "New folder")
        client.press(sheet, "Create")
        wait_until(lambda: "New folder" in file_rows(client))
        self.assertTrue(os.path.isdir(server.file("New folder")))

    def test_download_and_resume(self):
        content = os.urandom(3 * MEGABYTE + 12345)
        server, client = self.start_both(files={"files/large.bin": content})
        # The rest of an interrupted download.
        with open(os.path.join(client.downloads, "large.bin.WiredTransfer"), "wb") as file:
            file.write(content[:MEGABYTE + 7])
        self.open_files(client)
        download(client, "large.bin")
        self.wait_transfers(client)
        with open(os.path.join(client.downloads, "large.bin"), "rb") as file:
            self.assertEqual(hashlib.sha256(content).digest(), hashlib.sha256(file.read()).digest())
        self.assertEqual(["large.bin"], os.listdir(client.downloads))
        self.assert_quarantined(client, "large.bin")
        self.assertLess(server.status()["downloaded"], len(content) - MEGABYTE + 1)

    def test_upload_and_resume(self):
        content = os.urandom(3 * MEGABYTE + 54321)
        server, client = self.start_both("admin", files={"files/Uploads/large.bin.WiredTransfer": content[:MEGABYTE + 9]})
        local = os.path.join(client.root, "large.bin")
        with open(local, "wb") as file:
            file.write(content)
        self.upload(client, local, "/Uploads")
        self.wait_transfers(client)
        wait_until(lambda: os.path.exists(server.file("Uploads", "large.bin")))
        with open(server.file("Uploads", "large.bin"), "rb") as file:
            self.assertEqual(hashlib.sha256(content).digest(), hashlib.sha256(file.read()).digest())
        self.assertLess(server.status()["uploaded"], len(content) - MEGABYTE + 1)

    def test_folders(self):
        server, client = self.start_both("admin")
        self.open_files(client)
        download(client, "folder")
        self.wait_transfers(client)
        for name, content in (("inner.txt", "inner\n"), ("deep/deeper.txt", "deeper\n")):
            with open(os.path.join(client.downloads, "folder", name)) as file:
                self.assertEqual(content, file.read())
        local = os.path.join(client.root, "Mappe")
        os.makedirs(os.path.join(local, "sub"))
        for name in ("a.txt", "sub/b.txt"):
            with open(os.path.join(local, name), "w") as file:
                file.write(name)
        self.upload(client, local, "/Uploads")
        self.wait_transfers(client, 2)
        for name in ("a.txt", "sub/b.txt"):
            # The server renames the file after the client has sent the last byte.
            wait_until(lambda: os.path.exists(server.path("files/Uploads/Mappe/" + name)))
            self.assertEqual(name, server.read("files/Uploads/Mappe/" + name))

    def assert_quarantined(self, client, name):
        subprocess.run(["xattr", "-p", "com.apple.quarantine", os.path.join(client.downloads, name)],
                       check=True, stdout=subprocess.DEVNULL)

    def test_small_partial_file(self):
        """It is too short to be compared with the file of the server."""
        server, client = self.start_both(files={"files/data.bin": b"new" * 10000})
        with open(os.path.join(client.downloads, "data.bin.WiredTransfer"), "wb") as file:
            file.write(b"old" * 1000)
        self.open_files(client)
        download(client, "data.bin")
        self.wait_transfers(client)
        with open(os.path.join(client.downloads, "data.bin"), "rb") as file:
            self.assertEqual(b"new" * 10000, file.read())

    def test_folder_listed_during_download(self):
        """The end of another listing is not the end of the download's."""
        server, client = self.start_both(files={"files/folder/deep/more/last.txt": "last\n"})
        client.call("WCFile", "fileWithListArguments:", ["/folder", "1", "1", "", ""], **{"as": "file"})
        client.call("connection", "sendCommand:withArgument:", "LIST", "/folder")
        client.call("connection.transfers", "downloadFile:", path("file"))
        client.call("connection", "sendCommand:withArgument:", "LIST", "/folder")
        self.wait_transfers(client)
        self.assertTrue(os.path.exists(os.path.join(client.downloads, "folder", "deep", "more", "last.txt")))
        self.assert_quarantined(client, "folder")
        self.assert_quarantined(client, "folder/deep/more/last.txt")

    def drag(self, client, *names):
        rows = wait_until(lambda: set(names) <= set(file_rows(client)) and file_rows(client))
        client.drag("@WCFiles._filesTableView", *(rows[name] for name in names))

    def test_drag_to_folder(self):
        content = os.urandom(MEGABYTE)
        server, client = self.start_both(files={"files/large.bin": content})
        folder = os.path.join(client.root, "Finder")
        os.mkdir(folder)
        self.open_files(client)
        self.drag(client, "readme.txt", "large.bin", "folder")
        types = client.get("drag.fileTypes")
        self.assertEqual(["public.plain-text", "public.folder"], [types[0], types[2]])
        client.call("drag", "dropInFolder:", folder)
        wait_until(lambda: client.get("drag.names.count") + client.get("drag.errors.count") == 3)
        self.assertEqual([], client.get("drag.errors"))
        self.assertEqual({"readme.txt", "large.bin", "folder"}, set(client.get("drag.names")))
        self.assertEqual({"readme.txt", "large.bin", "folder"}, set(os.listdir(folder)))
        with open(os.path.join(folder, "large.bin"), "rb") as file:
            self.assertEqual(content, file.read())
        with open(os.path.join(folder, "folder", "deep", "deeper.txt")) as file:
            self.assertEqual("deeper\n", file.read())
        self.assertEqual([], os.listdir(client.downloads))
        self.assertIn("less than a second", client.get("connection.transfers._transfers.0.status"))

    def test_drag_to_new_name(self):
        """The receiver chooses the name, for example if the file exists."""
        server, client = self.start_both()
        folder = os.path.join(client.root, "Finder")
        os.mkdir(folder)
        client.call("WCFile", "fileWithListArguments:", ["/folder", "1", "2", "", ""], **{"as": "file"})
        client.call("connection.transfers", "downloadFile:toPath:completionHandler:",
                    path("file"), os.path.join(folder, "folder 2"), None)
        self.wait_transfers(client)
        self.assertEqual(["folder 2"], os.listdir(folder))
        with open(os.path.join(folder, "folder 2", "deep", "deeper.txt")) as file:
            self.assertEqual("deeper\n", file.read())

    def test_drag_stopped(self):
        server = self.start_server(files={"files/large.bin": bytes(20 * MEGABYTE)},
                                   slow={"download": 1, "download_speed": 1000000})
        client = self.start_client()
        client.login(server, "slow")
        folder = os.path.join(client.root, "Finder")
        os.mkdir(folder)
        self.open_files(client)
        self.drag(client, "large.bin")
        client.call("drag", "dropInFolder:", folder)
        wait_until(lambda: client.get("connection.transfers._transfers.count") == 1
                   and client.get("connection.transfers._transfers.0.transferred") > 0)
        self.assertEqual(0, client.get("drag.names.count") + client.get("drag.errors.count"))
        client.select("connection.transfers._transfersTableView", 0)
        client.action("connection.transfers", "stop:")
        wait_until(lambda: client.get("drag.errors.count") == 1)
        self.assertEqual([], client.get("drag.names"))

    def test_drag_within_the_server(self):
        server, client = self.start_both("admin", files={"files/one.txt": "1", "files/two.txt": "2"})
        self.open_files(client)
        self.drag(client, "one.txt", "two.txt")
        table = path("@WCFiles._filesTableView")
        self.assertTrue(client.call("@WCFiles", "tableView:acceptDrop:row:dropOperation:",
                                    table, path("drag"), file_rows(client)["folder"], 0))
        wait_until(lambda: os.path.exists(server.file("folder", "one.txt")) and os.path.exists(server.file("folder", "two.txt")))
        wait_until(lambda: not {"one.txt", "two.txt"} & set(file_rows(client)))


    def write(self, client, name, content):
        local = os.path.join(client.root, name)
        with open(local, "w") as file:
            file.write(content)
        return local

    def test_upload_of_existing_file(self):
        """The server refuses it; the next transfer must not wait for it."""
        server, client = self.start_both("admin", files={"files/Uploads/exists.txt": "old\n"})
        for name in ("exists.txt", "other.txt"):
            self.upload(client, self.write(client, name, "new"), "/Uploads")
        self.assertIn("File or Folder Exists", client.texts(client.sheet("WCTransfers")))
        wait_until(lambda: os.path.exists(server.file("Uploads", "other.txt")))
        transfers = "connection.transfers._transfers"
        wait_until(lambda: [client.get("%s.%d.state" % (transfers, i)) for i in range(2)] == [STOPPED, FINISHED])

    def test_reconnect_with_queue(self):
        server = self.start_server(files={"files/big%d.bin" % i: os.urandom(MEGABYTE) for i in range(3)},
                                   slow={"download": 1, "download_speed": 1000000})
        client = self.start_client(WCAutoReconnect=True)
        client.login(server, "slow")
        self.open_files(client)
        for i in range(3):
            download(client, "big%d.bin" % i)
        transfers = "connection.transfers._transfers"
        wait_until(lambda: client.get(transfers + ".count") == 3 and client.get(transfers + ".0.transferred") > 0)
        server.restart()
        wait_until(lambda: not client.get("connection.isConnected"))
        client.call("connection", "autoReconnect")
        self.wait_transfers(client, 3)
        for i in range(3):
            with open(os.path.join(client.downloads, "big%d.bin" % i), "rb") as file, open(server.file("big%d.bin" % i), "rb") as other:
                self.assertEqual(other.read(), file.read())

    def test_names_that_differ_in_case(self):
        # The first download is still running when the second one starts.
        server = self.start_server(files={"files/folder/a.txt": bytes(MEGABYTE), "files/A.txt": bytes(MEGABYTE)},
                                   slow={"download": 1, "download_speed": 100000})
        client = self.start_client()
        client.login(server, "slow")
        for name in ("/folder/a.txt", "/A.txt"):
            client.call("WCFile", "fileWithListArguments:", [name, "0", str(MEGABYTE), "", ""], **{"as": "file"})
            client.call("connection.transfers", "downloadFile:", path("file"), later=True)
        wait_until(lambda: any("Transfer Exists" in client.texts(window) for window in client.windows(sheet=True)))
        self.assertEqual(1, client.get("connection.transfers._transfers.count"))

    def test_same_name_on_two_servers(self):
        """Both would write to the same partial file."""
        client = self.start_client(WCPreventMultipleConnections=False)
        files = {"files/same.bin": bytes(MEGABYTE), "files/folder/sub/data.bin": bytes(MEGABYTE)}
        for variable in ("connection", "other"):
            server = self.start_server(files=files, slow={"download": 1, "download_speed": 100000})
            client.login(server, "slow", variable=variable)

        def download_to(variable, remote, local, folder=False):
            client.call("WCFile", "fileWithListArguments:", [remote, str(int(folder)), str(MEGABYTE), "", ""], **{"as": "file"})
            client.call(variable + ".transfers", "downloadFile:toPath:completionHandler:",
                        path("file"), os.path.join(client.downloads, local), None, later=True)

        def refused():
            sheet = client.sheet("WCTransfers")
            self.assertIn("Transfer Exists", client.texts(sheet))
            client.press(sheet, "OK")
            client.wait_no_sheet()

        transfers = {variable: variable + ".transfers._transfers" for variable in ("connection", "other")}
        download_to("connection", "/same.bin", "same.bin")
        wait_until(lambda: client.get(transfers["connection"] + ".count") == 1)
        download_to("other", "/same.bin", "SAME.bin")
        refused()
        self.assertEqual(0, client.get(transfers["other"] + ".count"))

        # A file in the folder of another download.
        download_to("other", "/folder", "folder", True)
        wait_until(lambda: client.get(transfers["other"] + ".count") == 1 and client.get(transfers["other"] + ".0._paths.count") > 0)
        download_to("connection", "/same.bin", "folder/sub/data.bin")
        refused()
        client.select("connection.transfers._transfersTableView", 0)
        client.action("connection.transfers", "remove:")
        wait_until(lambda: client.get(transfers["connection"] + ".count") == 0)
        download_to("connection", "/same.bin", "folder/sub/data.bin")
        refused()
        self.assertEqual(0, client.get(transfers["connection"] + ".count"))
        client.select("other.transfers._transfersTableView", 0)
        client.action("other.transfers", "remove:")
        wait_until(lambda: client.get(transfers["other"] + ".count") == 0)

        # The file is there first, and the folder is listed later.
        download_to("connection", "/same.bin", "folder/sub/data.bin")
        wait_until(lambda: client.get(transfers["connection"] + ".count") == 1)
        download_to("other", "/folder", "folder", True)
        refused()
        self.assertEqual(STOPPED, client.get(transfers["other"] + ".0.state"))
        self.assertEqual(0, client.get(transfers["other"] + ".0._paths.count"))

    def test_paths_on_the_volume(self):
        client = self.start_client()
        name = os.path.join(client.root, "a.txt")
        with open(name, "w"):
            pass
        same = os.path.exists(os.path.join(client.root, "A.txt"))
        client.call("NSString", "stringWithString:", name, **{"as": "name"})
        for other, expected in (("a.txt", True), ("A.txt", same), ("b.txt", False), ("missing/a.txt", False)):
            self.assertEqual(expected, bool(client.call("name", "isEqualToPath:", os.path.join(client.root, other))), other)

    def test_failed_rename(self):
        """The file on the disk is kept, and the transfer does not look finished."""
        server = self.start_server(files={"files/big.bin": bytes(MEGABYTE)}, slow={"download": 1, "download_speed": 1000000})
        client = self.start_client()
        client.login(server, "slow")
        self.open_files(client)
        download(client, "big.bin")
        transfer = "connection.transfers._transfers.0"
        wait_until(lambda: client.get("connection.transfers._transfers.count") and client.get(transfer + ".transferred") > 0)
        local = os.path.join(client.downloads, "big.bin")
        with open(local, "w") as file:
            file.write("other")
        self.assertIn("File Exists", client.texts(client.sheet("WCTransfers")))
        self.assertEqual(STOPPED, client.get(transfer + ".state"))
        with open(local) as file:
            self.assertEqual("other", file.read())
        self.assertEqual(MEGABYTE, os.path.getsize(local + ".WiredTransfer"))

    def test_info_of_several_files_when_disconnected(self):
        server, client = self.start_both("admin", files={"files/one.txt": "1", "files/two.txt": "2"})
        self.open_files(client)
        for names in (("one.txt", "two.txt"), ("one.txt", "folder")):
            rows = wait_until(lambda: set(names) <= set(file_rows(client)) and file_rows(client))
            client.select("@WCFiles._filesTableView", *(rows[name] for name in names))
            client.action("@WCFiles", "getInfo:")
        wait_until(lambda: len(client.windows("WCFileInfo")) == 2)
        client.call("connection", "disconnect")
        self.wait_text(client, "connection.chat._chatOutputTextView", "Lost connection")
        for _ in range(2):
            client.call("@WCFileInfo", "close")

    def confirm_existing_name(self, client):
        def alerts():
            return [window for window in client.windows() if "File or Folder Exists" in client.texts(window)]
        client.press(wait_until(alerts)[0], "OK")
        wait_until(lambda: not alerts())

    def test_new_folder_with_existing_name(self):
        server, client = self.start_both("admin")
        self.open_files(client)
        wait_until(lambda: "folder" in file_rows(client))
        # Only the case differs, which the volume ignores.
        for name, exists in (("Folder", True), ("New folder", False)):
            client.action("@WCFiles", "createFolder:")
            sheet = client.sheet("WCFiles")
            client.call("@WCFiles._createFolderTextField", "setStringValue:", name)
            client.call("@WCFiles._createFolderPopUpButton", "selectItemWithTag:", DROPBOX)
            client.press(sheet, "Create")
            if exists:
                self.confirm_existing_name(client)
        # The type of the new folder is the last thing that the server is told.
        wait_until(lambda: os.path.exists(server.file("New folder", ".wired", "type")))
        self.assertFalse(os.path.exists(server.file("folder", ".wired")))

    def test_rename_to_existing_name_with_comment(self):
        server, client = self.start_both("admin", files={"files/other.txt": "other\n"})
        client.call("connection", "sendCommand:withArgument:withArgument:", "COMMENT", "/other.txt", "precious")
        comments = server.file(".wired", "comments")
        wait_until(lambda: os.path.exists(comments) and "precious" in server.read(comments))
        self.open_files(client)
        for name in ("other.txt", "new.txt"):
            rows = wait_until(lambda: "readme.txt" in file_rows(client) and file_rows(client))
            client.select("@WCFiles._filesTableView", rows["readme.txt"])
            client.action("@WCFiles", "getInfo:")
            client.window("WCFileInfo")
            wait_until(lambda: client.get("@WCFileInfo._fileTextField.stringValue") == "readme.txt")
            client.call("@WCFileInfo._fileTextField", "setStringValue:", name)
            client.call("@WCFileInfo._commentTextField", "setStringValue:", "comment for " + name)
            client.call("@WCFileInfo", "close")
            wait_until(lambda: "comment for " + name in server.read(comments))
            self.assertIn("precious", server.read(comments))
            if name == "other.txt":
                self.confirm_existing_name(client)
        # The comment moves with the file.
        wait_until(lambda: "readme.txt" not in server.read(comments))
        self.assertIn("comment for new.txt", server.read(comments))
        self.assertTrue(os.path.exists(server.file("new.txt")))

    def test_delete_with_changed_selection(self):
        server, client = self.start_both("admin", files={"files/Uploads/keep.txt": "keep\n"})
        client.call("WCFile", "fileWithPath:type:", "/Uploads", 2, **{"as": "uploads"})
        client.call("WCFiles", "filesWithConnection:path:", path("connection"), path("uploads"), **{"as": "files"})
        wait_until(lambda: client.get("files.shownFiles.count") == 1)
        client.select("files._filesTableView", 0)
        client.action("files", "deleteFiles:")
        sheet = client.sheet("WCFiles")
        self.upload(client, self.write(client, "zz-new.txt", "new\n"), "/Uploads")
        wait_until(lambda: client.get("files.shownFiles.count") == 2)
        client.select("files._filesTableView", {"keep.txt": 1, "zz-new.txt": 0}[client.get("files.shownFiles.0.name")])
        client.press(sheet, "Delete")
        wait_until(lambda: not os.path.exists(server.file("Uploads", "keep.txt")))
        self.assertTrue(os.path.exists(server.file("Uploads", "zz-new.txt")))

    def test_drag_between_servers(self):
        """The path means another file there."""
        server = self.start_server(files={"files/one.txt": "A\n"})
        other = self.start_server(files={"files/one.txt": "B\n"})
        client = self.start_client(WCPreventMultipleConnections=False)
        client.login(server, "admin")
        client.login(other, "admin", variable="other")
        client.call("WCFile", "fileWithRootDirectory", **{"as": "root"})

        def rows(variable):
            return {client.get("%s.shownFiles.%d.name" % (variable, row)): row
                    for row in range(client.get(variable + ".shownFiles.count"))}

        for connection, variable in (("connection", "source"), ("other", "target")):
            client.call("WCFiles", "filesWithConnection:path:", path(connection), path("root"), **{"as": variable})
            wait_until(lambda: {"one.txt", "folder"} <= set(rows(variable)))
        client.drag("source._filesTableView", rows("source")["one.txt"])
        for variable, allowed in (("target", False), ("source", True)):
            arguments = (path(variable + "._filesTableView"), path("drag"), rows(variable)["folder"], 0)
            self.assertEqual(allowed, bool(client.call(
                variable, "tableView:validateDrop:proposedRow:proposedDropOperation:", *arguments)))
            self.assertEqual(allowed, client.call(variable, "tableView:acceptDrop:row:dropOperation:", *arguments))
        wait_until(lambda: os.path.exists(server.file("folder", "one.txt")))
        self.assertTrue(os.path.exists(other.file("one.txt")))

    def test_search_twice(self):
        """Only the results of the last search are shown."""
        server, client = self.start_both(files={"files/first.txt": "1", "files/second.txt": "2"})
        client.action("connection.chat", "search:")
        client.window("WCSearch")
        search = "connection.search"
        for words in ("first", "first", "second"):
            client.call(search + "._searchTextField", "setStringValue:", words)
            client.call(search, "search:", None)
        client.type_text("connection.chat._chatInputTextView", "done")
        self.wait_text(client, "connection.chat._chatOutputTextView", "done")
        self.assertEqual(["second.txt"], [client.get("%s._files.%d.name" % (search, i))
                                          for i in range(client.get(search + "._files.count"))])


class PreferencesTest(ClientTestCase):
    PREFERENCES = "WCPreferences.preferences"

    def open_preferences(self, client):
        client.action(self.PREFERENCES, "showWindow:")
        client.window("WCPreferences")

    def test_bookmark_saved_while_edited(self):
        client = self.start_client(WCBookmarks=[], WCTrackerBookmarks=[])
        self.open_preferences(client)
        for kind, field in (("Bookmark", "bookmarks"), ("TrackerBookmark", "trackerBookmarks")):
            client.call(self.PREFERENCES, "add%s:" % kind, None)
            client.call("%s._%sAddressTextField" % (self.PREFERENCES, field), "setStringValue:", "127.0.0.1:1234")
        client.call("NSNotificationCenter.defaultCenter", "postNotificationName:object:",
                    "NSApplicationWillTerminateNotification", None)
        for key, name in (("WCBookmarks", "Address"), ("WCTrackerBookmarks", "Address")):
            client.call("WCSettings.settings", "objectForKey:", key, **{"as": "list"})
            self.assertEqual("127.0.0.1:1234", client.call("list.0", "objectForKey:", name))

    def test_ignores(self):
        def ignore(nick):
            return {"Nick": nick, "Login": "", "Address": ""}
        client = self.start_client(WCIgnores=[ignore("One"), ignore("Two"), ignore("Three")])
        self.open_preferences(client)
        table = self.PREFERENCES + "._ignoresTableView"

        def nicks():
            client.call("WCSettings.settings", "objectForKey:", "WCIgnores", **{"as": "list"})
            return [client.call("list.%d" % i, "objectForKey:", "Nick") for i in range(client.get("list.count"))]

        client.select(table, 1)
        client.action(self.PREFERENCES, "deleteIgnore:")
        sheet = client.sheet("WCPreferences")
        # Unignore in a chat.
        client.call("WCSettings.settings", "removeIgnoreAtIndex:", 0)
        client.call("NSNotificationCenter.defaultCenter", "postNotificationName:object:", "WCIgnoresDidChange", None)
        self.assertEqual(2, client.get(table + ".numberOfRows"))
        client.press(sheet, "Delete")
        client.wait_no_sheet()
        self.assertEqual(["Three"], nicks())
        self.assertEqual(1, client.get(table + ".numberOfRows"))


class NameTest(ClientTestCase):
    """The client was called Wired Client until 1.4.1."""

    def test_name(self):
        server = self.start_server()
        admin = self.login(server, "admin", "secret")
        for language in driver.LANGUAGES:
            with self.subTest(language=language):
                client = self.start_client(language)
                menu = "app.mainMenu.itemArray.0.submenu"
                titles = [client.get("app.mainMenu.itemArray.0.title")] + [
                    client.get("%s.itemArray.%d.title" % (menu, i)) for i in range(client.get(menu + ".itemArray.count"))]
                info = client.get("NSBundle.mainBundle.localizedInfoDictionary")
                titles += [info["CFBundleName"], info["NSLocalNetworkUsageDescription"]]
                self.assertEqual(6, sum("Wired Classic" in title for title in titles), titles)
                self.assertFalse([title for title in titles if "Wired Client" in title])
                client.login(server)
                version = admin.info(client.get("connection.userID"))["version"]
                self.assertRegex(version, r"^Wired Classic/%s \(macOS; [\d.]+; \w+\) \(" % re.escape(harness.VERSION))

    def test_data_of_wired_client(self):
        """What 1.4.1 has saved is found: the names here are those that it used."""
        server = self.start_server()
        bookmark = {"Name": "Old server", "Address": "127.0.0.1:%d" % server.port, "Login": "guest", "Nick": "Old nick",
                    "Status": "", "Identifier": "0A1B", "AutoJoin": True, "AutoReconnect": False}
        client = self.start_client(
            home_files={"Library/Application Support/Wired Client/Stats.plist": plistlib.dumps({"Downloaded": 123456})},
            WCBookmarks=[bookmark],
            WCCertificateFingerprints={bookmark["Address"]: certificate_fingerprint(harness.CERTIFICATE)})
        self.assertEqual(123456, client.call("WCStats.stats", "unsignedLongLongForKey:", "Downloaded"))
        for port, attributes in ((2000, {}), (3000, {"port": 3000})):
            client.call("WIURL", "URLWithString:", "wired://user@example.com:%d/0A1B" % port, **{"as": "url"})
            self.assertEqual({"class": "inet", "srvr": "example.com", "acct": "user", "path": "/0A1B", **attributes},
                             client.call("WCKeychain.keychain", "_queryForURL:", path("url")))
        admin = self.login(server, "admin", "secret")
        wait_until(lambda: "Old nick" in [user["nick"] for user in admin.users().values()])
        self.assertFalse(client.windows(sheet=True))

        with open(os.path.join(os.environ["CLIENT_APP"], "Contents", "Info.plist"), "rb") as file:
            info = plistlib.load(file)
        self.assertEqual("com.zanka.WiredClient", info["CFBundleIdentifier"])      # of the preferences and permissions
        self.assertEqual([["WiredTransfer"]], [kind["CFBundleTypeExtensions"] for kind in info["CFBundleDocumentTypes"]])
        self.assertEqual([["wired"], ["wiredtracker"]], [kind["CFBundleURLSchemes"] for kind in info["CFBundleURLTypes"]])

    def test_statistics_on_a_new_mac(self):
        """The folder of the statistics does not exist yet."""
        client = self.start_client()
        client.call("WCStats.stats", "addUnsignedLongLong:forKey:", 5, "Downloaded")
        client.call("WCStats.stats", "_save")
        with open(os.path.join(client.root, "home", "Library", "Application Support", "Wired Client", "Stats.plist"), "rb") as file:
            self.assertEqual(5, plistlib.load(file)["Downloaded"])


class PreviewTest(ClientTestCase):
    def preview(self, name, content):
        server, client = self.start_both(files={"files/" + name: content})
        client.call("WCFile", "fileWithListArguments:", ["/" + name, "0", str(len(content)), "", ""], **{"as": "file"})
        client.call("connection.transfers", "previewFile:", path("file"))
        client.window("WCPreview")
        return client

    def test_temporary_folder(self):
        """A file of the same name in the shared temporary folder is not touched."""
        name = "wired-test-%d.txt" % os.getpid()
        client = self.start_client()
        existing = os.path.join(client.call("NSFileManager.defaultManager.temporaryDirectory", "path"), name)
        with open(existing, "w") as file:
            file.write("mine")
        self.addCleanup(os.remove, existing)
        server = self.start_server(files={"files/" + name: "text"})
        client.login(server)
        client.call("WCFile", "fileWithListArguments:", ["/" + name, "0", "4", "", ""], **{"as": "file"})
        client.call("connection.transfers", "previewFile:", path("file"))
        client.window("WCPreview")
        local = client.get("@WCPreview._path")
        self.assertEqual(name, os.path.basename(local))
        self.assertNotEqual(os.path.realpath(existing), os.path.realpath(local))
        self.assertTrue(os.path.exists(local))
        client.call("@WCPreview", "close")
        wait_until(lambda: not os.path.exists(os.path.dirname(local)))
        with open(existing) as file:
            self.assertEqual("mine", file.read())

    def test_html(self):
        """A web view would run scripts of the server that can read local files."""
        html = "<html><body><script>document.body.innerText = 'ran'</script></body></html>"
        client = self.preview("page.HTML", html)
        self.assertEqual(html, client.get("@WCPreview._textView.string"))

    def test_links(self):
        client = self.preview("page.rtf", r"{\rtf1 text}")
        view = path("@WCPreview._textView")
        for link, refused in (("file:///System/Applications/Calculator.app", True), ("smb://127.0.0.1/share", True),
                              ("x-apple.systempreferences:", True), ("nothing", True),
                              ("https://127.0.0.1/", False), ("WIRED://127.0.0.1/", False)):
            self.assertEqual(refused, client.call("@WCPreview", "textView:clickedOnLink:atIndex:", view, link, 0), link)


class HostileServer(fakeserver.FakeServer):
    """Announces files of 1000 bytes, but sends more, or starts beyond the end."""

    def __init__(self, offset=None):
        super().__init__({"/file.bin": b"x" * 5 * MEGABYTE})
        self.offset = offset
        self.transfers_allowed = threading.Event()
        self.transfers_allowed.set()

    def _serve(self, raw, handler):
        if handler == self._transfer:
            self.transfers_allowed.wait(30)
        super()._serve(raw, handler)

    def _commands(self, connection):
        for command, arguments, rest in super()._commands(connection):
            if command == "WHO":
                self._reply(connection, 310, 1, 7, 0, 0, 0, "Tester", "guest", "127.0.0.1", "localhost", "", "")
                self._reply(connection, 311, 1)
            elif command == "SAY" and "errors" in arguments[1]:
                for _ in range(20):
                    self._reply(connection, 500, "Internal Server Error")
                self._reply(connection, 300, 1, 7, "sent")
            elif command == "STAT":
                date = "2020-01-01T00:00:00+00:00"
                checksum = hashlib.sha1(b"y" * MEGABYTE).hexdigest()
                self._reply(connection, 402, arguments[0], 0, 1000, date, date, checksum, "")
            elif command == "LISTRECURSIVE":
                date = "2020-01-01T00:00:00+00:00"
                for name in ("../../up.bin", "../up.bin", "link/linked.bin", "./dot.bin", "a\u202ebin.exe", "good/file.bin"):
                    self._reply(connection, 410, arguments[0] + "/" + name, 0, 1000, date, date)
                self._reply(connection, 411, arguments[0], 0)
            yield command, arguments, rest

    def _ready(self, connection, path, offset, transfer):
        super()._ready(connection, path, offset if self.offset is None else self.offset, transfer)


class SlowThreadServer(HostileServer):
    """Loses the control connection, but keeps the first transfer open until it is released."""

    def __init__(self):
        super().__init__()
        self.release = threading.Event()
        self.controls = []

    def _control(self, connection):
        self.controls.append(connection)
        super()._control(connection)

    def _transfer(self, connection):
        if not self.release.is_set():
            next(self._commands(connection))
            connection.sendall(b"x" * 100)
            self.release.wait(30)
        else:
            super()._transfer(connection)


class HostileServerTest(ClientTestCase):
    def reconnect_during_transfer(self):
        server = SlowThreadServer()
        self.addCleanup(server.release.set)
        client = self.download(server)
        transfer = "connection.transfers._transfers.0"
        wait_until(lambda: client.get(transfer + ".transferred") == 100)
        server.controls[0].shutdown(socket.SHUT_RDWR)
        wait_until(lambda: not client.get("connection.isConnected"))
        for window in client.windows(sheet=True):
            client.press(window, "OK")
        client.call("connection", "reconnect")
        wait_until(lambda: client.get("connection.isLoggedIn"))
        self.assertTrue(client.get(transfer + ".isThreadRunning"))
        return server, client, transfer

    def test_reconnect_before_the_thread_ends(self):
        server, client, transfer = self.reconnect_during_transfer()
        server.release.set()
        wait_until(lambda: client.get(transfer + ".state") == FINISHED)
        self.assertEqual(1000, os.path.getsize(os.path.join(client.downloads, "file.bin")))

    def test_stop_before_the_thread_ends(self):
        for action in ("stop:", "remove:"):
            with self.subTest(action=action):
                server, client, transfer = self.reconnect_during_transfer()
                client.select("connection.transfers._transfersTableView", 0)
                client.action("connection.transfers", action)
                server.release.set()
                if action == "stop:":
                    wait_until(lambda: not client.get(transfer + ".isThreadRunning"))
                    time.sleep(1.0)
                    self.assertEqual(STOPPED, client.get(transfer + ".state"))
                else:
                    wait_until(lambda: client.get("connection.transfers._transfers.count") == 0)
                self.assertEqual(1, len(server.transfers), "requested again")
                self.assertFalse(os.path.exists(os.path.join(client.downloads, "file.bin")))

    def download(self, server, client=None):
        self.addCleanup(server.close)
        client = client or self.start_client()
        client.login(server)
        client.call("WCFile", "fileWithPath:", "/file.bin", **{"as": "file"})
        client.call("connection.transfers", "downloadFile:", path("file"))
        return client

    def test_more_data_than_announced(self):
        client = self.download(HostileServer())
        wait_until(lambda: client.get("connection.transfers._transfers.0.state") == FINISHED)
        self.assertEqual(1000, os.path.getsize(os.path.join(client.downloads, "file.bin")))

    def test_unsafe_paths(self):
        """Files stay below the folder, links are not followed and names cannot fake an extension."""
        server = HostileServer()
        self.addCleanup(server.close)
        client = self.start_client()
        client.login(server)
        outside = os.path.join(client.root, "outside")
        os.makedirs(outside)
        os.makedirs(os.path.join(client.downloads, "folder"))
        os.symlink(outside, os.path.join(client.downloads, "folder", "link"))
        os.symlink(outside, os.path.join(client.downloads, "linked"))
        client.call("WCFile", "fileWithListArguments:", ["/folder", "1", "1", "", ""], **{"as": "file"})
        client.call("connection.transfers", "downloadFile:", path("file"))
        transfer = "connection.transfers._transfers.0"
        wait_until(lambda: client.get(transfer + "._paths.count") == 2)
        paths = [client.get("%s._paths.%d" % (transfer, index)) for index in range(2)]
        folder = os.path.realpath(os.path.join(client.downloads, "folder"))
        self.assertEqual(["a\ufffdbin.exe.WiredTransfer", "good/file.bin.WiredTransfer"],
                         [os.path.relpath(os.path.realpath(name), folder) for name in paths])
        # The server lists files that it does not have.
        self.assertIn("File or Folder Not Found", client.texts(client.sheet("WCTransfers")))
        client.press(client.sheet("WCTransfers"), "OK")
        client.wait_no_sheet()
        self.assertEqual(STOPPED, client.get(transfer + ".state"))
        for name in ("/linked", "/..", "/."):
            client.call("WCFile", "fileWithListArguments:", [name, "1", "1", "", ""], **{"as": "file"})
            client.call("connection.transfers", "downloadFile:", path("file"))
            self.assertIn("Create Failed", client.texts(client.sheet("WCTransfers")))
            client.press(client.sheet("WCTransfers"), "OK")
            client.wait_no_sheet()
        client.call("WCFile", "fileWithListArguments:", ["/a\u202ebin.exe", "0", "1", "", ""], **{"as": "file"})
        self.assertEqual("a\ufffdbin.exe", client.get("file.name"))
        client.call("WCFile", "fileWithPath:", "/\u061c\u200e\u200f\u2060\u2064 \U0001f468\u200d\U0001f469", **{"as": "marks"})
        self.assertEqual("\ufffd" * 5 + " \U0001f468\u200d\U0001f469", client.get("marks.name"))
        for name in ("linked", ".."):
            client.call("connection.transfers", "downloadFile:toPath:completionHandler:",
                        path("file"), client.downloads + "/" + name, None)
            self.assertIn("Create Failed", client.texts(client.sheet("WCTransfers")))
            client.press(client.sheet("WCTransfers"), "OK")
            client.wait_no_sheet()
        self.assertIsNone(client.call("WCTransfers", "_localPathForRemotePath:inFolder:destination:",
                                      "/a/bc/x", "/a/b", client.downloads))
        self.assertEqual([], os.listdir(outside))

    def test_offset_before_the_local_end(self):
        server = HostileServer(100)
        self.addCleanup(server.close)
        client = self.start_client()
        with open(os.path.join(client.downloads, "file.bin.WiredTransfer"), "wb") as file:
            file.write(b"y" * MEGABYTE)
        self.download(server, client)
        wait_until(lambda: client.get("connection.transfers._transfers.0.state") == FINISHED)
        with open(os.path.join(client.downloads, "file.bin"), "rb") as file:
            self.assertEqual(b"y" * 100 + b"x" * 900, file.read())

    def test_remove_while_connecting(self):
        server = HostileServer()
        server.transfers_allowed.clear()
        self.addCleanup(server.transfers_allowed.set)
        client = self.download(server)
        wait_until(lambda: client.get("connection.transfers._transfers.0.isThreadRunning"))
        client.select("connection.transfers._transfersTableView", 0)
        client.action("connection.transfers", "remove:")
        server.transfers_allowed.set()
        wait_until(lambda: client.get("connection.transfers._transfers.count") == 0)
        self.assertFalse(os.path.exists(os.path.join(client.downloads, "file.bin")))

    def test_many_errors(self):
        """They are shown one at a time."""
        server = HostileServer()
        self.addCleanup(server.close)
        client = self.start_client()
        client.login(server)
        client.type_text("connection.chat._chatInputTextView", "errors")
        self.wait_text(client, "connection.chat._chatOutputTextView", "sent")
        alerts = [window for window in client.windows() if "Server Error" in client.texts(window)]
        self.assertEqual(1, len(alerts))
        client.press(alerts[0], "OK")
        wait_until(lambda: not any("Server Error" in client.texts(window) for window in client.windows()))

    def test_offset_beyond_the_file(self):
        for offset in (1000, 1 << 50):
            with self.subTest(offset=offset):
                client = self.download(HostileServer(offset))
                self.assertIn("Transfer Failed", client.texts(client.sheet("WCTransfers")))
                self.assertFalse(os.path.exists(os.path.join(client.downloads, "file.bin")))


class AccountsTest(ClientTestCase):
    def test_accounts(self):
        server, client = self.start_both("admin")
        accounts = "connection.accounts"

        def rows():
            return {client.get("%s._shownAccounts.%d.name" % (accounts, row)): row
                    for row in range(client.get(accounts + "._shownAccounts.count"))}

        def user(name):
            return {line.split(":")[0]: line.split(":") for line in server.read("users").splitlines()}.get(name)

        client.action("connection.chat", "accounts:")
        client.window("WCAccounts")
        wait_until(lambda: set(rows()) == {"admin", "guest"})
        client.action(accounts, "add:")
        editor = client.window("WCAccountEditor")
        client.call("@WCAccountEditor._nameTextField", "setStringValue:", "neu")
        client.call("@WCAccountEditor._passwordTextField", "setStringValue:", "geheim")
        client.press(editor, "create:")
        wait_until(lambda: "neu" in rows())
        self.login(server, "neu", "geheim").close()

        def edit(control, selector, value):
            wait_until(lambda: "neu" in rows())
            client.select(accounts + "._accountsTableView", rows()["neu"])
            client.action(accounts, "edit:")
            editor = client.window("WCAccountEditor")
            wait_until(lambda: client.get("@WCAccountEditor._nameTextField.stringValue") == "neu"
                       and client.get("@WCAccountEditor._okButton.isEnabled"))
            self.assertEqual("*" * 40, client.get("@WCAccountEditor._passwordTextField.stringValue"))
            client.call("@WCAccountEditor." + control, selector, value)
            client.press(editor, "edit:")
            wait_until(lambda: not client.windows("WCAccountEditor"))

        stored = user("neu")[1]
        edit("_broadcastButton", "setState:", 1)
        wait_until(lambda: (user("neu") or [None] * 5)[4] == "1", message="the account did not change")
        self.assertEqual(stored, user("neu")[1])
        self.login(server, "neu", "geheim").close()

        edit("_passwordTextField", "setStringValue:", "anders")
        wait_until(lambda: (user("neu") or [None, stored])[1] != stored, message="the password did not change")
        self.login(server, "neu", "anders").close()

        wait_until(lambda: "neu" in rows())
        client.select(accounts + "._accountsTableView", rows()["neu"])
        client.action(accounts, "delete:")
        client.press(client.sheet("WCAccounts"), "Delete")
        wait_until(lambda: "neu" not in rows())
        wait_until(lambda: user("neu") is None, message="the account was not deleted")

        if HAS_CONSOLE:
            console = client.get("connection.console._consoleTextView.string")
            for command in ("PASS ***", "CREATEUSER neu\t***\t", "EDITUSER neu\t***\t"):
                self.assertIn(command, console)
            for password in ("secret", "geheim", "anders"):
                self.assertNotIn(hashlib.sha1(password.encode()).hexdigest(), console)

    def test_speed_limits(self):
        """The fields show whole kilobytes, but only a limit that was edited changes."""
        server, client = self.start_both("admin", accounts={"lim": {"download_speed": 1500, "upload_speed": 500}})
        accounts = "connection.accounts"

        def limits():
            return next(line.split(":")[21:23] for line in server.read("users").splitlines() if line.startswith("lim:"))

        before = limits()
        self.assertEqual({"1500", "500"}, set(before))
        client.action("connection.chat", "accounts:")
        client.window("WCAccounts")
        wait_until(lambda: client.get(accounts + "._shownAccounts.count") == 3)
        row = [client.get("%s._shownAccounts.%d.name" % (accounts, row)) for row in range(3)].index("lim")
        for count, (value, expected) in enumerate(((None, before), ("3", [{"1500": "3072"}.get(limit, limit) for limit in before])), 1):
            wait_until(lambda: client.get(accounts + "._shownAccounts.count") == 3)
            client.select(accounts + "._accountsTableView", row)
            client.action(accounts, "edit:")
            editor = client.window("WCAccountEditor")
            wait_until(lambda: client.get("@WCAccountEditor._okButton.isEnabled"))
            if value:
                client.call("@WCAccountEditor._downloadSpeedTextField", "setStringValue:", value)
            client.press(editor, "edit:")
            wait_until(lambda: server.log().count("modified the user") == count)
            self.assertEqual(expected, limits())
            wait_until(lambda: not client.windows("WCAccountEditor"))

    def test_editors_wait_for_their_account(self):
        """Saving before the account is received would clear it, and each editor takes only its own."""
        server, client = self.start_both("admin")
        accounts = "connection.accounts"
        client.action("connection.chat", "accounts:")
        client.window("WCAccounts")
        wait_until(lambda: client.get(accounts + "._shownAccounts.count") == 2)
        names = [client.get("%s._shownAccounts.%d.name" % (accounts, row)) for row in range(2)]

        def users():
            # The server adds the last field, the files folder, when it writes an account.
            return [line.split(":")[:26] for line in server.read("users").splitlines()]

        def saves():
            return [control["enabled"] for window in client.windows("WCAccountEditor")
                    for control in window["controls"] if control["action"] == "edit:"]

        before = users()
        server.process.send_signal(signal.SIGSTOP)
        try:
            for row in range(2):
                client.select(accounts + "._accountsTableView", row)
                client.action(accounts, "edit:")
                wait_until(lambda: len(client.windows("WCAccountEditor")) == row + 1)
            self.assertEqual([False, False], saves())
        finally:
            server.process.send_signal(signal.SIGCONT)

        wait_until(lambda: saves() == [True, True], message="the accounts did not arrive")
        editors = {name: window for window in client.windows("WCAccountEditor")
                   for name in names if name in client.texts(window)}
        self.assertEqual({"admin", "guest"}, set(editors))
        self.assertIn("*" * 40, client.texts(editors["admin"]))
        self.assertNotIn("*" * 40, client.texts(editors["guest"]))
        for name in names:
            client.press(editors[name], "edit:")
        wait_until(lambda: not client.windows("WCAccountEditor"))
        wait_until(lambda: server.log().count("modified the user") == 2)
        self.assertEqual(before, users())

    def test_group(self):
        server, client = self.start_both("admin", files={"groups": harness.account_line(harness.group_fields("team", broadcast=1))},
                                         accounts={"member": {"group": "team"}})
        accounts = "connection.accounts"
        client.action("connection.chat", "accounts:")
        client.window("WCAccounts")
        wait_until(lambda: client.get(accounts + "._shownAccounts.count") == 4)
        editor = "@WCAccountEditor."

        def choose(group):
            client.call(editor + "_groupPopUpButton", "selectItemWithTitle:", group)
            client.action("@WCAccountEditor", "group:")

        # A new account does not keep the privileges of a group.
        client.action(accounts, "add:")
        client.window("WCAccountEditor")
        choose("team")
        wait_until(lambda: client.get(editor + "_broadcastButton.state") == 1)
        choose("none")
        wait_until(lambda: client.get(editor + "_broadcastButton.isEnabled"))
        self.assertEqual(0, client.get(editor + "_broadcastButton.state"))
        client.call("@WCAccountEditor", "close")
        wait_until(lambda: not client.windows("WCAccountEditor"))

        # A user stays in a group that is not in the list yet.
        names = [client.get("%s._shownAccounts.%d.name" % (accounts, row)) for row in range(4)]
        client.call("%s._shownAccounts.%d" % (accounts, names.index("member")), "self", **{"as": "account"})
        client.call(accounts + "._shownAccounts", "removeAllObjects")
        client.call("WCAccountEditor", "accountEditorWithConnection:account:", path("connection"), path("account"))
        client.window("WCAccountEditor")
        wait_until(lambda: client.get(editor + "_okButton.isEnabled"))
        self.assertEqual("team", client.get(editor + "_groupPopUpButton.titleOfSelectedItem"))


class AppearanceTest(ClientTestCase):
    """Opens every window in every language and in both appearances."""

    def check_window(self, window):
        """Nothing is cut off."""
        problems = ["%r is cut off (%s, needs %s)" % (control["text"], control["frame"], control["size"])
                    for control in window["controls"] if control["clipped"]]
        if window["hiddenItems"]:
            problems.append("%d toolbar items do not fit" % window["hiddenItems"])
        return ["%s: %s" % (window["name"], problem) for problem in problems]

    def open_windows(self, client):
        """Open the windows one after the other and yield their name and the window."""
        yield "chat", client.window("WCPublicChat")
        for name, selector, controller in (("news", "news:", "WCNews"), ("messages", "messages:", "WCMessages"),
                                           ("files", "files:", "WCFiles"), ("transfers", "transfers:", "WCTransfers"),
                                           ("accounts", "accounts:", "WCAccounts"), ("search", "search:", "WCSearch"),
                                           ("server-info", "serverInfo:", "WCServerInfo"),
                                           ("console", "console:", "WCConsole")):
            if name == "console" and not HAS_CONSOLE:
                continue
            client.action("connection.chat", selector)
            yield name, client.window(controller)
        client.select("connection.chat._userListTableView", 0)
        client.action("connection.chat", "getInfo:")
        yield "user-info", client.window("WCUserInfo")
        client.select("@WCFiles._filesTableView", wait_until(lambda: file_rows(client))["readme.txt"])
        client.action("@WCFiles", "getInfo:")
        yield "file-info", client.window("WCFileInfo")
        client.call("WCPrivateChat", "privateChatWithConnection:chatID:", path("connection"), 2, **{"as": "private"})
        client.action("private", "showWindow:")
        yield "private-chat", client.window("WCPrivateChat")
        client.action("connection.accounts", "add:")
        yield "account-editor", client.window("WCAccountEditor")
        for name, target, selector, controller in (("dock", "WCDock.dock", "showWindow:", "WCDock"),
                                                   ("trackers", "WCTrackers.trackers", "showWindow:", "WCTrackers"),
                                                   ("connect", "WCApplicationController.sharedController", "connect:",
                                                    "WCServerConnection"),
                                                   ("about", "WCApplicationController.sharedController", "about:",
                                                    "NSSystemInfoPanel")):
            client.action(target, selector)
            yield name, client.window(controller)

    def open_sheets(self, client):
        """Open the sheets one after the other and yield each."""
        for controller, target, selector in (("WCPublicChat", "connection.chat", "setTopic:"), ("WCPublicChat", "connection.chat", "kick:"),
                                             ("WCPublicChat", "connection.chat", "ban:"), ("WCNews", "connection.news", "postNews:"),
                                             ("WCMessages", "connection.messages", "broadcast:"),
                                             ("WCFiles", "@WCFiles", "createFolder:")):
            client.action(target, selector)
            sheet = client.sheet(controller)
            yield sheet
            client.press(sheet, "cancelSheet:")
            client.wait_no_sheet()

    def open_preferences(self, client):
        """Select the panes one after the other and yield their name and the window."""
        preferences = "WCPreferences.preferences"
        client.action(preferences, "showWindow:")
        client.window("WCPreferences")
        for pane in ("General", "Interface", "Bookmarks", "Chat", "Events", "Files", "Trackers"):
            client.call(preferences, "_selectTab:", pane)
            yield "preferences-" + pane.lower(), client.window("WCPreferences")
            if pane not in ("Interface", "Chat"):
                continue
            tab_view = "%s._%sTabView" % (preferences, pane.lower())
            for index in range(1, client.get(tab_view + ".numberOfTabViewItems")):
                client.call(tab_view, "selectTabViewItemAtIndex:", index)
                yield "preferences-%s-%d" % (pane.lower(), index + 1), client.window("WCPreferences")
            client.call(tab_view, "selectTabViewItemAtIndex:", 0)

    def render(self, language):
        server = self.start_server()
        client = self.start_client(language)
        self.expect_other_certificate(client, server.port)
        client.appearance("dark")
        client.open(server, "admin", "secret")
        problems = []
        folder = IMAGES or client.root
        os.makedirs(os.path.join(folder, language), exist_ok=True)

        def image(name, appearance):
            return os.path.join(folder, language, "%s-%s.png" % (name, appearance))

        def save(name, window, appearance):
            brightness = client.save(window, image(name, appearance), 1)
            if (brightness < 0.5) == (appearance == "light"):
                problems.append("%s: brightness %.2f in %s appearance" % (name, brightness, appearance))

        alert = client.sheet()
        time.sleep(0.5)
        # Images of alerts have a white background on macOS 26, whatever the appearance is.
        client.save(client.window(alert["parent"]), image("certificate", "dark"), 1)
        self.assertEqual("NSAppearanceNameDarkAqua", client.get("connection._certificateAlert.window.effectiveAppearance.name"))
        client.appearance("light")
        client.call("connection._certificateAlert.window.sheetParent", "endSheet:returnCode:",
                    path("connection._certificateAlert.window"), 1001)
        client.wait_connected()
        windows = {}
        for name, window in self.open_windows(client):
            windows[name] = window
            problems.extend(self.check_window(window))
        for sheet in self.open_sheets(client):
            problems.extend(self.check_window(sheet))
        for appearance in ("light", "dark"):
            client.appearance(appearance)
            time.sleep(0.5)
            for name, window in windows.items():
                save(name, window, appearance)
            for name, window in self.open_preferences(client):
                if appearance == "light":
                    problems.extend(self.check_window(window))
                save(name, window, appearance)
        if problems:
            self.fail("\n".join([language] + problems))


for code, language_name in driver.LANGUAGES.items():
    setattr(AppearanceTest, "test_" + language_name.lower(), lambda self, code=code: self.render(code))
