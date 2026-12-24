"""Reading, posting and clearing news."""

import datetime
import unittest

from harness import DaemonTestCase


class NewsTest(DaemonTestCase):
    def news(self, connection):
        items, _ = connection.request_list("NEWS", item=320, end=321)
        return [item.fields for item in items]

    def test_post(self):
        server = self.start_server()
        poster, reader = self.login(server, nick="Poster"), self.login(server)
        self.assertEqual([], self.news(reader))
        texts = ["first", "second\nwith two lines", "Grüße \U0001f600"]
        for text in texts:
            poster.send("POST", text)
            nick, date, received = reader.wait_for(322).fields
            self.assertEqual(("Poster", text), (nick, received))
            self.assertIsNotNone(datetime.datetime.fromisoformat(date).tzinfo)
        news = self.news(reader)
        self.assertEqual(texts[::-1], [text for _, _, text in news], "newest first")
        server.restart()
        self.assertEqual(news, self.news(self.login(server)))

    def test_existing_news_file(self):
        """The format of the file: fields separated by FS, posts by GS."""
        server = self.start_server(files={"news": "Old\x1c2008-01-02T03:04:05+01:00\x1cold news\x1d"})
        guest = self.login(server)
        self.assertEqual([["Old", "2008-01-02T03:04:05+01:00", "old news"]], self.news(guest))
        guest.exchange("POST", "new")
        self.assertEqual(["new", "old news"], [text for _, _, text in self.news(guest)])

    def test_clear(self):
        server = self.start_server()
        admin = self.login(server, "admin")
        admin.exchange("POST", "text")
        self.assertEqual([], admin.exchange("CLEARNEWS"))
        self.assertEqual([], self.news(admin))
        self.assertEqual("", server.read("news"))

    def test_large_news(self):
        guest = self.login(self.start_server())
        texts = ["%d %s" % (number, "ä" * 5000) for number in range(12)]
        for text in texts:
            guest.request("POST", text, reply=322)
        self.assertEqual(texts[::-1], [text for _, _, text in self.news(guest)])

    def test_missing_news_file(self):
        server = self.start_server({"news": "missing"})
        guest = self.login(server)
        self.assertEqual([], self.news(guest))
        guest.request("POST", "text", reply=322)
        self.assertEqual(1, len(self.news(guest)))

    @unittest.expectedFailure
    def test_news_limit(self):
        """wd_news_post_news (news.c) compares before counting and keeps one post too many."""
        guest = self.login(self.start_server({"news limit": 3}))
        for number in range(6):
            guest.request("POST", number, reply=322)
        self.assertEqual(["5", "4", "3"], [text for _, _, text in self.news(guest)])

    @unittest.expectedFailure
    def test_separator_does_not_forge_a_post(self):
        """wd_news_post_news (news.c) stores a GS from the client, so one post becomes two."""
        guest = self.login(self.start_server())
        guest.exchange("POST", "harmless\x1dforged")
        self.assertEqual(1, len(self.news(guest)))
