"""The last logins and the profiles of members on a server for Wired 1.2, for an Extension in server.py."""

import base64
import binascii
import time

import client
import joining
import styles

GS, RS = client.text(client.GS), client.text(client.RS)


class Profiles:
    IMAGE_SIZE = 48 * 1024
    LINKS = 5

    def __init__(self):
        self.connects = []          # time, nick, login and whether it is a member, the latest last
        self.profiles = {}          # texts by attribute, by login
        self.since = {}             # when accounts were created, by login
        self.seen = {}              # when their latest session ended

    def add(self, seconds, nick, login, is_member):
        self.connects.append((seconds, nick, login, is_member))
        self.connects.sort(key=lambda connect: connect[0])

    def log_in(self, session):
        """Returns the attributes of the 201."""
        last = next((connect[0] for connect in reversed(self.connects) if connect[2] == session.login), None)
        if not session.administration.is_hidden(session.login):
            self.add(time.time(), session.nick, session.login, session.is_member)
        return ["last=" + joining.date(last)] if session.is_member and last else []

    def log_out(self, session):
        self.seen[session.login] = time.time()

    def is_hidden(self, login):
        return "hidden" in self.profiles.get(login, {})

    def list_connects(self, session, fields):
        if "read-connects" not in session.rights:
            return [516]
        hidden = {login for login in {connect[2] for connect in self.connects} if self.is_hidden(login) or session.administration.is_hidden(login)}
        listed = [connect for connect in reversed(self.connects) if connect[2] not in hidden]
        for seconds, nick, login, is_member in listed[:int(session.options(fields).get("limit", 50))]:
            session.send(b"370", joining.date(seconds), nick, login, "member=%d" % is_member)
        return [0]

    def show(self, session, fields):
        login = fields[0]
        account = session.administration.read("user", login)
        if not account or not account.is_member:
            return [540]
        profile = {**self.profiles.get(login, {})}
        profile.pop("hidden", None)
        attributes = ["%s=%s" % item for item in profile.items()]
        if login in self.since:
            attributes.append("since=" + joining.date(self.since[login]))
        is_connected = any(each.is_member and each.login == login for each in session.extension.sessions)
        if "read-connects" in session.rights and login in self.seen and not is_connected and not (
                self.is_hidden(login) or session.administration.is_hidden(login)):
            attributes.append("seen=" + joining.date(self.seen[login]))
        if session.is_member and login == session.login:
            attributes.append("hidden=%d" % self.is_hidden(login))
        session.send(b"371", login, *attributes)
        return [0]

    def change(self, session, fields):
        changes = session.options(fields)
        if not session.is_member or "edit-profile" not in session.rights and set(changes) - {"hidden"}:
            return [516]
        if not self.is_valid(changes):
            return [542]
        profile = self.profiles.setdefault(session.login, {})
        if "text" in changes:
            profile.pop("style", None)
        if changes.get("hidden") == "0":
            changes["hidden"] = ""
        profile.update(changes)
        self.profiles[session.login] = {name: value for name, value in profile.items() if value}
        return [0]

    def is_valid(self, changes):
        if "style" in changes and ("text" not in changes or not styles.is_valid(client.encode(changes["text"]), changes["style"])):
            return False
        try:
            image = base64.b64decode(changes.get("image", ""), validate=True)
        except binascii.Error:
            return False
        links = list(filter(None, changes.get("links", "").split(GS)))
        return (len(client.encode(changes.get("text", ""))) <= 8192 and len(image) <= self.IMAGE_SIZE and len(links) <= self.LINKS
                and (not image or image.startswith((b"\x89PNG", b"\xff\xd8"))) and all(link.count(RS) == 1 for link in links))

    HANDLERS = {b"CONNECTS": (list_connects, "connects", 60), b"PROFILE": (show,), b"SETPROFILE": (change, "changes", 30)}
