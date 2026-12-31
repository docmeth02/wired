"""What users do on the server of a test.

  session.py PORT PASSWORD fill   the administrator writes in the chat and on two boards, one of which guests can't read
  session.py PORT PASSWORD write  the administrator writes the numbers from 1 in the chat until the input ends
  session.py PORT PASSWORD look   prints what the administrator and a guest find, in JSON
  session.py PORT "" list         prints the paths of all files that a guest finds, in JSON
"""

import json
import os
import sys
import threading

REPOSITORY = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(REPOSITORY, "tests", "integration"))

import client

GUESTS_READ_NOTHING = "access=" + "\x1e".join(("user", "guest", "0", "", ""))

with open(os.path.join(REPOSITORY, "tests", "fixtures", "pictures", "picture.png"), "rb") as file:
    PICTURE = file.read()


def connect(port, user, password):
    connection = client.ControlConnection(port)
    connection.hello()
    if not connection.negotiate(client.EXTENSION + " pictures=1"):
        raise SystemExit("no Wired 1.2")
    connection.send("NICK", user)
    connection.send("USER", user)
    connection.send("PASS", client.password_hash(password))
    connection.wait_for(201)
    connection.request("PING", reply=202)
    return connection


def run(connection, command, *arguments):
    result = connection.run(command, *arguments)
    if result.code:
        raise SystemExit("%s: %d" % (command, result.code))
    return result


def send_picture(port, connection):
    result = run(connection, "ATTACH", "Sunset.png", len(PICTURE))
    number, key = next(message.fields for message in result.messages if message.code == 403)
    with client.TransferConnection(port + 1, key) as transfer:
        transfer.write(PICTURE)
        transfer.wait_finished()
    if connection.wait_for(404).fields[1] != "0":
        raise SystemExit("the picture was refused")
    run(connection, "SAY", 1, "Look", "pictures=" + number)


def fill(port, admin):
    run(admin, "SAY", 1, "Hello")
    send_picture(port, admin)
    for name, *attributes in (("Open",), ("Hidden", GUESTS_READ_NOTHING)):
        board = run(admin, "CREATEBOARD", name, *attributes).attributes["id"]
        topic = run(admin, "WRITE", "b" + board, "Topic", "title=Topic").attributes["id"]
        run(admin, "WRITE", "t" + topic, "Reply")


def write(port, admin):
    number, input = 1, threading.Thread(target=sys.stdin.read, daemon=True)
    input.start()
    while input.is_alive():
        # The server lets nobody write as fast as this.
        if admin.run("SAY", 1, str(number)).code == 0:
            number += 1


def boards(connection):
    return [message.fields[1] for message in run(connection, "BOARDS").messages if message.code == 360]


def look(port, admin):
    entries = [message for message in run(admin, "ENTRIES", "c1").messages if message.code == 350]
    with connect(port, "guest", "") as guest:
        guest_boards = boards(guest)
    # Only the own ones can be changed, whatever the privileges are.
    can_edit = [admin.run("EDIT", entry.fields[1], entry.fields[6]).code == 0 for entry in entries[:1]]
    print(json.dumps({"chat": [entry.fields[6] for entry in entries], "ownsChat": can_edit == [True], "boards": boards(admin),
                      "boardsOfGuests": guest_boards}))


def list_files(port, guest):
    print(json.dumps(list(guest.list("/", recursive=True)[0])))


port, password, action = int(sys.argv[1]), sys.argv[2], sys.argv[3]

with connect(port, "guest" if action == "list" else "admin", password) as user:
    {"fill": fill, "write": write, "look": look, "list": list_files}[action](port, user)
