"""The checks of docker/test.sh that speak the protocol. usage: test_client.py PHASE ADMIN_PASSWORD"""

import os
import ssl
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(__file__), os.pardir, "tests", "integration"))

import client
from test_compat import OLD_CIPHERS, weak_context

PORT = 12000
TRACKER_PORT = 12002
FILE = "/Uploads/docker-test.bin"
CONTENTS = bytes(range(256)) * 8192
ACCOUNT = "x1 draft=1 account=1 rights=1"


def connect(user="guest", password=""):
    return client.ControlConnection(PORT).login(user, password)


def refused(user, password):
    try:
        connect(user, password)
    except client.CommandFailed as error:
        return error.code == 510
    return False


def negotiated():
    connection = client.ControlConnection(PORT)
    connection.hello()
    assert connection.negotiate(ACCOUNT)
    return connection


def extended(user, password):
    connection = negotiated()
    for command in (("NICK", user), ("USER", user), ("PASS", client.password_hash(password))):
        connection.send(*command)
    connection.wait_for(201)
    return connection


def invitation(password):
    """The administrator can invite at once, and nobody can register without a code."""
    with extended("admin", password) as admin, negotiated() as visitor:
        assert visitor.parameters["register"] == "invite", visitor.parameters
        account = "zoe", client.password_hash("secret")
        assert visitor.run("REGISTER", *account).code == 543
        code = admin.run("CREATECODE").messages[-1].attributes["code"]
        assert visitor.run("REGISTER", *account, "code=" + code).code == 0
        assert admin.run("READUSER", "zoe").messages[-1].fields[2] == "Members"
        with extended("zoe", "secret") as member:
            assert member.run("CREATECODE").code == 516
        assert admin.run("DELETEUSER", "zoe").code == 0


def no_registration(password):
    with extended("admin", password) as admin, negotiated() as visitor:
        assert visitor.parameters["register"] == "off", visitor.parameters
        assert admin.run("CREATECODE").code == 544


def first(password):
    assert not refused("admin", password)
    assert refused("admin", "wrong"), "a wrong password was accepted"
    assert refused("admin", ""), "an empty password was accepted"

    with connect() as guest, connect("admin", password) as admin:
        guest.send("SAY", 1, "from the guest")
        assert admin.wait_for(300).fields[2] == "from the guest"
        admin.send("SAY", 1, "from the admin")
        guest.wait_for(300, match=lambda message: message.fields[2] == "from the admin")

        admin.upload(FILE, CONTENTS)
        assert admin.download(FILE) == CONTENTS
        assert guest.download(FILE) == CONTENTS
        guest.request_list("NEWS", item=320, end=321)

        guest.sync()

        for command in (("PUT", "/Uploads/guest", 1, client.file_checksum(b"x")), ("POST", "guest"),
                        ("FOLDER", "/Uploads/guest"), ("DELETE", FILE), ("MOVE", FILE, "/moved"),
                        ("BROADCAST", "guest"), ("TOPIC", 1, "guest"), ("CLEARNEWS",), ("INFO", admin.uid)):
            codes = guest.codes(*command)
            assert codes == [516], "guest: %s answered with %s" % (command[0], codes)

        admin.send("POST", "kept news")
        admin.sync()


def again(password):
    with connect("admin", password) as admin:
        assert admin.download(FILE) == CONTENTS
        items, _ = admin.request_list("NEWS", item=320, end=321)
        assert any("kept news" in item.fields for item in items), "the news are gone"


def tracker(password):
    deadline = time.monotonic() + 60
    while True:
        with client.ControlConnection(TRACKER_PORT) as connection:
            connection.request("HELLO", reply=200)
            servers, _ = connection.request_list("SERVERS", item=720, end=721)
        if servers:
            break
        assert time.monotonic() < deadline, "the server is not listed by the tracker"
        time.sleep(1)
    print("listed by the tracker:", servers[0].named(client.TRACKER_FIELDS))


def original(password):
    """The original clients can log in, transfer files and read the list of the tracker."""
    context = weak_context(OLD_CIPHERS, ssl.TLSVersion.TLSv1)
    with client.ControlConnection(PORT, context=context).login() as guest:
        assert guest.download(FILE) == CONTENTS
    with client.Connection(TRACKER_PORT, context=context) as connection:
        connection.request("HELLO", reply=200)


def original_refused(password):
    for port in (PORT, PORT + 1, TRACKER_PORT):
        try:
            client.Connection(port, context=weak_context(OLD_CIPHERS, ssl.TLSVersion.TLSv1)).close()
        except (ssl.SSLError, ConnectionError):
            continue
        raise AssertionError("an original client can connect to port %d" % port)


def name(password):
    with client.ControlConnection(PORT) as connection:
        print(connection.hello().fields[2])


if __name__ == "__main__":
    globals()[sys.argv[1]](sys.argv[2])
