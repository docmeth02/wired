import XCTest

@testable import WiredMacKit

/// Remembers what the user would get to know.
final class EventRecorder: EventPresenter {
	private(set) var sounds: [String] = []
	private(set) var notices: [EventNotice] = []
	private(set) var bounceCount = 0
	private(set) var badge = 0

	func play(_ sound: String) { sounds.append(sound) }
	func show(_ notice: EventNotice) { notices.append(notice) }
	func bounce() { bounceCount += 1 }
	func setBadge(_ count: Int) { badge = count }

	var texts: [String] {
		notices.map { "\($0.title): \($0.text)" }
	}
}

final class EventTests: ServerTestCase {
	/// One character can be as long as a whole message.
	func testLongNotice() {
		let text = "a" + String(repeating: "\u{301}", count: 50_000)
		let notice = EventNotice(title: text, text: text, page: nil)

		XCTAssertLessThanOrEqual(notice.title.utf8.count, 1000)
		XCTAssertLessThanOrEqual(notice.text.utf8.count, 1000)
	}

	func testNoticePages() {
		var pages = NoticePages()

		pages.add(nil, for: "none")
		(0..<1000).forEach { pages.add($0 == 999 ? .localServers : .start, for: "\($0)") }
		XCTAssertNil(pages.remove("none"))
		XCTAssertNil(pages.remove("0"))
		XCTAssertEqual(pages.remove("999"), .localServers)
		XCTAssertNil(pages.remove("999"))
		XCTAssertEqual(pages.remove("900"), .start)
	}

	private let recorder = EventRecorder()

	private func makeModel() throws -> AppModel {
		AppModel(settings: Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))), certificates: certificates,
			passwords: TestPasswords(), serviceBrowser: FakeBrowser(), eventPresenter: recorder)
	}

	private func connect(_ model: AppModel, to server: TestServer, login: String = "guest") async throws -> Session {
		model.form = AppModel.Form(address: server.address.hostAndPort, login: login, password: login == "admin" ? "secret" : "")
		model.connect()
		try await wait { model.sessions.last?.publicChat.isLoading == false }

		return try XCTUnwrap(model.sessions.last)
	}

	func testEvents() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		model.settings.profile = Profile(nick: "Alex", status: "")
		model.settings.chatOptions.highlights = [Highlight(text: "zine", color: ChatAppearance.Color(red: 1, green: 0, blue: 0))]

		for kind in EventKind.allCases {
			model.settings[kind].notifies = true
		}

		model.settings[.chat].sound = "Pop"
		model.settings[.statusChanged].isShownInChat = true
		model.settings[.left].isShownInChat = false

		let session = try await connect(model, to: server, login: "admin")
		let mira = try await logIn("Mira", to: server)

		try await wait { self.recorder.notices.count == 2 }
		mira.submit("Hello", in: mira.publicChat)
		mira.submit("The Zine is ready", in: mira.publicChat)
		mira.submit("/nick Miriam", in: mira.publicChat)
		mira.submit("/status Mixing", in: mira.publicChat)

		try await wait { session.publicChat.people.last?.status == "Mixing" }

		let alex = try XCTUnwrap(mira.publicChat.people.first)

		mira.reply("Hi", to: mira.conversation(with: alex))
		mira.news.draft = "Listening session"
		mira.postNews()
		mira.startPrivateChat(with: alex)
		try await wait { self.recorder.notices.count == 9 }
		session.submit("own words", in: session.publicChat)
		mira.close()
		try await wait { self.recorder.notices.count == 10 }

		XCTAssertEqual(recorder.texts, [
			"Connected: Connected to Test Server", "User Joined: Mira has joined", "Chat Received: Mira: Hello",
			"Highlighted Chat Received: Mira: The Zine is ready", "User Changed Nick: Mira is now known as Miriam",
			"User Changed Status: Miriam is now “Mixing”", "Message Received: Miriam: Hi", "News Posted: Miriam: Listening session",
			"Private Chat Invitation Received: Miriam", "User Left: Miriam has left",
		])
		XCTAssertEqual(recorder.sounds, ["Pop"])
		XCTAssertEqual(recorder.badge, 2)
		XCTAssertEqual(Set(recorder.notices.dropFirst().map(\.subtitle)), ["Test Server"])
		XCTAssertEqual(session.publicChat.transcript.entries.map(\.plainText).suffix(3),
			["Mira is now known as Miriam", "Miriam is now “Mixing”", "Alex: own words"])

		// A click leads to the page, unless that is gone.
		var openCount = 0

		model.openWindow = { openCount += 1 }
		model.open(recorder.notices[6].page)
		XCTAssertEqual(model.page, .session(session.id, .messages))
		model.open(.session(UUID(), .chat))
		XCTAssertEqual(model.page, .session(session.id, .messages))
		XCTAssertEqual(openCount, 2)

		// What the user is looking at needs no notice, but still a sound.
		let tomas = try await logIn("Tomás", to: server)

		model.isWindowActive = true
		model.show(.chat, of: session)
		tomas.submit("seen", in: tomas.publicChat)
		try await wait { self.recorder.sounds.count == 2 }
		XCTAssertFalse(recorder.texts.contains { $0.contains("seen") })
		model.show(.news, of: session)
		try await wait { self.recorder.badge == 1 }
		model.close(session)
		try await wait { self.recorder.badge == 0 }
		XCTAssertFalse(recorder.texts.contains { $0.hasPrefix("Disconnected") })
	}

	/// Private chats are for the user, like messages.
	func testPrivateChat() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		let session = try await connect(model, to: server)
		let mira = try await logIn("Mira", to: server)

		try await wait { session.publicChat.people.count == 2 }
		mira.startPrivateChat(with: try XCTUnwrap(mira.publicChat.people.first))
		try await wait { self.recorder.badge == 1 }
		XCTAssertEqual(recorder.texts, ["Private Chat Invitation Received: Mira"])

		// The banner is above each page.
		model.isWindowActive = true
		model.show(.files, of: session)
		try await wait { self.recorder.badge == 0 }
		XCTAssertEqual(session.invitations.count, 1)
		session.accept(session.invitations[0])
		try await wait { mira.privateChats.first?.people.count == 2 && session.privateChats.first?.isLoading == false }
		model.show(.files, of: session)
		mira.submit("Psst", in: mira.privateChats[0])
		try await wait { self.recorder.badge == 1 }
		XCTAssertEqual(recorder.texts.last, "Private Chat Received: Mira: Psst")
		XCTAssertEqual(session.unreadCount, 1)
		model.show(.privateChat(session.privateChats[0].id), of: session)
		try await wait { self.recorder.badge == 0 }

		// Whoever sees the banner needs no notification.
		let count = recorder.texts.count

		mira.startPrivateChat(with: try XCTUnwrap(mira.publicChat.people.first))
		try await wait { session.invitations.count == 1 }
		XCTAssertEqual(recorder.texts.count, count)
		model.close(session)
	}

	/// What the user has once chosen for the chat was for private chats, too.
	func testSavedChoiceForChat() throws {
		let defaults = try XCTUnwrap(UserDefaults(suiteName: applicationID))

		XCTAssertTrue(Settings(defaults: defaults)[.privateChat].notifies)
		defaults.set(Data(#"{"chat": {"notifies": false, "bouncesInDock": true, "isShownInChat": false}}"#.utf8), forKey: "Events")
		XCTAssertEqual(Settings(defaults: defaults)[.privateChat], EventOptions(bouncesInDock: true))

		// A choice of today is only for the public chat.
		defaults.removeObject(forKey: "Events")
		Settings(defaults: defaults)[.chat].bouncesInDock = true
		XCTAssertEqual(Settings(defaults: defaults)[.privateChat], EventOptions(notifies: true))
	}

	func testTransfersAndErrors() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		model.settings.downloadFolder = try makeFolder("Downloads")
		model.settings[.transferStarted].bouncesInDock = true
		model.settings[.error].notifies = true

		let session = try await connect(model, to: server)

		session.transfers.download(try file("/readme.txt"))
		session.transfers.download(try file("/missing"))
		try await wait { self.recorder.notices.count == 2 }
		XCTAssertEqual(recorder.bounceCount, 1)
		XCTAssertEqual(Set(recorder.notices.map(\.title)), ["Transfer Finished", "missing: File or Folder Not Found"])
		model.close(session)
	}

	func testFlood() throws {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let center = EventCenter(settings: settings, presenter: recorder)

		settings[.joined].notifies = true

		for number in 0..<100 {
			center.post(.joined, text: "\(number)", page: nil, isSeen: false)
		}

		center.post(.message, text: String(repeating: "x", count: 5000), page: nil, isSeen: false)
		XCTAssertEqual(recorder.notices.count, 6)
		XCTAssertEqual(recorder.notices.last?.text.count, 1000)
	}

	/// A new profile reaches the server, but not what was only changed for this connection.
	func testProfileOfServers() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		model.settings.profile = Profile(nick: "Alex", status: "Here")

		let session = try await connect(model, to: server)
		let own = try XCTUnwrap(session.publicChat.people.first)

		session.submit("/nick Lex", in: session.publicChat)
		try await wait { own.nick == "Lex" }
		model.settings.profile.status = "Aw"
		model.settings.profile.status = "Away"
		try await wait { own.status == "Away" }
		XCTAssertEqual(own.nick, "Lex")

		// The bookmark has its own nick.
		var bookmark = Bookmark(name: "Harbor", address: server.address, login: "guest")

		bookmark.nick = "Skipper"
		bookmark.connectsAtStart = true
		model.settings.bookmarks = [bookmark]
		session.bookmarkID = bookmark.id
		model.settings.profile.status = "Back"
		try await wait { own.nick == "Skipper" && own.status == "Back" }
		model.close(session)

		// It is one of two that begin at the start. A server that is missing doesn't stop the next one.
		var missing = Bookmark(name: "Missing", address: ServerAddress(host: "127.0.0.1", port: 1), login: "guest")

		missing.connectsAtStart = true
		model.settings.bookmarks.insert(missing, at: 0)
		await model.connectAtStart()
		try await wait { model.sessions.count == 1 }
		try await wait { model.sessions[0].publicChat.people.first?.nick == "Skipper" }
		XCTAssertNotNil(model.alerts.failure)
		model.close(model.sessions[0])
	}

	func testSmileysAndHighlights() {
		XCTAssertEqual(Smileys.all(in: "Hi :-) http://a.example:/x :D  8)").map(\.picture), ["🙂", "😄", "😎"])
		XCTAssertEqual(Smileys.all(in: "f(8):)").count, 0)

		let highlight = Highlight(text: "É", color: ChatAppearance.Color(red: 1, green: 0, blue: 0))
		let text = "Café é e"

		XCTAssertEqual(highlight.ranges(in: text).map { String(text[$0]) }, ["é", "é"])
		XCTAssertEqual(Highlight(text: "", color: highlight.color).ranges(in: text), [])
	}
}
