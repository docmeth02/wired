"""The boards of a server for Wired 1.2, for an Extension in server.py. The news of a board that is linked to them are also in wired."""

import re
import time
import types

import client
import joining
from reactions import Reactions

GS, RS = "\x1d", "\x1e"
RIGHTS = ("read-boards", "start-topics", "write-replies")
NAME_LENGTH, ABOUT_LENGTH, TITLE_LENGTH, ACCESS_LENGTH = 100, 1000, 200, 32768
ANSWER_LENGTH = 200000      # the text of a list, which can have fewer entries than wanted because of it
FLAG = re.compile("[01]")
POSITION = re.compile("[0-9]{1,9}")


class Failure(Exception):
    pass


def length(text):
    return len(client.encode(text))


def flag(value):
    if not FLAG.fullmatch(value):
        raise Failure(542)
    return value == "1"


def topics(count):
    """The titles and texts of a filled board."""
    return [("Topic %d" % (index + 1), "Text of topic %d" % (index + 1)) for index in range(count)]


def replies(count):
    return ["Reply %d\nwith a second line" % (index + 1) for index in range(count)]


class Board:
    def __init__(self, number, name, position):
        self.number, self.name, self.position = number, name, position
        self.about = ""
        self.is_closed = self.is_bulletin = self.is_news = False
        self.access = {}            # three values, by kind and name

    def change(self, options, exists):
        """Takes the attributes of a command. `exists` tells whether there is such an account or group."""
        name, about, position = options.get("name", self.name), options.get("about", self.about), options.get("position", str(self.position))
        if not name or length(name) > NAME_LENGTH or length(about) > ABOUT_LENGTH or not POSITION.fullmatch(position):
            raise Failure(542)
        access = dict(self.access)
        for key, values in self.parse(options.get("access", "")).items():
            if not any(values):
                access.pop(key, None)
            elif not exists(key):
                raise Failure(513)
            else:
                access[key] = values
        if length(self.describe(access)) > ACCESS_LENGTH:
            raise Failure(542)
        flags = [flag(options[key]) if key in options else value for key, value in (("closed", self.is_closed), ("bulletin", self.is_bulletin))]
        self.name, self.about, self.position, self.access = name, about, int(position), access
        self.is_closed, self.is_bulletin = flags

    @staticmethod
    def parse(access):
        grants = {}
        for grant in access.split(GS) if access else []:
            kind, *values = grant.split(RS)
            if kind not in ("user", "group") or len(values) != 4 or not values[0] or set(values[1:]) - {"", "0", "1"} or (kind, values[0]) in grants:
                raise Failure(542)
            grants[kind, values[0]] = tuple(values[1:])
        return grants

    @staticmethod
    def describe(access):
        return GS.join(RS.join(key + values) for key, values in sorted(access.items()))


class Post:
    """An entry on a board. Those from the news have no author."""

    def __init__(self, number, board, session=None, text="", style="", title="", topic=None, answered=None):
        self.number, self.board, self.session = number, board, session
        self.nick, self.login, self.is_member = (session.nick, session.login, session.is_member) if session else ("", "", None)
        self.text, self.style, self.title = text, style, title
        self.topic, self.answered = topic, answered
        self.time, self.edited, self.is_deleted = joining.date(), None, False
        self.reactions = Reactions()
        self.counts = bool(session)     # whether it can be unread

    @property
    def conversation(self):
        return "t%d" % self.topic if self.topic else "b%d" % self.board.number

    def is_by(self, session):
        return self.session is not None and (session.is_member and self.is_member and self.login == session.login or self.session is session)


class Boards:
    def __init__(self, extension):
        """The news of the server get a board of their own."""
        self.sessions = extension.sessions
        self.administration = extension.administration
        self.history = extension.history    # whose numbers these are, too
        self.boards = {}
        self.posts = {}
        self.markers = {}               # by login and conversation
        self.last = 0
        board = self.create("News")
        board.is_news = True
        self.link(board, self.administration.news())

    def create(self, name):
        self.last += 1
        position = min(max((board.position for board in self.boards.values()), default=0) + 1, 999999999)
        self.boards[self.last] = Board(self.last, name, position)
        return self.boards[self.last]

    def number(self):
        self.history.last += 1
        return self.history.last

    def link(self, board, news):
        """The posts that exist become topics."""
        for nick, _, text in reversed(news):
            post = Post(self.number(), board, text=text)
            post.nick = nick
            self.posts[post.number] = post

    @property
    def news_board(self):
        return next((board for board in self.boards.values() if board.is_news), None)

    # Access

    def access(self, session, board):
        """Whether the session can read, begin topics and reply."""
        if "manage-boards" in session.rights:
            read, topics, replies = True, True, True
        else:
            grants = [board.access.get(("user", session.login)), board.access.get(("group", session.group))]
            read, topics, replies = (
                next((grant[index] == "1" for grant in grants if grant and grant[index]), not board.is_closed and right in session.rights)
                for index, right in enumerate(RIGHTS))
        if board.is_news:
            read, topics = True, session.posts_news
        return read, read and topics, read and replies

    def board(self, session, number):
        board = self.boards.get(number)
        if not board or not self.access(session, board)[0]:
            raise Failure(540)
        return board

    def post(self, session, number):
        post = self.posts.get(number)
        if not post:
            raise Failure(540)
        self.board(session, post.board.number)
        return post

    def conversation(self, session, name):
        """The board, and the first entry if it is a topic."""
        if name[0] == "b":
            return self.board(session, int(name[1:])), None
        post = self.post(session, int(name[1:]))
        if post.topic:
            raise Failure(540)
        return post.board, post

    def everybody_reads(self, board):
        names = self.administration.logins()
        for name in names:
            account = self.administration.read("user", name)
            group = self.administration.read("group", account.group)
            rights = self.administration.effective(group or account, account.is_member)
            reader = type("Reader", (), {"rights": rights, "login": name, "group": account.group, "posts_news": False})
            if not self.access(reader, board)[0]:
                return False
        return True

    # Messages

    def readers(self, board, capability="boards"):
        return [session for session in self.sessions if capability in session.capabilities and "boards" in session.capabilities
                and self.access(session, board)[0]]

    @staticmethod
    def tell(sender, session, code, *fields):
        (session.send if session is sender else session.send_later)(code, *fields)

    def topics(self, board):
        return [post for post in self.posts.values() if post.board is board and not post.topic]

    def replies(self, topic):
        return [post for post in self.posts.values() if post.topic == topic.number]

    def state(self, topic):
        """How many replies there are, and the last entry."""
        replies = [post.number for post in self.replies(topic) if not post.is_deleted]
        last = max(replies + ([] if topic.is_deleted else [topic.number]), default=None)
        return ["replies=%d" % len(replies)] + (["last=%d" % last] if last else [])

    def marker(self, session, name):
        """How far the account has read a conversation."""
        return self.markers.get((session.login, name), 0)

    def unread(self, session, posts):
        def limit(post):
            return max(self.marker(session, "b%d" % post.board.number), self.marker(session, "t%d" % (post.topic or post.number)))
        return sum(post.counts and not post.is_deleted and not post.is_by(session) and post.number > limit(post) for post in posts)

    def fields(self, post, session, is_listed=False, is_new=False):
        text, *attributes = session.formatted(post.text, post.style)
        attributes += ["reply=%d" % post.answered] if post.answered else []
        attributes += ["edited=" + post.edited] if post.edited and not post.is_deleted else []
        attributes += ["deleted=1"] if post.is_deleted else []
        if post.is_deleted:
            attributes = [attribute for attribute in attributes if not attribute.startswith("style=")]
        elif post.is_member is not None:
            attributes.append("member=%d" % post.is_member)
        if not post.topic:
            attributes += (["title=" + post.title] if post.title else []) + self.state(post)
            if is_listed and session.is_member:
                attributes.append("unread=%d" % self.unread(session, [post] + self.replies(post)))
            latest = max((reply for reply in self.replies(post) if not reply.is_deleted), key=lambda reply: reply.number, default=None)
            if is_listed and latest:
                attributes += ["last-nick=" + latest.nick, "last-time=" + latest.time]
        elif post.is_deleted:
            attributes += self.state(self.posts[post.topic])
        elif is_new:
            attributes.append("board=%d" % post.board.number)
        attributes += post.reactions.summary(session) if is_listed else []
        return [post.conversation, post.number, "post", post.time, post.nick, post.login, text] + attributes

    def board_fields(self, board, session):
        posts = [post for post in self.posts.values() if post.board is board]
        last = max((post.number for post in posts if not post.is_deleted), default=None)
        _, topics, replies = self.access(session, board)
        attributes = ["about=" + board.about] * bool(board.about) + ["%s=1" % name for name, value in (
            ("bulletin", board.is_bulletin), ("news", board.is_news), ("write", topics), ("answer", replies)) if value]
        attributes += ["position=%d" % board.position, "topics=%d" % len(self.topics(board))] + (["last=%d" % last] if last else [])
        attributes += ["unread=%d" % self.unread(session, posts)] * session.is_member
        if "manage-boards" in session.rights:
            attributes += ["closed=%d" % board.is_closed, "access=" + board.describe(board.access)]
        return [board.number, board.name] + attributes

    def announce_board(self, sender, board):
        """Everybody who can read the board gets its state, and those who can't any more get to know that."""
        for session in list(self.sessions):
            self.update(session, sender, board)

    def update(self, session, sender, changed=None):
        """Tells a session what has changed in the boards that it can see."""
        if "boards" not in session.capabilities:
            return
        is_new = session.views is None
        session.views = session.views or {}
        for board in list(self.boards.values()):
            read, *others = self.access(session, board)
            view = others + ["manage-boards" in session.rights]
            if read and not is_new and (board is changed or session.views.get(board.number) != view):
                self.tell(sender, session, b"361", *self.board_fields(board, session))
            if read:
                session.views[board.number] = view
            elif session.views.pop(board.number, None):
                self.tell(sender, session, b"362", board.number)

    # Commands

    def list_boards(self, session, _):
        for board in sorted(self.boards.values(), key=lambda board: (board.position, board.number)):
            if self.access(session, board)[0]:
                session.send(b"360", *self.board_fields(board, session))
        return [0]

    def exists(self, key):
        return self.administration.read(*key) is not None

    def create_board(self, session, fields):
        self.need(session, "manage-boards")
        options = session.options(fields[1:])
        board = Board(self.last + 1, fields[0], max((board.position for board in self.boards.values()), default=0) + 1)
        board.change(dict(options, name=fields[0]), self.exists)
        self.last += 1
        self.boards[board.number] = board
        self.announce_board(session, board)
        return [0, "id=%d" % board.number]

    def edit_board(self, session, fields):
        self.need(session, "manage-boards")
        board = self.board(session, int(fields[0]))
        options = session.options(fields[1:])
        is_news = flag(options["news"]) if "news" in options else board.is_news
        state = dict(vars(board))
        board.change(options, self.exists)
        if is_news and not board.is_news:
            news = self.administration.news()
            if self.news_board or self.topics(board) and (news or not self.everybody_reads(board)):
                vars(board).update(state)
                return [516]
            self.link(board, news)
        board.is_news = is_news
        self.announce_board(session, board)
        return [0]

    def delete_board(self, session, fields):
        self.need(session, "manage-boards")
        board = self.board(session, int(fields[0]))
        if board.is_news:
            return [516]
        del self.boards[board.number]
        self.posts = {number: post for number, post in self.posts.items() if post.board is not board}
        for each in self.sessions:
            if each.views and each.views.pop(board.number, None):
                self.tell(session, each, b"362", board.number)
        return [0]

    @staticmethod
    def need(session, right):
        if right not in session.rights:
            raise Failure(516)

    def list_entries(self, session, fields):
        board, topic = self.conversation(session, fields[0])
        options = session.options(fields[1:])
        posts = [topic] + self.replies(topic) if topic else self.topics(board)
        key = lambda post: post.number
        if "sort" in options:
            if topic or options["sort"] != "last":
                return [542]
            def key(post):
                numbers = [reply.number for reply in self.replies(post) if not reply.is_deleted] + ([] if post.is_deleted else [post.number])
                return max(numbers, default=0)
        after, before, limit = int(options.get("after", -1)), int(options.get("before", 2 ** 63)), int(options.get("limit", 50))
        if not 1 <= limit <= 200:
            return [542]
        found = sorted((key(post), post.number, post) for post in posts if after < key(post) < before)
        listed, size = [], 0
        for item in found if "after" in options else reversed(found):
            size += length(item[2].text)
            if len(listed) == limit or listed and size > ANSWER_LENGTH:
                break
            listed.append(item)
        for *_, post in sorted(listed):
            session.send(b"350", *self.fields(post, session, is_listed=True))
        return [0, "more=%d" % (len(listed) < len(found))]

    def write(self, session, fields):
        board, topic = self.conversation(session, fields[0])
        options = session.options(fields[2:])
        _, may_begin, may_reply = self.access(session, board)
        if not (may_reply if topic else may_begin):
            return [516]
        title = "" if topic else options.get("title", "")
        answered = self.posts.get(int(options.get("reply", topic.number))) if topic else None
        if topic and (not answered or answered is not topic and answered.topic != topic.number):
            return [540]
        error = self.check(session, fields[1], options, title)
        if error:
            return [error]
        post = self.add(session, board, fields[1], options.get("style", ""), title, topic, answered)
        if board.is_news and not topic:
            session.post_news("\n".join(filter(None, [title, fields[1]])))
        return [0, "id=%d" % post.number]

    @staticmethod
    def check(session, text, options, title):
        if not text or length(text) > 65536 or length(title) > TITLE_LENGTH:
            return 542
        return session.style_error(client.encode(text), options.get("style", ""))

    def add(self, session, board, text, style="", title="", topic=None, answered=None):
        post = Post(self.number(), board, session, text, style, title, topic and topic.number, answered and answered.number)
        self.posts[post.number] = post
        for reader in self.readers(board):
            self.tell(session, reader, b"352", *self.fields(post, reader, is_new=True))
        return post

    def edit(self, session, fields):
        post = self.post(session, int(fields[0]))
        options = session.options(fields[2:])
        if post.is_deleted:
            return [540]
        if not post.is_by(session):
            return [516]
        title = options.get("title", post.title)
        error = self.check(session, fields[1], options, title)
        if error:
            return [error]
        post.text, post.style, post.title, post.edited = fields[1], options.get("style", ""), title, joining.date()
        self.announce(session, post)
        return [0]

    def announce(self, sender, post):
        for reader in self.readers(post.board, "change"):
            self.tell(sender, reader, b"353", *self.fields(post, reader))

    def announce_removal(self, sender, post):
        state = self.state(self.posts[post.topic]) if post.topic and post.topic in self.posts else []
        for reader in self.readers(post.board, "change"):
            self.tell(sender, reader, b"354", post.conversation, post.number, *state)

    def delete(self, session, fields):
        post = self.post(session, int(fields[0]))
        if session.options(fields[1:]).get("tree") == "1":
            if post.topic:
                return [540]
            self.need(session, "moderate")
            for reply in self.replies(post):
                del self.posts[reply.number]
            del self.posts[post.number]
            self.announce_removal(session, post)
            return [0]
        if post.is_deleted:
            return [540]
        if not post.is_by(session):
            self.need(session, "moderate")
        self.remove(session, post)
        return [0]

    def has_answers(self, post):
        return any(each.answered == post.number for each in self.posts.values())

    def remove(self, session, post):
        if self.has_answers(post):
            post.is_deleted, post.nick, post.login, post.text, post.title, post.is_member, post.reactions = True, "", "", "", "", None, Reactions()
            return self.announce(session, post)
        del self.posts[post.number]
        self.announce_removal(session, post)
        answered = self.posts.get(post.answered)
        if answered and answered.is_deleted and not self.has_answers(answered):
            self.remove(session, answered)

    def delete_author(self, session, login):
        """All that a member has written goes at once."""
        for board in self.boards.values():
            posts = [post for post in self.posts.values() if post.board is board and post.login == login and post.is_member]
            for post in posts:
                post.is_deleted, post.nick, post.login, post.text, post.title, post.is_member, post.reactions = True, "", "", "", "", None, Reactions()
            while gone := [post for post in self.posts.values() if post.is_deleted and not self.has_answers(post)]:
                for post in gone:
                    del self.posts[post.number]
            if posts:
                for reader in self.readers(board, "change"):
                    self.tell(session, reader, b"357", "b%d" % board.number)

    def see(self, session, fields):
        board, topic = self.conversation(session, fields[0])
        if not session.is_member:
            return [516]
        posts = [topic] + self.replies(topic) if topic else [post for post in self.posts.values() if post.board is board]
        number = min(int(fields[1]), max((post.number for post in posts), default=0))
        if number > max(self.marker(session, fields[0]), self.marker(session, "b%d" % board.number)):
            self.markers[session.login, fields[0]] = number
            for each in self.sessions:
                if each is not session and each.is_member and each.login == session.login and "boards" in each.capabilities:
                    each.send_later(b"356", fields[0], number, self.unread(each, posts))
        return [0]

    def list_markers(self, session):
        for board in self.boards.values():
            if self.access(session, board)[0]:
                name = "b%d" % board.number
                session.send(b"356", name, self.marker(session, name), self.unread(session, [post for post in self.posts.values() if post.board is board]))

    # Those with a limit have its kind and how many are allowed in a minute.
    HANDLERS = {b"BOARDS": (list_boards,), b"CREATEBOARD": (create_board,), b"EDITBOARD": (edit_board,), b"DELETEBOARD": (delete_board,),
                b"WRITE": (write, "posts", 10), b"ENTRIES": (list_entries, "entries", 60), b"EDIT": (edit, "changes", 30),
                b"DELETEENTRY": (delete, "changes", 30), b"SEEN": (see, "markers", 120)}

    def handle(self, handler, session, fields):
        session.flush()     # everybody gets the messages in the same order
        try:
            return handler(self, session, fields)
        except Failure as failure:
            return [failure.args[0]]
        except ValueError:
            return [542]

    def outdate(self, number):
        """Many entries were deleted at once."""
        with self.history.lock:
            for session in self.readers(self.boards[number], "change"):
                session.send_later(b"357", "b%d" % number)

    def fill(self, name, topic_count, reply_count):
        """Creates a board with many topics of a user who is gone, of which the last one has all the replies."""
        with self.history.lock:
            board, topic = self.create(name), None
            author = types.SimpleNamespace(nick="Mira", login="mira", is_member=True)
            for title, text in topics(topic_count):
                topic = Post(self.number(), board, author, text, title=title)
                self.posts[topic.number] = topic
            for text in replies(reply_count):
                reply = Post(self.number(), board, author, text, topic=topic.number, answered=topic.number)
                self.posts[reply.number] = reply
            self.announce_board(None, board)
