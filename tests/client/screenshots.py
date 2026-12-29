#!/usr/bin/env python3
"""Saves an image of every window of the Mac client, in light and dark, filled with invented content.

  CLIENT_APP="/path/to/Wired Classic.app" UIDRIVER_LIBRARY=/path/to/uidriver.dylib WIRED_BIN=/path/to/wired \\
    TRACKERD_BIN=/path/to/trackerd tests/client/screenshots.py folder
"""

import base64
import math
import os
import re
import struct
import subprocess
import sys
import time
import zlib

import driver
import harness
from driver import path
from harness import ALL_PRIVILEGES, account_line, group_fields, user_fields, wait_until

import client as protocol
import test_tracker

PASSWORD = "secret"

# WCTransferState
PAUSED = 6

# Login, nick, status, color of the icon
PEOPLE = (
    ("mira", "Mira", "Mixing the harbor recordings", (0x2f, 0x7d, 0xd1)),
    ("tomas", "Tomás", "", (0xd1, 0x6a, 0x2f)),
    ("guest", "Juniper", "Just looking around", (0x3f, 0x9c, 0x5a)),
    ("guest", "Okapi", "Back at eight", (0x8a, 0x4f, 0xc0)),
    ("noor", "Noor", "Uploading photos", (0xc9, 0x3f, 0x6b)),
)

CHAT = (
    ("Mira", "Morning everyone. The new field recordings are in Audio/Field Recordings."),
    ("Tomás", "Nice, grabbing them now"),
    ("Juniper", "Is the zine finished?"),
    ("Mira", "Almost! The draft is in Documents, comments are welcome :-)"),
    ("Noor", "The cover photo still needs a credit, I will add it tonight"),
    ("Okapi", "See http://www.example.com/harbor for the old issues"),
)

FILES = {
    "Audio/Field Recordings/Ferry Horn.aiff": 5_400_000,
    "Audio/Field Recordings/Gulls at Dawn.aiff": 18_200_000,
    "Audio/Field Recordings/Rain on Tin Roof.aiff": 23_900_000,
    "Audio/Mixtape 14.m4a": 41_000_000,
    "Audio/Mixtape 15.m4a": 38_500_000,
    "Documents/House Rules.txt": 2_300,
    "Documents/Zine Issue 7 Draft.pdf": 3_100_000,
    "Documents/Reading List.rtf": 14_800,
    "Pictures/Harbor at Night.jpg": 2_700_000,
    "Pictures/Lighthouse.jpg": 3_900_000,
    "Pictures/Pier.png": 1_800_000,
    "Software/Tide Tables 2.1.dmg": 12_600_000,
    "Software/Pixel Garden.zip": 6_400_000,
    "Welcome.txt": 1_100,
}

NEWS = (
    ("Mira", 3, "The archive has moved to a larger disk. If you miss something, please send me a message."),
    ("Tomás", 27, "Listening session on Friday at 20:00 in the public chat. Bring one track each."),
    ("Noor", 74, "Photos from the lighthouse walk are in Pictures. Thanks to everyone who came!"),
    ("Mira", 170, "Welcome to Harbor Lights. Please read the house rules in Documents."),
)

SERVERS = (
    ("Chat", "Harbor Lights", 1_000_000, "Field recordings, zines and quiet conversation", 6, 1, 1, 14, 157_000_000),
    ("Chat", "Night Owls", 500_000, "Open from dusk", 23, 1, 0, 120, 900_000_000),
    ("Files", "Pixel Attic", 10_000_000, "Old games and demos", 11, 1, 1, 48_210, 312_000_000_000),
    ("Files", "The Tape Library", 2_000_000, "Digitized cassettes, registration required", 4, 0, 1, 9_340, 88_000_000_000),
)


def icon(color, size=32):
    """A PNG with a shaded disc."""
    rows = b""
    for y in range(size):
        rows += b"\0"
        for x in range(size):
            distance = math.hypot(x - size / 2 + 0.5, y - size / 2 + 0.5)
            alpha = max(0.0, min(1.0, size / 2 - distance))
            light = 1.25 - 0.6 * y / size
            rows += bytes(min(255, int(part * light)) for part in color) + bytes([int(255 * alpha)])

    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    return base64.b64encode(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
                            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")).decode()


def create_certificate(file):
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "365", "-subj",
                    "/CN=harbor.example.com", "-keyout", file, "-out", file + ".crt"], check=True, capture_output=True)
    with open(file, "a") as output, open(file + ".crt") as certificate:
        output.write(certificate.read())


def start_server():
    news = [(nick, time.strftime("%Y-%m-%dT%H:%M:%S+00:00", time.gmtime(time.time() - hours * 3600)), text)
            for nick, hours, text in NEWS]
    accounts = [user_fields("admin", PASSWORD, **{**ALL_PRIVILEGES, "download_speed": 400_000}),
                user_fields("mira", PASSWORD, **ALL_PRIVILEGES),
                user_fields("tomas", PASSWORD, "members"), user_fields("noor", PASSWORD, "members"),
                user_fields("guest", get_user_info=1, download=1)]
    member = {"get_user_info": 1, "post_news": 1, "download": 1, "upload": 1, "create_folders": 1}
    server = harness.WiredServer(
        {"name": "Harbor Lights", "description": "Field recordings, zines and quiet conversation", "idle time": 3,
         "client downloads": 1, "search method": "index", "attachments": "no", "certificate": "certificate.pem"},
        users="".join(map(account_line, accounts)),
        groups=account_line(group_fields("members", **member)) + account_line(group_fields("moderators", **member, kick_users=1)),
        news="\x1d".join("\x1c".join(post) for post in news))
    for name in ("readme.txt", "folder/deep/deeper.txt", "folder/inner.txt", "Drop Box/dropped.txt"):
        os.unlink(server.file(name))
    os.removedirs(server.file("folder/deep"))
    for name, size in FILES.items():
        os.makedirs(os.path.dirname(server.file(name)), exist_ok=True)
        with open(server.file(name), "wb") as file:
            file.truncate(size)
    with open(server.file("Welcome.txt"), "w") as file:
        file.write("Welcome to Harbor Lights!\n\nThis is a small server for field recordings, zines and pictures.\n"
                   "Uploads go to the Uploads folder. Be kind.\n")
    os.makedirs(server.file("Empty Shelf"))
    create_certificate(server.path("certificate.pem"))
    return server.start()


def start_tracker():
    """The connections must stay open as long as the servers shall be listed."""
    tracker = harness.Tracker({"name": "Lantern Tracker", "allow multiple": "yes", "lookup": "no"}).start()
    test = test_tracker.TrackerTest()
    test.daemons = [tracker]
    for number, (category, name, bandwidth, description, *values) in enumerate(SERVERS):
        key = test.register(tracker, category, "wired://127.0.0.1:%d/" % (3000 + number), name, bandwidth, description)
        test.update(tracker, key, *values)
    return tracker, test


class Shots:
    def __init__(self, client, folder):
        self.client = client
        self.folder = folder

    def hide_free_space(self):
        """The disk of this machine is not invented."""
        field = "@WCFiles._statusTextField"
        text = self.client.get(field + ".stringValue")
        self.client.call(field, "setStringValue:", re.sub(r"[^,]+ available$", " 412.6 GB available", text))

    def save(self, name, window):
        if window["name"] == "WCFiles":
            self.hide_free_space()
        for appearance in ("light", "dark"):
            self.client.appearance(appearance)
            time.sleep(0.6)
            self.client.save(window, os.path.join(self.folder, "%s-%s.png" % (name, appearance)))
        print(name, flush=True)

    def controller(self, name, controller, target=None, selector=None):
        """Save the window of a controller, after opening it with an action."""
        if selector:
            self.client.action(target, selector)
        window = self.client.window(controller)
        time.sleep(0.5)
        self.save(name, self.client.window(controller))
        return window

    def sheet(self, name, controller, button, target=None, selector=None):
        """Save a window with its sheet and close the sheet with a button."""
        if selector:
            self.client.action(target, selector)
        sheet = self.client.sheet(controller)
        time.sleep(0.8)
        self.save(name, self.client.window(controller))
        self.client.press(sheet, button)
        self.client.wait_no_sheet()

    def resize(self, controller, width, height):
        self.client.call("@%s.window" % controller, "setFrameFromString:", "200 200 %d %d 0 0 1600 1000" % (width, height))

    def close(self, controller):
        self.client.call("@%s.window" % controller, "close")


def fill_chat(server, people):
    by_nick = {}
    for login, nick, status, color in people:
        connection = server.connect()
        connection.hello()
        connection.send("NICK", nick)
        connection.send("STATUS", status)
        connection.send("ICON", 0, icon(color))
        connection.send("CLIENT", "Wired Classic/1.4.2 (macOS; 27.0; arm64)")
        connection.send("USER", login)
        connection.uid = int(connection.request("PASS", protocol.password_hash("" if login == "guest" else PASSWORD),
                                                reply=201).fields[0])
        by_nick[nick] = connection
    return by_nick


def take_connection_shots(shots, server):
    client = shots.client
    shots.controller("connect", "WCServerConnection", "WCApplicationController.sharedController", "connect:")
    shots.close("WCServerConnection")
    client.open(server, "admin", "wrong")
    shots.sheet("error-login-failed", "WCServerConnection", "OK")
    shots.close("WCServerConnection")
    client.setting("WCCertificateFingerprints", {})
    client.open(server, "admin", PASSWORD)
    client.wait_connected()


def take_chat_shots(shots, people):
    client = shots.client
    output = "connection.chat._chatOutputTextView"
    wait_until(lambda: client.get("connection.chat._userListTableView.numberOfRows") == len(PEOPLE) + 1)
    shots.controller("certificate-first-connection", "WCPublicChat")
    client.call("connection.chat._chatOutputTextView", "setString:", "")
    people["Mira"].send("TOPIC", 1, "Listening session on Friday at 20:00")
    for nick, text in CHAT:
        people[nick].send("SAY", 1, text)
        wait_until(lambda: text.split("://")[0][:20] in client.get(output + ".string"))
    people["Tomás"].send("ME", 1, "puts the kettle on")
    # The server looks for idle users once a minute.
    wait_until(lambda: client.get("connection.chat._shownUsers.3.isIdle"), 70)
    client.type_text("connection.chat._chatInputTextView", "Thanks Mira, they sound wonderful!")
    people["Mira"].send("SAY", 1, "Glad you like them")
    people["Noor"].send("SAY", 1, "Same here")
    time.sleep(1)
    client.select("connection.chat._userListTableView", 1)
    shots.controller("chat", "WCPublicChat")
    shots.sheet("chat-set-topic", "WCPublicChat", "Cancel", "connection.chat", "setTopic:")
    shots.sheet("chat-kick", "WCPublicChat", "Cancel", "connection.chat", "kick:")
    shots.sheet("chat-ban", "WCPublicChat", "Cancel", "connection.chat", "ban:")
    shots.controller("user-info", "WCUserInfo", "connection.chat", "getInfo:")
    shots.close("WCUserInfo")

    mira = people["Mira"]
    mira.send("PRIVCHAT")
    cid = mira.wait_for(330).fields[0]
    mira.send("INVITE", client.get("connection.userID"), cid)
    invitation = shots.controller("private-chat-invitation", "WCPrivateChatInvite")
    client.press(invitation, "join:")
    client.window("WCPrivateChat")
    mira.wait_for(302, match=lambda message: message.fields[0] == cid)
    mira.send("SAY", cid, "I wanted to ask you about the zine before Friday")
    client.type_text("@WCPrivateChat._chatInputTextView", "Sure, what do you need?")
    mira.wait_for(300, match=lambda message: message.fields[0] == cid and "what do you" in message.fields[2])
    mira.send("SAY", cid, "Two pages about the lighthouse walk would be great")
    time.sleep(0.5)
    shots.controller("private-chat", "WCPrivateChat")


def take_message_shots(shots, people):
    client = shots.client
    shots.controller("messages-empty", "WCMessages", "connection.chat", "messages:")
    uid = client.get("connection.userID")
    people["Tomás"].send("MSG", uid, "Hi! Can you raise my download limit for the weekend?")
    people["Noor"].send("MSG", uid, "The photos are uploaded.")
    time.sleep(0.5)
    people["Noor"].send("MSG", uid, "I left out the blurry ones. The best one is Lighthouse.jpg, maybe for the cover?")
    people["Mira"].send("BROADCAST", "The server restarts at midnight for a short update.")
    wait_until(lambda: client.get("connection.messages._allMessages.count") == 4)
    outline = "connection.messages._conversationsOutlineView"
    client.call(outline, "expandItem:expandChildren:", None, True)
    rows = client.get(outline + ".numberOfRows")
    for row in range(1, rows):
        client.select(outline, row)
        if client.get("connection.messages._shownMessages.count") == 2:
            break
    client.select("connection.messages._messagesTableView", 1)
    shots.controller("messages", "WCMessages")
    client.action("connection.messages", "reply:")
    client.sheet("WCMessages")
    client.call("connection.messages._replyTextView", "setString:", "Great idea, I will use it.")
    shots.sheet("messages-reply", "WCMessages", "Cancel")
    client.action("connection.messages", "broadcast:")
    client.sheet("WCMessages")
    client.call("connection.messages._broadcastTextView", "setString:", "Listening session starts in ten minutes!")
    shots.sheet("messages-broadcast", "WCMessages", "Cancel")
    shots.close("WCMessages")


def take_news_shots(shots):
    client = shots.client
    client.action("connection.chat", "news:")
    wait_until(lambda: "house rules" in client.get("connection.news._newsTextView.string"))
    shots.controller("news", "WCNews")
    client.action("connection.news", "postNews:")
    client.sheet("WCNews")
    client.call("connection.news._postTextView", "setString:", "Issue 7 of the zine is out. You can find it in Documents.")
    shots.sheet("news-post", "WCNews", "Cancel")
    shots.sheet("news-clear", "WCNews", "Cancel", "connection.news", "clearNews:")
    shots.close("WCNews")


def files_rows(client):
    return {client.get("@WCFiles.shownFiles.%d.name" % row): row for row in range(client.get("@WCFiles.shownFiles.count"))}


def take_file_shots(shots):
    client = shots.client
    shots.controller("transfers-empty", "WCTransfers", "connection.chat", "transfers:")
    shots.close("WCTransfers")
    table = "@WCFiles._filesTableView"
    client.action("connection.chat", "files:")
    client.window("WCFiles")
    shots.resize("WCFiles", 640, 420)
    rows = wait_until(lambda: "Welcome.txt" in files_rows(client) and files_rows(client))
    client.select(table, rows["Pictures"])
    shots.controller("files-list", "WCFiles")
    shots.sheet("files-new-folder", "WCFiles", "Cancel", "@WCFiles", "createFolder:")
    shots.sheet("files-delete", "WCFiles", "Cancel", "@WCFiles", "deleteFiles:")

    client.select(table, rows["Welcome.txt"])
    client.action("@WCFiles", "getInfo:")
    client.window("WCFileInfo")
    wait_until(lambda: client.get("@WCFileInfo._checksumTextField.stringValue"))
    shots.controller("file-info", "WCFileInfo")
    shots.close("WCFileInfo")
    client.select(table, rows["Uploads"])
    shots.controller("folder-info", "WCFileInfo", "@WCFiles", "getInfo:")
    shots.close("WCFileInfo")
    client.select(table, rows["Welcome.txt"])
    shots.controller("preview", "WCPreview", "@WCFiles", "preview:")
    shots.close("WCPreview")

    client.select(table, rows["Empty Shelf"])
    client.action("@WCFiles", "open:")
    wait_until(lambda: not files_rows(client))
    shots.controller("files-empty", "WCFiles")
    client.action("@WCFiles", "back:")
    rows = wait_until(lambda: "Audio" in files_rows(client) and files_rows(client))

    client.call("@WCFiles._styleMatrix", "selectCellWithTag:", 1)
    client.action("@WCFiles", "browser:")
    time.sleep(1)
    browser = "@WCFiles._filesBrowser"
    client.call(browser, "selectRow:inColumn:", rows["Audio"], 0)
    client.call(browser, "sendAction")
    time.sleep(1)
    client.call(browser, "selectRow:inColumn:", 0, 1)
    client.call(browser, "sendAction")
    time.sleep(1)
    shots.controller("files-columns", "WCFiles")
    client.action("@WCFiles", "list:")
    shots.close("WCFiles")


def take_transfer_shots(shots):
    client = shots.client
    transfers = "connection.transfers"
    for name in ("/Documents/House Rules.txt", "/Audio/Mixtape 14.m4a", "/Audio/Mixtape 15.m4a"):
        client.call("WCFile", "fileWithPath:", name, **{"as": "file"})
        client.call("file", "setSize:", FILES[name[1:]])
        client.call(transfers, "downloadFile:", path("file"))
        if name.endswith("txt"):
            time.sleep(1)
    time.sleep(6)
    shots.resize("WCTransfers", 560, 330)
    client.select(transfers + "._transfersTableView", 2)
    shots.controller("transfers", "WCTransfers")
    client.action(transfers, "downloadFile:", path("file"))
    shots.sheet("error-transfer-exists", "WCTransfers", "OK")
    client.action(transfers, "start:")      # is "Pause" now
    wait_until(lambda: client.get(transfers + "._transfers.2.state") == PAUSED)
    time.sleep(1)
    shots.controller("transfers-paused", "WCTransfers")
    shots.close("WCTransfers")


def take_other_shots(shots):
    client = shots.client
    shots.controller("search-empty", "WCSearch", "connection.chat", "search:")
    client.call("connection.search._searchTextField", "setStringValue:", "mix")
    client.action("connection.search", "search:")
    wait_until(lambda: client.get("connection.search._filesTableView.numberOfRows") == 2)
    client.select("connection.search._filesTableView", 0)
    shots.controller("search", "WCSearch")
    shots.close("WCSearch")

    client.action("connection.chat", "accounts:")
    wait_until(lambda: client.get("connection.accounts._shownAccounts.count") == 7)
    client.select("connection.accounts._accountsTableView", 3)
    shots.controller("accounts", "WCAccounts")
    shots.sheet("accounts-delete", "WCAccounts", "Cancel", "connection.accounts", "delete:")
    client.action("connection.accounts", "edit:")
    client.window("WCAccountEditor")
    wait_until(lambda: client.get("@WCAccountEditor._nameTextField.stringValue"))
    shots.controller("account-editor", "WCAccountEditor")
    shots.close("WCAccountEditor")
    shots.close("WCAccounts")

    shots.controller("server-info", "WCServerInfo", "connection.chat", "serverInfo:")
    shots.close("WCServerInfo")

    # Without the long icons of the other users, and without LIST, which returns the free space.
    client.call("connection.console._consoleTextView", "setString:", "")
    for command in ("PING", "NEWS", "USERS", "GROUPS"):
        client.call("connection", "sendCommand:", command)
    time.sleep(1)
    shots.controller("console", "WCConsole", "connection.chat", "console:")
    shots.close("WCConsole")

    shots.controller("dock", "WCDock", "WCDock.dock", "showWindow:")
    shots.close("WCDock")
    shots.controller("about", "NSSystemInfoPanel", "WCApplicationController.sharedController", "about:")
    shots.controller("release-notes", "WIReleaseNotesController", "WCApplicationController.sharedController", "releaseNotes:")
    shots.close("WIReleaseNotesController")


def take_tracker_shots(shots):
    client = shots.client
    client.action("WCTrackers.trackers", "showWindow:")
    client.window("WCTrackers")
    outline = "WCTrackers.trackers._trackersOutlineView"
    client.call(outline, "expandItem:", path("WCTrackers.trackers._trackers.1"))
    time.sleep(2)
    client.call(outline, "expandItem:expandChildren:", path("WCTrackers.trackers._trackers.1"), True)
    client.select(outline, 3)
    shots.controller("trackers", "WCTrackers")
    shots.close("WCTrackers")


def take_preference_shots(shots):
    client = shots.client
    preferences = "WCPreferences.preferences"
    client.setting("WCDownloadFolder", "~/Downloads")
    client.action(preferences, "showWindow:")
    client.window("WCPreferences")
    for pane, tabs in (("General", None), ("Interface", "_interfaceTabView"), ("Bookmarks", None), ("Chat", "_chatTabView"),
                       ("Events", None), ("Files", None), ("Trackers", None)):
        client.call(preferences, "_selectTab:", pane)
        for table in {"Bookmarks": ("_bookmarksTableView",), "Trackers": ("_trackerBookmarksTableView",)}.get(pane, ()):
            client.select(preferences + "." + table, 0)
        if not tabs:
            shots.controller("preferences-" + pane.lower(), "WCPreferences")
            continue
        for index in range(client.get("%s.%s.numberOfTabViewItems" % (preferences, tabs))):
            client.call("%s.%s" % (preferences, tabs), "selectTabViewItemAtIndex:", index)
            label = client.get("%s.%s.selectedTabViewItem.label" % (preferences, tabs))
            shots.controller("preferences-%s-%s" % (pane.lower(), label.lower()), "WCPreferences")
    shots.close("WCPreferences")


def take_disconnect_shots(shots, server):
    client = shots.client
    client.setting("WCConfirmDisconnect", True)
    shots.sheet("disconnect-confirmation", "WCPublicChat", "Cancel", "connection.chat", "disconnect:")
    client.setting("WCConfirmDisconnect", False)
    server.stop()
    shots.sheet("error-disconnected", "WCPublicChat", "OK")
    shots.controller("chat-disconnected", "WCPublicChat")
    shots.controller("private-chat-ended", "WCPrivateChat")
    shots.close("WCPrivateChat")

    client.call("WCSettings.settings", "setCertificateFingerprint:forURL:",
                "5d9a1c07e44b32f8" * 4, path("connection.URL"))
    server.start()
    client.call("connection", "reconnect")
    shots.sheet("certificate-changed", "WCPublicChat", "Accept New Certificate")
    client.wait_connected()


def take_guest_shots(shots, server):
    """What users see without privileges."""
    client = shots.client
    client.call("connection", "disconnect")
    wait_until(lambda: not client.get("connection.isConnected"))
    shots.close("WCPublicChat")
    time.sleep(1)
    client.open(server, variable="guest")
    wait_until(lambda: client.get("guest.isConnected") and client.windows("WCPublicChat"))
    time.sleep(1)
    shots.controller("chat-guest", "WCPublicChat")
    client.action("guest.chat", "files:")
    client.window("WCFiles")
    wait_until(lambda: "Welcome.txt" in files_rows(client))
    client.select("@WCFiles._filesTableView", files_rows(client)["Welcome.txt"])
    shots.controller("files-guest", "WCFiles")
    shots.close("WCFiles")
    shots.controller("news-guest", "WCNews", "guest.chat", "news:")
    shots.close("WCNews")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    folder = os.path.abspath(sys.argv[1])
    os.makedirs(folder, exist_ok=True)
    server = start_server()
    tracker, registrations = start_tracker()
    address = "127.0.0.1:%d"
    client = driver.Client(
        WCNick="Alex", WCStatus="Keeping the lights on", WCCustomIcon=icon((0xc8, 0xa0, 0x20)),
        WCBookmarks=[{"Name": name, "Address": host, "Login": login, "Nick": "", "Status": "", "Identifier": name}
                     for name, host, login in (("Harbor Lights", "harbor.example.com", "alex"),
                                               ("Night Owls", "owls.example.net", ""),
                                               ("Pixel Attic", "attic.example.org:2010", "alex"))],
        WCTrackerBookmarks=[{"Name": "Lantern Tracker", "Address": address % tracker.port}],
        WCIgnores=[{"Nick": "Spambot", "Login": "", "Address": ""}])
    connections = {}
    try:
        shots = Shots(client, folder)
        connections = fill_chat(server, PEOPLE)
        take_connection_shots(shots, server)
        take_chat_shots(shots, connections)
        take_message_shots(shots, connections)
        take_news_shots(shots)
        take_file_shots(shots)
        take_transfer_shots(shots)
        take_other_shots(shots)
        take_tracker_shots(shots)
        take_preference_shots(shots)
        take_disconnect_shots(shots, server)
        take_guest_shots(shots, server)
        client.check()
    except AssertionError:
        print(client.log(), file=sys.stderr)
        raise
    finally:
        for connection in connections.values():
            connection.close()
        registrations.doCleanups()
        client.dispose()
        tracker.dispose()
        server.dispose()


if __name__ == "__main__":
    main()
