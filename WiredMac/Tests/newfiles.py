"""The record of new files on a server for Wired 1.2, for an Extension in server.py."""

import datetime

import joining


class NewFiles:
    FILE, FOLDER = 0, 1

    def __init__(self):
        self.files = []             # path, kind, size and when it was found, by number from 1 on

    def add(self, path, kind, size, seconds):
        self.files.append((path, kind, size, seconds))

    def list(self, session, fields):
        since = datetime.datetime.fromisoformat(fields[0]).timestamp()
        options = session.options(fields[1:])
        before, limit = int(options.get("before", len(self.files) + 1)), int(options.get("limit", 200))
        listed = [(number, *file) for number, file in enumerate(self.files, 1) if number < before and int(file[3]) >= since]
        for number, path, kind, size, seconds in listed[::-1][:limit]:
            date = joining.date(seconds)
            session.send(b"420", path, kind, size, date, date, "id=%d" % number, "found=" + date)
        return [0, "more=%d" % (len(listed) > limit)]

    HANDLERS = {b"NEWFILES": (list, "newfiles", 60)}
