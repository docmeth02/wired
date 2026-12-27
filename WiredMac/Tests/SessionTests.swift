import XCTest

@testable import WiredMacKit

/// Several users on a real server.
class SessionTests: ServerTestCase {
	private func person(_ nick: String, in session: Session) throws -> Person {
		try XCTUnwrap(session.publicChat.people.first { $0.nick == nick })
	}

	private func text(_ chat: Chat) -> [String] {
		chat.transcript.entries.map(\.plainText)
	}

	func testPublicChat() async throws {
		let server = try await startServer(.wired)
		let icon = try XCTUnwrap(Data(base64Encoded: "R0lGODlhAQABAIAAAP8AAP///yH5BAAAAAAALAAAAAABAAEAAAICRAEAOw=="))
		let alex = try await logIn("Alex", to: server, login: "admin", image: icon)
		let mira = try await logIn("Mira", to: server)

		try await wait { alex.publicChat.people.map(\.nick) == ["Alex", "Mira"] }
		XCTAssertEqual(mira.publicChat.people.map(\.nick), ["Alex", "Mira"])
		XCTAssertTrue(mira.isOwn(try person("Mira", in: mira)))
		XCTAssertTrue(try person("Alex", in: mira).isAdmin)
		XCTAssertNotNil(try person("Alex", in: mira).icon)
		XCTAssertNil(try person("Mira", in: alex).icon)
		XCTAssertNotNil(mira.icon(ofLogin: "admin"))
		XCTAssertNil(mira.icon(ofLogin: "nobody"))
		XCTAssertTrue(alex.hasNewCertificate)
		XCTAssertFalse(mira.hasNewCertificate)
		// Servers for Wired 1.2 store the chat, also the topic.
		let notes = Self.usesExtendedServers ? ["The server stores this chat for up to 7 days"] : []

		XCTAssertEqual(text(alex.publicChat), [
			"The certificate of \(server.address.hostAndPort) is trusted from now on, SHA-256 fingerprint: \(alex.security.fingerprint)",
		] + notes + ["Mira has joined"])

		alex.publicChat.clear()
		mira.submit("Hello\nworld", in: mira.publicChat)
		mira.submit("/me waves", in: mira.publicChat)
		mira.submit("/nick Miriam", in: mira.publicChat)
		mira.submit("/status Mixing", in: mira.publicChat)
		mira.submit("/exec echo shell", in: mira.publicChat)
		try await wait { [alex, mira].allSatisfy { self.text($0.publicChat).last == "Miriam: shell" } }
		XCTAssertEqual(text(alex.publicChat), (mira.takesLinesInChat ? ["Mira: Hello\nworld"] : ["Mira: Hello", "Mira: world"]) + ["Mira waves", "Mira is now known as Miriam", "Miriam: shell"])
		XCTAssertEqual(text(mira.publicChat), notes + text(alex.publicChat))
		XCTAssertEqual(try person("Miriam", in: alex).status, "Mixing")

		mira.submit("/ping", in: mira.publicChat)
		try await wait { self.text(mira.publicChat).last?.hasPrefix("Received ping reply after ") == true }
		mira.submit("/clear", in: mira.publicChat)
		XCTAssertEqual(text(mira.publicChat), [])

		XCTAssertTrue(alex.canSetTopic(of: alex.publicChat))
		XCTAssertFalse(mira.canSetTopic(of: mira.publicChat))
		alex.submit("/topic Friday at 20:00", in: alex.publicChat)
		try await wait { mira.publicChat.topic?.text == "Friday at 20:00" }
		XCTAssertEqual(mira.publicChat.topic?.nick, "Alex")

		// The server refuses this, which is shown.
		mira.submit("/topic Mine", in: mira.publicChat)
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(mira.publicChat.topic?.text, "Friday at 20:00")

		settings["Alex"]?.ignore(try person("Miriam", in: alex))
		mira.submit("ignored", in: mira.publicChat)
		mira.reply("ignored", to: mira.conversation(with: try person("Alex", in: mira)))
		mira.close()
		try await wait { self.text(alex.publicChat).last == "Miriam has left" }
		XCTAssertEqual(text(alex.publicChat).suffix(2), [
			Self.usesExtendedServers ? "Alex has set the topic “Friday at 20:00”" : "Miriam: shell", "Miriam has left",
		])
		XCTAssertEqual(alex.messages.unreadCount, 0)
	}

	/// Formatting arrives where the server knows it, and as marks where it doesn't.
	func testFormattedText() async throws {
		let server = try await startServer(.wired)
		let alex = try await logIn("Alex", to: server, login: "admin")
		let mira = try await logIn("Mira", to: server)
		let isFormatted = alex.agreement?.capabilities.contains(.style) == true

		XCTAssertEqual(isFormatted, Self.usesExtendedServers)
		try await server.order("account plain style-text=0")

		let plain = try await logIn("Plain", to: server, login: "plain")

		try await wait { alex.publicChat.people.count == 3 && mira.publicChat.people.count == 3 && plain.privileges.getUserInfo == alex.privileges.getUserInfo }
		try await wait { alex.takesFormatting == isFormatted && mira.takesFormatting == isFormatted && !plain.takesFormatting }
		XCTAssertEqual(alex.publicChat.takesFormatting, isFormatted)
		XCTAssertFalse(plain.publicChat.takesFormatting)

		let text = FormattedText(received: "See here, Grüße", style: "bold:0,3 link:4,4:https://a.example/ color:12,3:red")
		let expected = isFormatted ? text : "See here (https://a.example/), Grüße"

		func last(_ chat: Chat) -> FormattedText? { chat.transcript.entries.last?.content.text }

		alex.submit(text, in: alex.publicChat)
		try await wait { last(mira.publicChat) == expected && last(alex.publicChat) == expected && last(plain.publicChat) == expected }
		XCTAssertEqual(mira.publicChat.transcript.entries.last?.plainText, "Alex: See here (https://a.example/), Grüße")
		alex.submit("/me " + text, in: alex.publicChat)
		try await wait { mira.publicChat.transcript.entries.last?.plainText == "Alex See here (https://a.example/), Grüße" }
		XCTAssertEqual(last(mira.publicChat), expected)

		// Each line is a message of its own, unless the server keeps them together.
		let lines = FormattedText(received: "one\ntwo", style: "quote:0,7 bold:2,3")
		let isWhole = alex.takesLinesInChat

		alex.submit(lines, in: alex.publicChat)
		try await wait { mira.publicChat.transcript.entries.last?.plainText == (isWhole ? "Alex: > one\n> two" : "Alex: > two") }
		XCTAssertEqual(last(mira.publicChat), isWhole ? lines : isFormatted ? FormattedText(received: "two", style: "quote:0,3 bold:0,1") : "> two")

		// Without the right, the marks are sent instead.
		plain.submit(text, in: plain.publicChat)
		try await wait { last(mira.publicChat) == "See here (https://a.example/), Grüße" }

		alex.setTopic(text, of: alex.publicChat)
		try await wait { mira.publicChat.topic?.text == expected && plain.publicChat.topic?.text == expected }

		alex.reply(FormattedText(received: "one\ntwo", style: "item:0,3 item:4,3"), to: alex.conversation(with: try person("Mira", in: alex)))
		try await wait { mira.messages.unreadCount == 1 }
		XCTAssertEqual(mira.messages.conversations[0].messages[0].text, isFormatted ? FormattedText(received: "one\ntwo", style: "item:0,3 item:4,3") : "- one\n- two")

		alex.startPrivateChat(with: try person("Mira", in: alex))
		try await wait { mira.invitations.count == 1 }
		mira.accept(mira.invitations[0])
		try await wait { alex.privateChats.first?.people.count == 2 && mira.privateChats.first?.people.count == 2 }
		XCTAssertEqual(mira.privateChats[0].takesFormatting, isFormatted)
		mira.submit(text, in: mira.privateChats[0])
		try await wait { last(alex.privateChats[0]) == expected }

		XCTAssertNil(alerts.current)

		guard isFormatted else { return }

		// An edit replaces the formatting, too.
		alex.submit(text, in: alex.publicChat)
		try await wait { last(mira.publicChat) == text }
		alex.publicChat.edit(try XCTUnwrap(alex.lastEditableLine(in: alex.publicChat)))
		XCTAssertEqual(alex.publicChat.draft, text)
		alex.submit(FormattedText(received: "See there", style: "strike:4,5"), in: alex.publicChat)
		try await wait { mira.publicChat.transcript.entries.last?.plainText == "Alex: See there (edited)" }
		XCTAssertEqual(last(mira.publicChat)?.attribute, "strike:4,5")
		try await wait { alex.publicChat.editing == nil }

		// The server would refuse this, so that it stays in the field.
		let bytes = FormattedText(received: String(repeating: "a", count: 300), style: (0..<300).map { "bold:\($0),1" }.joined(separator: " "))

		XCTAssertNotNil(alex.formattingProblem(of: bytes))
		alex.publicChat.draft = bytes
		alex.submit(bytes, in: alex.publicChat)
		XCTAssertEqual(alex.publicChat.draft, bytes)

		// Those who come later see it in what is stored.
		let zoe = try await logIn("Zoe", to: server)

		try await wait { zoe.publicChat.transcript.entries.contains { $0.content.text == FormattedText(received: "See there", style: "strike:4,5") } }
		XCTAssertNil(alerts.current)
	}

	func testMessages() async throws {
		let server = try await startServer(.wired)
		let alex = try await logIn("Alex", to: server, login: "admin")
		let mira = try await logIn("Mira", to: server)

		try await wait { alex.publicChat.people.count == 2 }
		alex.showConversation(with: try person("Mira", in: alex))

		let conversation = try XCTUnwrap(alex.messages.selectedConversation)

		alex.reply("One", to: conversation)
		alex.reply("Two", to: conversation)
		try await wait { mira.messages.unreadCount == 2 }

		let received = mira.messages.conversations[0]

		XCTAssertEqual(received.person.nick, "Alex")
		XCTAssertEqual(received.messages.map(\.text), ["One", "Two"])
		mira.shownPage = .messages
		XCTAssertEqual(mira.messages.unreadCount, 2)
		mira.messages.selection = received.id
		XCTAssertEqual(mira.messages.unreadCount, 0)

		alex.broadcastDraft = "Everyone"
		alex.broadcast()
		try await wait { mira.messages.conversations.count == 2 && alex.messages.conversations.count == 2 }
		XCTAssertEqual(alex.messages.unreadCount, 0)
		XCTAssertEqual(mira.messages.unreadCount, 1)

		// The answer to a broadcast is a private message.
		mira.reply("Yes", to: mira.messages.conversations[0])
		XCTAssertEqual(mira.messages.selection, received.id)
		XCTAssertEqual(received.messages.map(\.isOwn), [false, false, true])
		try await wait { conversation.messages.count == 3 }
		XCTAssertEqual(conversation.messages.last?.text, "Yes")

		// The conversation goes on when the user has connected again.
		mira.close()
		try await wait { alex.publicChat.people.count == 1 }
		XCTAssertNil(alex.recipient(of: conversation))
		alex.reply("Gone", to: conversation)
		XCTAssertEqual(conversation.messages.count, 3)

		let again = try await logIn("Mira", to: server)

		try await wait { alex.publicChat.people.count == 2 }
		XCTAssertEqual(alex.recipient(of: conversation)?.nick, "Mira")
		XCTAssertTrue(alex.canWrite(to: try person("Mira", in: alex)))
		XCTAssertFalse(alex.canWrite(to: try person("Alex", in: alex)))
		alex.reply("Back", to: conversation)
		XCTAssertEqual(conversation.messages.count, 4)
		try await wait { again.messages.unreadCount == 1 }
	}

	func testPrivateChat() async throws {
		let server = try await startServer(.wired)
		let alex = try await logIn("Alex", to: server, login: "admin")
		let mira = try await logIn("Mira", to: server)
		let noor = try await logIn("Noor", to: server)
		var page: SessionPage?

		try await wait { alex.publicChat.people.count == 3 }
		alex.show = { newPage, _ in page = newPage }
		alex.startPrivateChat(with: try person("Mira", in: alex))
		try await wait { mira.invitations.count == 1 }

		let chat = try XCTUnwrap(alex.privateChats.first)

		XCTAssertEqual(page, .privateChat(chat.id))
		mira.accept(mira.invitations[0])
		XCTAssertEqual(mira.invitations.count, 0)

		let other = try XCTUnwrap(mira.privateChats.first)

		try await wait { chat.people.count == 2 && other.people.count == 2 }
		mira.submit("Secret", in: other)
		mira.submit("/topic Zine", in: other)
		try await wait { chat.topic?.text == "Zine" }
		XCTAssertEqual(text(chat), ["Mira has joined", "Mira: Secret"])
		XCTAssertEqual(chat.unreadCount, 1)
		alex.shownPage = .privateChat(chat.id)
		XCTAssertEqual(chat.unreadCount, 0)

		alex.invite(try person("Noor", in: alex), to: chat)
		try await wait { noor.invitations.count == 1 }
		noor.decline(noor.invitations[0])
		try await wait { self.text(chat).last == "Noor has declined invitation" }

		// Joining a chat that is over by now.
		alex.invite(try person("Noor", in: alex), to: chat)
		try await wait { noor.invitations.count == 1 }
		mira.leave(other)
		try await wait { chat.people.count == 1 }
		XCTAssertEqual(text(chat).last, "Mira has left")
		alex.leave(chat)
		XCTAssertEqual(alex.privateChats.count, 0)
		alex.submit("done", in: alex.publicChat)
		try await wait { self.text(noor.publicChat).last == "Alex: done" }
		noor.accept(noor.invitations[0])
		try await wait { noor.privateChats.first?.hasEnded == true }
		XCTAssertNil(alerts.current)
	}

	func testNewsAndUserInfo() async throws {
		let server = try await startServer(.wired)
		let alex = try await logIn("Alex", to: server, login: "admin")
		let mira = try await logIn("Mira", to: server)

		// A server with boards has the news on one of them, until its link is removed.
		if alex.usesBoards {
			try await wait { alex.boards.newsBoard != nil }
			try await alex.boards.save(BoardChanges(isNews: false), of: alex.boards.newsBoard)
			try await wait { alex.has(.news) && mira.has(.news) }
		}

		try await wait { alex.privileges.clearNews && mira.privileges.postNews && !alex.news.isLoading && !mira.news.isLoading }

		for text in ["First", "Second"] {
			mira.news.draft = text
			mira.postNews()
		}

		try await wait { alex.news.unreadCount == 2 }
		XCTAssertEqual(alex.news.items.map(\.post.text), ["Second", "First"])
		alex.shownPage = .news
		XCTAssertEqual(alex.news.unreadCount, 0)
		alex.loadNews()
		try await wait { !alex.news.isLoading }
		XCTAssertEqual(alex.news.items.map(\.post.text), ["Second", "First"])
		alex.clearNews()
		try await wait { !alex.news.isLoading }
		XCTAssertEqual(alex.news.items.count, 0)

		alex.inspect(try person("Mira", in: alex))
		try await wait { alex.inspectedInfo?.login == "guest" }
		mira.close()
		try await wait { alex.inspectedPerson == nil }
		XCTAssertNil(alerts.current)
	}

	// MARK: - Scripted servers

	/// Answers a login, with a list of users if there are any.
	private func answerLogin(from server: TestServer, users: [String] = []) async throws {
		while let command = await server.nextCommand(), command != "HELLO" {}

		try server.send("200 a|1.1|Scripted")
		try server.send("201 7")

		while let command = await server.nextCommand(), command != "PING" {}

		try server.send("202 Pong")

		while let command = await server.nextCommand(), command != "WHO 1" {}

		try server.send("202 Pong")

		for (index, nick) in users.enumerated() {
			try server.send("310 1|\(index + 7)|0|0|0|\(nick)|guest|127.0.0.1|||")
		}

		try server.send("311 1")

		while let command = await server.nextCommand(), command != "NEWS" {}

		for reply in ["202 Pong", "202 Pong", "321 ", "202 Pong"] {
			try server.send(reply)
		}
	}

	private func logIn(to server: TestServer, users: [String], bookmark: Bookmark? = nil) async throws -> Session {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let credentials = Credentials(login: "guest", password: "")

		if let bookmark {
			settings.bookmarks = [bookmark]
		}

		async let answer: Void = answerLogin(from: server, users: users)

		let login = try await Login(to: server.address, with: credentials, as: Profile(nick: "Alex", status: ""), certificates: certificates)
		let session = Session(login, address: server.address, credentials: credentials, settings: settings,
			certificates: certificates, alerts: alerts, reservedPaths: ReservedPaths(), reconnectDelay: 0.1...0.2)

		session.bookmarkID = bookmark?.id
		addTeardownBlock { @MainActor in
			session.close()
		}

		try await answer
		try await wait { !session.publicChat.isLoading }
		session.publicChat.clear()

		return session
	}

	func testReconnect() async throws {
		let server = try await startServer(.scripted)
		let bookmark = Bookmark(name: "Scripted", address: server.address, login: "guest", reconnectsAutomatically: true)
		let session = try await logIn(to: server, users: ["Alex", "Mira"], bookmark: bookmark)

		try server.send("341 1|Mira|a|b|2026-12-24T20:00:00+01:00|Zine")
		try server.send("331 9|8")
		try await wait { session.invitations.count == 1 }
		session.accept(session.invitations[0])
		try server.send("310 9|8|0|0|0|Mira|guest|127.0.0.1|||")
		try server.send("311 9")
		try await wait { session.privateChats[0].people.count == 1 }
		session.publicChat.draft = "half a sen"

		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertEqual(session.publicChat.people.count, 0)
		XCTAssertEqual(session.publicChat.topic?.text, "Zine")
		XCTAssertTrue(session.privateChats[0].hasEnded)
		session.submit("lost", in: session.publicChat)
		try await answerLogin(from: server, users: ["Alex"])
		try await wait { session.publicChat.people.count == 1 }
		XCTAssertNil(session.publicChat.topic)
		XCTAssertEqual(session.publicChat.draft, "half a sen")
		XCTAssertEqual(text(session.publicChat),
			["Lost connection to Scripted", "Reconnecting to Scripted in 0 seconds…", "Reconnected to Scripted"])
		XCTAssertNil(alerts.current)

		// Who was kicked does not come back by itself.
		try server.send("310 1|8|0|0|0|Mira|guest|127.0.0.1|||")
		try server.send("306 7|8|Bye")
		try server.closeConnection()
		try await wait { session.status == .lost }
		try await Task.sleep(for: .milliseconds(400))
		XCTAssertEqual(session.status, .lost)
		XCTAssertEqual(text(session.publicChat).suffix(2), ["Alex was kicked by Mira (Bye)", "Lost connection to Scripted"])

		// The user may, but the server refuses.
		session.reconnect()
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("511 Banned")
		try await wait { session.status == .lost }
		XCTAssertEqual(text(session.publicChat).last, "Banned: Could not log in, you are banned from this server.")

		// A certificate that has changed needs the consent of the user.
		CFPreferencesSetAppValue("CertificateFingerprints" as CFString, [server.address.hostAndPort: "00"] as CFDictionary,
			applicationID as CFString)
		session.reconnect()
		try await wait { self.alerts.certificateQuestion != nil }
		XCTAssertEqual(session.status, .lost)

		let question = try XCTUnwrap(alerts.certificateQuestion)

		alerts.dismiss()
		question.accept()
		try await answerLogin(from: server, users: ["Alex"])
		try await wait { session.isConnected }
		XCTAssertTrue(session.hasNewCertificate)
	}

	/// Whoever kicked the user, and whatever the server says about it.
	func testKickedByUnknownUser() async throws {
		let server = try await startServer(.scripted)
		let bookmark = Bookmark(name: "Scripted", address: server.address, login: "guest", reconnectsAutomatically: true)
		let session = try await logIn(to: server, users: ["Alex"], bookmark: bookmark)

		try server.send("306 7|99|Bye")
		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertEqual(session.status, .lost)
	}

	/// IDs are given to other users after a while.
	func testSelectionIsForgotten() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira"])
		let chat = session.publicChat

		chat.selection = 8
		try server.send("303 1|8")
		try server.send("302 1|8|0|0|0|Tomás|guest|127.0.0.1|||")
		try await wait { chat.people.last?.nick == "Tomás" }
		XCTAssertNil(chat.selection)

		chat.selection = 8
		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertNil(chat.selection)
	}

	/// The details are not kept without the right to see them.
	func testWithdrawnPrivilege() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira"])

		try server.send("602 1")
		try await wait { session.canInspect }
		session.shownPage = .chat
		session.inspect(session.publicChat.people[1])
		while let command = await server.nextCommand(), command != "INFO 8" {}
		try server.send("602 0")
		try await wait { session.inspectedPerson == nil }
		XCTAssertFalse(session.canInspect)
	}

	/// Each question about a user makes the one who asks active for the server.
	func testUserInfoIsLoadedOnce() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira"])

		try server.send("602 1")
		try await wait { session.canInspect }
		session.shownPage = .chat
		session.inspect(session.publicChat.people[1])
		XCTAssertTrue(session.isLoadingUserInfo)
		while let command = await server.nextCommand(), command != "INFO 8" {}

		for reply in ["202 Pong", "308 8|0|0|0|Mira|mira|127.0.0.1|||||||/a\u{1E}1\u{1E}2\u{1E}3", "202 Pong"] {
			try server.send(reply)
		}

		try await wait { !session.isLoadingUserInfo }
		XCTAssertEqual(session.inspectedInfo?.hasTransfers, true)
		try server.send("304 8|1|0|0|Mira|busy")
		try await Task.sleep(for: .milliseconds(2500))
		session.loadUserInfo()

		var commands: [String] = []

		while let command = await server.nextCommand() {
			commands.append(command)

			if command == "INFO 8" { break }
		}

		// The end of the first question, and the beginning of the second one.
		XCTAssertEqual(commands, ["PING", "PING", "INFO 8"])

		// Without an answer, it can be asked again.
		for reply in ["202 Pong", "512 Client Not Found", "202 Pong"] {
			try server.send(reply)
		}

		try await wait { !session.isLoadingUserInfo }
		XCTAssertNil(alerts.current)
	}

	/// An error ends the loading like an answer.
	func testRefusedLists() async throws {
		let server = try await startServer(.scripted)
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let credentials = Credentials(login: "guest", password: "")

		let answers = Task {
			var newsCount = 0

			while let command = await server.nextCommand() {
				switch command {
				case "HELLO": try server.send("200 a|1.1|Scripted")
				case "PING": try server.send("202 Pong")
				case "WHO 1": try server.send("516 Permission Denied")
				case "NEWS":
					newsCount += 1

					for reply in newsCount == 1 ? ["516 Permission Denied"] : ["320 Mira||Hello", "321 "] {
						try server.send(reply)
					}
				default:
					if command.hasPrefix("PASS") { try server.send("201 7") }
				}
			}
		}

		defer { answers.cancel() }

		let login = try await Login(to: server.address, with: credentials, as: Profile(nick: "Alex", status: ""), certificates: certificates)
		let session = Session(login, address: server.address, credentials: credentials, settings: settings,
			certificates: certificates, alerts: alerts, reservedPaths: ReservedPaths())

		defer { session.close() }

		try await wait { !session.publicChat.isLoading && !session.news.isLoading }
		XCTAssertEqual(alerts.failure?.title, "Scripted: Permission Denied")
		session.loadNews()
		session.loadNews()
		try await wait { !session.news.isLoading && session.news.items.count == 1 }
	}

	/// A server can invent users, but not fill the memory with them.
	func testManyUsers() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex"])
		let settings = session.settings

		settings[.joined] = EventOptions()

		func user(_ id: Int, chat: Int, nick: String = "x") -> Data {
			Data("302 \(chat)|\(id)|0|0|0|\(nick)|guest|127.0.0.1|||\u{4}".replacing("|", with: "\u{1C}").utf8)
		}

		// Those of a chat that doesn't exist leave the room to others.
		for start in stride(from: 100, to: 12_100, by: 1000) {
			try server.send((start..<start + 1000).reduce(into: Data()) { $0 += user($1, chat: 77) })
		}

		try server.send(user(50, chat: 1, nick: String(repeating: "long", count: 1000)))
		try await wait { session.publicChat.people.count == 2 }
		XCTAssertEqual(session.publicChat.people[1].nick.utf8.count, 1000)

		for start in stride(from: 100, to: 12_100, by: 1000) {
			try server.send((start..<start + 1000).reduce(into: Data()) { $0 += user($1, chat: 1) })
		}

		try server.send("300 1|50|end")
		try await wait { self.text(session.publicChat).last?.hasSuffix(": end") == true }
		XCTAssertEqual(session.publicChat.people.count, 10_000)
	}

	/// The errors of a server are counted, but not all of them are kept.
	func testManyErrors() async throws {
		let failure = ServerError(code: .commandFailed, text: ""), denial = ServerError(code: .permissionDenied, text: "")

		func result(of commands: [Command], errors: [ServerError],
			ignoring: ServerError.Code? = nil) async -> (strays: Int, isDoubtful: Bool, error: (any Error)?) {
			let exchange = Exchange(commands, ignoring: ignoring) { _ in }

			errors.forEach(exchange.receive)

			let strays = exchange.takeStrayFailures().count, isDoubtful = exchange.hasDoubtfulFailure

			do {
				try await withCheckedThrowingContinuation { continuation in
					exchange.start(continuation)
					exchange.finish()
				}
			} catch {
				return (strays, isDoubtful, error)
			}

			return (strays, isDoubtful, nil)
		}

		let flood = await result(of: [.stat(path: "/a")], errors: Array(repeating: failure, count: 100_000))

		XCTAssertEqual(flood.strays, 100)

		// The first answer is the one of the command.
		let first = await result(of: [.stat(path: "/a")], errors: [denial, failure])

		XCTAssertEqual(first.strays, 1)
		XCTAssertEqual(first.error as? ServerError, denial)

		let late = await result(of: [.delete(path: "/a")], errors: Array(repeating: denial, count: 1000) + [failure])

		XCTAssertTrue(late.isDoubtful)
		XCTAssertEqual(late.error as? ServerError, denial)

		let ignored = await result(of: [.createFolder(path: "/a")], errors: Array(repeating: denial, count: 1000) + [failure], ignoring: .permissionDenied)

		XCTAssertEqual(ignored.error as? ServerError, failure)
	}

	/// Whoever doesn't wait any longer goes on at once, and what the server still says is matched as before.
	func testCancelledCommands() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex"])
		var received: [ServerMessage] = []
		let first = Task { try await session.perform([.stat(path: "/a")]) { received.append($0) } }

		while let command = await server.nextCommand(), command != "STAT /a" {}

		first.cancel()

		let start = ContinuousClock.now
		let result = await first.result

		XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
		XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))

		let second = Task { try await session.perform([.stat(path: "/b")]) { received.append($0) } }

		while let command = await server.nextCommand(), command != "STAT /b" {}

		for reply in ["202 Pong", "402 /a|0|1|||x|", "202 Pong", "202 Pong", "402 /b|0|1|||x|", "202 Pong"] {
			try server.send(reply)
		}

		try await second.value
		XCTAssertEqual(received.count, 1)

		guard case .fileInfo(let file, _, _) = received.first else { return XCTFail("\(received)") }

		XCTAssertEqual(file.path, "/b")
	}

	/// Closing is final, also when the connection is lost or an attempt succeeds at the same time.
	func testClosedSession() async throws {
		let server = try await startServer(.scripted)
		let bookmark = Bookmark(name: "Scripted", address: server.address, login: "guest", reconnectsAutomatically: true)
		let session = try await logIn(to: server, users: ["Alex"], bookmark: bookmark)

		try server.closeConnection()
		session.close()
		session.reconnect()
		XCTAssertEqual(session.status, .lost)
		try await Task.sleep(for: .milliseconds(500))
		XCTAssertEqual(session.status, .lost)
	}

	/// A new password must not wait for the attempt with the old one.
	func testNewCredentialsWhileReconnecting() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex"])

		try server.closeConnection()
		try await wait { !session.isConnected }
		session.reconnect()
		while let command = await server.nextCommand(), command != "HELLO" {}
		XCTAssertEqual(session.status, .reconnecting)
		session.reconnect(with: Credentials(login: "mira", password: "new"))
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("200 a|1.1|Scripted")
		while let command = await server.nextCommand(), command != "USER mira" {}
		XCTAssertEqual(session.credentials.login, "mira")
		XCTAssertEqual(session.status, .reconnecting)
	}

	func testPrivateChatAnswers() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira", "Noor"])

		session.startPrivateChat(with: session.publicChat.people[1])
		while let command = await server.nextCommand(), command != "PRIVCHAT" {}
		try server.send("202 Pong")
		try await Task.sleep(for: .milliseconds(100))

		for message in ["330 20", "330 21", "330 22", "300 1|8|end"] {
			try server.send(message)
		}

		try await wait { self.text(session.publicChat).last == "Mira: end" }
		XCTAssertEqual(session.privateChats.map(\.chatID), [20])

		// The invitations of one user leave room for those of others, and go with the user.
		for chat in 50..<90 {
			try server.send("331 \(chat)|8")
		}

		try server.send("331 90|9")
		try await wait { session.invitations.contains { $0.person.nick == "Noor" } }
		XCTAssertEqual(session.invitations.count, 4)
		try server.send("303 1|8")
		try await wait { session.invitations.count == 1 }
	}

	/// VoiceOver reads what others write where the user looks, but a flood is only counted.
	func testAnnouncements() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira"])
		var spoken: [String] = []
		var isPaused = true
		let announcer = Announcer {
			while isPaused {
				await Task.yield()
			}
		} speak: { text in
			spoken.append(text)
			isPaused = true
		}
		let entries = { session.publicChat.transcript.entries }

		session.publicChat.announcer = announcer
		session.messages.announcer = announcer
		try server.send("300 1|8|not seen")
		try await wait { session.publicChat.unreadCount == 1 }
		session.shownPage = .chat
		try server.send("300 1|7|my own")
		try server.send("300 1|8|hello")
		try server.send("301 1|8|waves")
		try await wait { entries().last?.plainText == "Mira waves" }
		XCTAssertEqual(spoken, [])
		isPaused = false
		try await wait { !spoken.isEmpty }
		XCTAssertEqual(spoken, ["Mira: hello\nMira waves"])

		for number in 0..<50 {
			try server.send("300 1|8|\(number)")
		}

		try await wait { entries().last?.plainText == "Mira: 49" }
		isPaused = false
		try await wait { spoken.count == 2 }
		XCTAssertEqual(spoken[1], "50 new lines")

		try server.send("305 8|psst")
		try await wait { session.messages.unreadCount == 1 }
		session.shownPage = .messages
		session.messages.selection = session.messages.conversations[0].id
		try server.send("305 8|are you there?")
		isPaused = false
		try await wait { spoken.count == 3 }
		XCTAssertEqual(spoken[2], "Mira: are you there?")
	}

	func testUnreadLines() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira"])

		try server.send("300 1|7|my own")
		try server.send("300 1|8|hello")
		try await wait { self.text(session.publicChat).count == 2 }
		XCTAssertEqual(session.publicChat.unreadCount, 1)
		session.shownPage = .chat
		XCTAssertEqual(session.publicChat.unreadCount, 0)
	}

	/// Only the latest messages of a flood are kept.
	func testMessageLimits() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira"])

		try server.send(Data((0..<5000).map { "305 8\u{1C}message \($0)\u{4}" }.joined().utf8))
		try await wait { session.messages.conversations.first?.messages.last?.text == "message 4999" }

		let messages = session.messages.conversations[0].messages

		XCTAssertEqual(messages.count, 1000)
		XCTAssertEqual(messages.last?.id, 4999)
	}

	/// What nobody has asked for, or what makes no sense.
	func testHostileServer() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, users: ["Alex", "Mira", "Mira"])

		for message in [
			"330 5", "331 6|99", "332 6|8", "202 Pong", "202 Pong", "308 8|0|0|0|x", "303 1|99", "303 77|8", "300 1|99|ghost",
			"300 77|8|elsewhere", "302 77|50|0|0|0|x", "304 99|0|0|0|x|y", "340 8|bm90IGFuIGltYWdl", "306 99|98|x", "320 x|y|z", "321 ",
			"310 1|8|0|0|0|Twin|guest|127.0.0.1|||", "305 99|ghost", "309 99|ghost", "311 1", "311 1", "341 77|x",
		] {
			try server.send(message)
		}

		for chat in 100..<200 {
			try server.send("331 \(chat)|8")
			try server.send("331 \(chat)|8")
			try server.send("500 Failed")
		}

		try server.send("300 1|8|a\u{202E}b")
		try await wait { self.text(session.publicChat).last == "Mira: a\u{FFFD}b" }

		XCTAssertEqual(session.publicChat.people.map(\.nick), ["Alex", "Mira", "Mira"])
		XCTAssertEqual(session.privateChats.count, 0)
		XCTAssertEqual(session.invitations.count, 3)
		XCTAssertNil(session.inspectedInfo)
		XCTAssertNil(session.publicChat.people[1].icon)
		XCTAssertEqual(session.news.items.count, 0)
		XCTAssertEqual(session.messages.conversations.count, 0)
		XCTAssertEqual(alerts.failure?.title, "Scripted: Server Error")
		XCTAssertEqual(text(session.publicChat).count, 100)

		alerts.dismiss()
		XCTAssertNil(alerts.current)

		// An error about a private chat must not leave the invitation for the next one.
		session.startPrivateChat(with: session.publicChat.people[1])
		for reply in ["202 Pong", "500 Failed", "202 Pong", "330 12"] {
			try server.send(reply)
		}
		try server.send("300 1|8|end")
		try await wait { self.text(session.publicChat).last == "Mira: end" }
		XCTAssertEqual(session.privateChats.count, 0)
	}

	/// Chat that comes before the list of users is complete.
	func testChatBeforeUsers() {
		let chat = Chat(Chat.publicID) { $0.nick == "Ignored" }
		let user = "310 1|8|0|0|0|Mira|guest|127.0.0.1|||", ignored = "310 1|9|0|0|0|Ignored|guest|127.0.0.1|||"

		chat.receive(Chat.Line(userID: 8, text: "one"))
		chat.receive(Chat.Line(userID: 9, text: "two"))
		chat.receive(Chat.Line(userID: 10, text: "three", isAction: true))

		for message in [user, ignored] {
			guard case .user(_, let user) = ServerMessage(Data(message.replacing("|", with: "\u{1C}").utf8)) else { return XCTFail(message) }

			chat.add(Person(user))
		}

		XCTAssertEqual(text(chat), [])
		chat.finishLoading()
		XCTAssertEqual(text(chat), ["Mira: one"])
	}
}
