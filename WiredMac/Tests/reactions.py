"""The emoji that users give to the entries of a server for Wired 1.2, for an Extension in server.py."""

import re


class Reactions:
    """Who has given which emoji to an entry, in the order of their first use."""

    LIMIT = 12              # different ones for an entry
    ACCOUNT_LIMIT = 4       # of the same user

    def __init__(self):
        self.users = {}     # nicks by login, by emoji

    def summary(self, session):
        """The attribute for a list."""
        items = [":".join([emoji, str(len(users))] + ["1"] * (session.is_member and session.login in users)) for emoji, users in self.users.items()]
        return ["reactions=" + " ".join(items)] if items and session.has_replies else []

    def change(self, session, emoji, is_added):
        """Returns an error or None, and whether something has changed."""
        encoded = emoji.encode()
        if not encoded or len(encoded) > 64 or max(encoded) < 128 or re.search("[\\s:\x00-\x1f]", emoji):
            return 542, False
        users = self.users.get(emoji, {})
        if (session.login in users) == is_added:
            return 0, False
        if is_added:
            if sum(session.login in users for users in self.users.values()) >= self.ACCOUNT_LIMIT:
                return 542, False
            if not users and len(self.users) >= self.LIMIT:
                return 542, False
            self.users.setdefault(emoji, users)[session.login] = session.nick
        else:
            del users[session.login]
            if not users:
                del self.users[emoji]
        return 0, True

    def list(self, number):
        return [(number, emoji, 1, nick, login, len(users)) for emoji, users in self.users.items() for login, nick in users.items()]
