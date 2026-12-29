import SwiftUI
import XCTest

@testable import WiredMacKit

/// The stored public chat of a server for Wired 1.2, and what can go wrong while it is loaded.
final class ChatArchiveTests: ServerTestCase {
	private static let agreement = "x1 draft=1 rights=1 transfers=1 entries=1 change=1"
	private static let note = "The server stores this chat for up to 7 days"

	private var sessionSettings: WiredMacKit.Settings?
	/// What the user would have got to know.
	private var reports: [String] = []

	/// `clock` is how many minutes the server is ahead.
	private nonisolated static func parameters(store: String = "A", history: Int = 604_800, clock: Double = 0) -> String {
		let time = Date.now.addingTimeInterval(clock * 60).ISO8601Format()

		return "protocol=1.2 command=262144 text=65536 store=\(store) history=\(history) latest=25 edit=\(history > 0 ? 900 : 0) time=\(time)"
	}

	/// Waits until the client has sent a command.
	private func next(_ command: String, from server: TestServer, line: UInt = #line) async {
		let search = Task {
			while let next = await server.nextCommand() {
				if next == command { return true }
			}

			return false
		}
		let watchdog = Task {
			try await Task.sleep(for: .seconds(20))
			search.cancel()
		}
		let isFound = await search.value

		watchdog.cancel()
		XCTAssertTrue(isFound, command, line: line)
	}

	private func send(_ messages: [String], from server: TestServer) throws {
		for message in messages { try server.send(message) }
	}

	/// A date some minutes ago.
	private func date(_ minutes: Double) -> String {
		Date.now.addingTimeInterval(-minutes * 60).ISO8601Format(.iso8601(timeZone: .gmt, dateTimeSeparator: .standard)) + "+00:00"
	}

	private func entry(_ id: Int, _ text: String, by nick: String = "Mira", login: String = "mira", kind: String = "say", minutes: Double = 60,
		more: String = "") -> String {
		"\(id)|\(kind)|\(date(minutes))|\(nick)|\(login)|\(text)|member=\(login == "guest" ? 0 : 1)\(more)"
	}

	private func list(_ entries: [String]) -> [String] {
		entries.map { "350 c1|\($0)" }
	}

	/// Answers a login up to the questions for the read marker, which only members have, and for the stored chat.
	private func answerLogin(from server: TestServer, isMember: Bool = true, parameters: String, rights: String = "read-history read-latest") async throws {
		await next("HELLO", from: server)
		try server.send("200 a|1.1|Scripted")
		await next("PING", from: server)
		try send(["210 \(Self.agreement)|\(parameters)", "201 7", "202 Pong"], from: server)
		await next("@3 NEWS", from: server)

		let login = isMember ? "alex|||||member=1" : "guest|||||member=0"
		let privileges = Array(repeating: "0", count: 23).joined(separator: "|")

		try send(["602 \(privileges)|effective=\(rights)", "211 1|0", "310 1|7|0|0|0|Alex|\(login)", "310 1|8|0|0|0|Mira|mira|||||member=1",
			"310 1|9|0|0|0|Noor|guest|||||member=0", "311 1", "211 2|0", "321 ", "211 3|0"], from: server)
	}

	private func logIn(to server: TestServer, isMember: Bool = true, parameters: String? = nil, rights: String = "read-history read-latest") async throws -> Session {
		async let answer: Void = answerLogin(from: server, isMember: isMember, parameters: parameters ?? Self.parameters(), rights: rights)

		let session = try await connect(to: server, as: isMember ? "alex" : "guest")

		try await answer
		try await wait { !session.publicChat.isLoading && !session.news.isLoading }

		return session
	}

	private func connect(to server: TestServer, as login: String) async throws -> Session {
		let settings = try sessionSettings ?? WiredMacKit.Settings(defaults: XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let credentials = Credentials(login: login, password: login == Credentials.guest ? "" : "secret")

		sessionSettings = settings
		settings.reconnectsAutomatically = true

		let login = try await Login(to: server.address, with: credentials, as: Profile(nick: "Alex", status: ""), certificates: certificates)
		let session = Session(login, address: server.address, credentials: credentials, settings: settings,
			certificates: certificates, alerts: alerts, reservedPaths: ReservedPaths(), reconnectDelay: 0.1...0.2)

		session.report = { [weak self] kind, text, _ in self?.reports.append("\(kind): \(text)") }
		addTeardownBlock { @MainActor in
			session.close()
		}

		return session
	}

	/// Without the note about the certificate.
	private func lines(_ session: Session) -> [String] {
		session.publicChat.transcript.entries.map(\.plainText).filter { !$0.hasPrefix("The certificate") }
	}

	/// What happens to an entry while the list is on its way is in none of its lines yet, or already in all of them.
	func testReactionsDuringRequest() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@4 MARKERS", from: server)
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["355 3|👍|1|Mira|mira|1", "355 3|🎉|1|Alex|alex|1", "353 c1|\(entry(4, "new four", more: "|edited=\(date(1))"))", "355 4|👍|0|Alex|alex|1",
			"355 4|🦉|0|Mira|mira|0", "355 9|👍|1|Mira|mira|1"] + list([entry(3, "three", more: "|reactions=👍:1"), entry(4, "four", more: "|reactions=👍:2:1 🦉:1 😂:5")])
			+ ["356 c1|4|0", "211 4|0", "211 5|0|more=0"], from: server)
		try await wait { self.lines(session).contains("Mira: three") }
		XCTAssertEqual(try line("three", in: session).reactions, [Reaction(emoji: "👍", count: 1, isOwn: false), Reaction(emoji: "🎉", count: 1, isOwn: true)])
		XCTAssertEqual(try line("new four", in: session).reactions, [Reaction(emoji: "👍", count: 1, isOwn: false), Reaction(emoji: "😂", count: 5, isOwn: false)])
	}

	private func line(_ text: String, in session: Session) throws -> Transcript.Entry {
		try XCTUnwrap(session.publicChat.transcript.entries.first { $0.plainText.contains(text) }, text)
	}

	/// Entries and lines that arrive while they are listed, each of them only once and without notices about old ones.
	func testHistory() async throws {
		let server = try await startServer(.scripted)
		let settings = WiredMacKit.Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		sessionSettings = settings
		settings.ignoredUsers = [IgnoredUser(nick: "Okapi", login: "guest", address: "192.0.2.1"), IgnoredUser(nick: "", login: "", address: "192.0.2.2")]
		settings.chatOptions.highlights = [Highlight(text: "old", color: ChatAppearance.Color(red: 1, green: 0, blue: 0))]

		let session = try await logIn(to: server)
		let chat = session.publicChat

		await next("@4 MARKERS", from: server)
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|10|3", "211 4|0"] + list([entry(4, "old", by: "Alex", login: "alex"), entry(10, "waves", kind: "me")]), from: server)
		try server.send("300 1|9|new|id=20|time=\(date(0))")
		try send(list([
			entry(11, "Friday", kind: "topic"), entry(12, "ignored", by: "Okapi", login: "guest"), entry(13, "mine", by: "Al", login: "alex"),
			entry(14, "fixed", by: "Noor", login: "guest", more: "|edited=\(date(1))"), entry(15, "", by: "", login: "", more: "|deleted=1"),
			"1|post|\(date(1))|Mira|mira|not in a chat", entry(14, "again"), "0|say|\(date(1))|Mira|mira|x", "x|say|\(date(1))|Mira|mira|x", "16|say||Mira|mira|x",
			entry(21, "listed", minutes: 0),
		]) + ["350 b1|\(entry(17, "x"))", "211 5|0|more=0"], from: server)
		// The server can have listed a line before it was sent. It is new nevertheless.
		try send(["300 1|8|listed|id=21|time=\(date(0))", "300 1|8|listed|id=21|time=\(date(0))"], from: server)
		try await wait { self.lines(session).last == "Mira: listed" && self.lines(session).count == 9 }
		XCTAssertEqual(lines(session), ["Alex: old", "Mira waves", "Mira has set the topic “Friday”", "Al: mine", "Noor: fixed (edited)", "This line was deleted",
			Self.note, "Noor: new", "Mira: listed"])
		XCTAssertEqual(reports, ["chat: Noor: new", "chat: Mira: listed"])
		XCTAssertNil(alerts.current)

		// One that was stored, and the new ones. The topic is none of them.
		XCTAssertEqual(chat.firstUnreadID, try line("fixed", in: session).id)
		XCTAssertEqual(chat.unreadCount, 3)

		// The server also counts what ignored users say.
		try send(["341 1|Mira|mira||\(date(0))|Saturday|id=22|time=\(date(0))|member=1", "356 c1|14|3"], from: server)
		try await wait { chat.firstUnreadID == chat.transcript.entries.first { $0.plainText == "Noor: new" }?.id }
		XCTAssertEqual(chat.unreadCount, 2)

		// Lines of the same author belong together, also those that have come now.
		XCTAssertTrue(try line("waves", in: session).person === line("listed", in: session).person)
		XCTAssertEqual(try line("fixed", in: session).person?.isMember, false)
		XCTAssertNil(try line("deleted", in: session).person)

		// Whoever sees the chat has no unread lines.
		session.shownPage = .chat
		chat.isShown = true
		XCTAssertEqual(chat.unreadCount, 0)
	}

	/// What changes while the answer is on its way counts, whatever the answer says.
	func testChangesWhileLoading() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|9|0", "211 4|0"] + list([entry(1, "one")]) + ["354 c1|3", "353 c1|\(entry(2, "two, new", more: "|edited=\(date(0))"))"], from: server)
		try send(list([entry(2, "two, old"), entry(3, "three"), entry(4, "four")]) + ["354 c1|1", "211 5|0|more=0"], from: server)
		try await wait { self.lines(session).count == 3 }
		XCTAssertEqual(lines(session), ["Mira: two, new (edited)", "Mira: four", Self.note])

		// Later changes, also of what isn't there and of another place.
		try send(["353 c1|\(entry(4, "", by: "", login: "", more: "|deleted=1"))", "353 c1|\(entry(77, "nowhere"))", "354 b1|2", "354 c1|99",
			"300 1|8|end|id=5|time=\(date(0))"], from: server)
		try await wait { self.lines(session).last == "Mira: end" }
		XCTAssertEqual(lines(session), ["Mira: two, new (edited)", "This line was deleted", Self.note, "Mira: end"])
	}

	/// Changes are not collected without a limit. The client asks again instead.
	func testManyChangesWhileLoading() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try server.send(Data((2...1002).map { "354 c1\u{1C}\($0)\u{4}" }.joined().utf8))
		try send(["211 4|0"] + list([entry(1, "old")]) + ["211 5|0|more=0"], from: server)
		await next("@7 ENTRIES c1|limit=200", from: server)
		XCTAssertEqual(lines(session), [Self.note])
		try send(["211 6|0"] + list([entry(1, "new")]) + ["211 7|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: new", Self.note] }
	}

	/// The user removes all lines while the first ones are on their way.
	func testClearWhileLoading() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		session.submit("/clear", in: session.publicChat)
		// The next answer has them as well.
		try send(["211 4|0", "211 5|541|retry=1"], from: server)
		await next("@6 MARKERS", from: server)
		await next("@7 ENTRIES c1|limit=200", from: server)
		try send(["211 6|0", "300 1|8|new|id=3|time=\(date(0))"] + list([entry(1, "one"), entry(2, "two"), entry(3, "new")]) + ["211 7|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: new"] }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(lines(session), ["Mira: new"])
	}

	/// The numbers can begin again without another login.
	func testOtherStore() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|50|1", "211 4|0"] + list([entry(100, "old")]) + ["211 5|0|more=0"], from: server)
		try await wait { session.publicChat.unreadCount == 1 && session.publicChat.firstUnreadID != nil }
		try server.send("341 1|Mira|mira||\(date(0))|Saturday|id=101|time=\(date(0))|member=1")
		try await wait { session.publicChat.topic?.text == "Saturday" }
		try send(["210 \(Self.agreement)|\(Self.parameters(store: "B"))", "300 1|8|new|id=5|time=\(date(0))"], from: server)
		await next("@7 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|4|1", "211 6|0"] + list([entry(4, "stored"), entry(5, "new", minutes: 0)]) + ["211 7|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: stored", Self.note, "Mira: new"] }
		XCTAssertEqual(session.publicChat.unreadCount, 1)
		XCTAssertEqual(session.publicChat.firstUnreadID, try line("new", in: session).id)
		XCTAssertEqual(session.publicChat.topic?.text, "Saturday")

		// The next one is new whatever its number is.
		try server.send("341 1|Mira|mira||\(date(0))|Sunday|id=6|time=\(date(0))|member=1")
		try await wait { self.lines(session).last == "Mira has set the topic “Sunday”" }
	}

	/// What is deleted before the user has seen it does not count.
	func testDeletedUnreadLines() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let chat = session.publicChat

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|10|3", "211 4|0"] + list([entry(10, "ten"), entry(11, "eleven"), entry(12, "twelve"), entry(13, "thirteen")])
			+ ["211 5|0|more=0"], from: server)
		try await wait { chat.unreadCount == 3 && chat.firstUnreadID != nil }
		try send(["354 c1|11", "354 c1|10", "354 c1|99"], from: server)
		try await wait { !self.lines(session).contains("Mira: ten") }
		XCTAssertEqual(chat.unreadCount, 2)
		XCTAssertEqual(chat.firstUnreadID, try line("twelve", in: session).id)
		try send(["353 c1|\(entry(13, "", by: "", login: "", more: "|deleted=1"))", "353 c1|\(entry(12, "changed", more: "|edited=\(date(0))"))"], from: server)
		try await wait { self.lines(session).contains("Mira: changed (edited)") }
		XCTAssertEqual(chat.unreadCount, 1)

		// The change counts once, also if the server has listed the line before.
		try send(["357 c1"], from: server)
		await next("@7 ENTRIES c1|limit=200", from: server)
		try send(["300 1|8|fourteen|id=14|time=\(date(0))"], from: server)
		try await wait { chat.unreadCount == 2 }
		try send(["354 c1|14"] + list([entry(12, "changed"), entry(14, "fourteen")]) + ["211 6|0", "211 7|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: changed", Self.note] }
		XCTAssertEqual(chat.unreadCount, 1)

		// Another client has read everything while this one was away.
		try server.closeConnection()
		try await answerLogin(from: server, parameters: Self.parameters())
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|13|0", "211 4|0"] + list([entry(12, "changed")]) + ["211 5|0|more=0"], from: server)
		try await wait { chat.unreadCount == 0 && chat.firstUnreadID == nil }
	}

	/// Lines that the server could not store are shown, but it doesn't count them, and nor does the client.
	func testLinesWithoutNumber() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let chat = session.publicChat

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|10|0", "211 4|0"] + list([entry(10, "ten")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).contains("Mira: ten") }
		try send(["300 1|8|lost|time=\(date(0))", "301 1|8|waves|time=\(date(0))"], from: server)
		try await wait { self.lines(session).suffix(2) == ["Mira: lost", "Mira waves"] }
		XCTAssertEqual(chat.unreadCount, 0)
		XCTAssertNil(chat.firstUnreadID)

		// The next one that is stored counts, and is the first one.
		try send(["300 1|8|eleven|id=11|time=\(date(0))", "300 1|8|lost again|time=\(date(0))"], from: server)
		try await wait { self.lines(session).last == "Mira: lost again" }
		XCTAssertEqual(chat.unreadCount, 1)
		XCTAssertEqual(chat.firstUnreadID, try line("eleven", in: session).id)
	}

	/// The server can make everything invalid that it has sent, also while an answer is on its way.
	func testOutdatedEntries() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(1, "gone"), entry(2, "stays")]) + ["357 c1", "211 5|0|more=0"], from: server)
		await next("@7 ENTRIES c1|limit=200", from: server)
		XCTAssertEqual(lines(session), [Self.note])
		try send(["211 6|0"] + list([entry(2, "stays"), entry(3, "gone, too")]) + ["211 7|0|more=0"], from: server)
		try await wait { self.lines(session).count == 3 }

		try send(["357 c1"], from: server)
		await next("@9 ENTRIES c1|limit=200", from: server)
		try send(["211 8|0"] + list([entry(2, "stays")]) + ["300 1|8|new|id=4|time=\(date(0))", "211 9|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: stays", Self.note, "Mira: new"] }

		// Nothing is left.
		try send(["357 c1"], from: server)
		await next("@11 ENTRIES c1|limit=200", from: server)
		try send(["211 10|0", "211 11|0|more=0"], from: server)
		try await wait { self.lines(session) == [Self.note] }
	}

	/// What was said while the client was away comes between the lines from before and the new ones.
	func testReconnection() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|2|0", "211 4|0"] + list([entry(1, "one"), entry(2, "two")]) + ["211 5|0|more=0", "300 1|7|three|id=3|time=\(date(1))"], from: server)
		try await wait { self.lines(session).last == "Alex: three" }
		XCTAssertTrue(session.canEdit(try line("three", in: session), in: session.publicChat))

		func reconnect(_ parameters: String? = nil) async throws {
			try server.closeConnection()
			try await answerLogin(from: server, parameters: parameters ?? Self.parameters())
			try await wait { session.isConnected && !session.publicChat.isLoading }
			await next("@5 ENTRIES c1|limit=200", from: server)
		}

		try await reconnect()
		try send(["300 1|8|five|id=5|time=\(date(0))", "356 c1|3|2", "211 4|0"]
			+ list([entry(2, "two, new", more: "|edited=\(date(0))"), entry(3, "three", by: "Alex", login: "alex"), entry(4, "four")]) + ["211 5|0|more=1"], from: server)
		try await wait { self.lines(session).contains("Mira: four") }

		let texts = lines(session).filter { $0.contains(": ") && !$0.contains("onnect") }

		XCTAssertEqual(texts, ["Mira: one", "Mira: two, new (edited)", "Alex: three", "Mira: four", "Mira: five"])
		XCTAssertEqual(lines(session).filter { $0 == Self.note }.count, 1)
		XCTAssertEqual(session.publicChat.firstUnreadID, try line("four", in: session).id)
		XCTAssertEqual(session.publicChat.unreadCount, 2)

		// Other data, whose numbers mean something else.
		try await reconnect(Self.parameters(store: "B", history: 3600))
		try send(["211 4|0"] + list([entry(2, "other")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).contains("Mira: other") }
		XCTAssertEqual(lines(session).filter { $0.hasPrefix("Mira: ") }, ["Mira: other"])
		XCTAssertTrue(lines(session).contains("The server stores this chat for up to 1 hour"))
	}

	/// Guests can miss lines without getting to know it.
	func testGap() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, isMember: false, rights: "read-latest")
		let gap = "Some lines may be missing here"

		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(list([entry(1, "one"), entry(2, "two")]) + ["211 4|0|more=0"], from: server)
		try await wait { self.lines(session).count == 3 }
		XCTAssertFalse(lines(session).contains(gap))
		XCTAssertNil(alerts.current)

		try server.closeConnection()
		try await answerLogin(from: server, isMember: false, parameters: Self.parameters(), rights: "read-latest")
		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(list([entry(30, "thirty")]) + ["211 4|0|more=0"], from: server)
		try await wait { self.lines(session).contains("Mira: thirty") }
		XCTAssertEqual(lines(session).filter { $0.hasPrefix("Mira: ") || $0 == gap }, ["Mira: one", "Mira: two", gap, "Mira: thirty"])
	}

	/// A guest gets the right to read everything.
	func testNewRight() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, isMember: false, rights: "read-latest")

		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(list([entry(30, "thirty")]) + ["211 4|0|more=0"], from: server)
		try await wait { self.lines(session).count == 2 }
		_ = openWindow(NSHostingView(rootView: Transcription(chat: session.publicChat)), width: 500, height: 400)

		let privileges = Array(repeating: "0", count: 23).joined(separator: "|")

		try send(["602 \(privileges)|effective=read-history read-latest"], from: server)
		await next("@5 ENTRIES c1|before=30|limit=200", from: server)
		try send(list([entry(1, "one")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: one", "Mira: thirty", Self.note] }
	}

	/// The rights are still those from before the server has other data.
	func testNewRightAfterOtherStore() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, isMember: false, rights: "read-latest")
		let privileges = Array(repeating: "0", count: 23).joined(separator: "|")

		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(list([entry(30, "thirty")]) + ["211 4|0|more=0", "210 \(Self.agreement)|\(Self.parameters(store: "B"))"], from: server)
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["602 \(privileges)|effective=read-history read-latest"] + list([entry(3, "three")]) + ["211 5|0|more=0"], from: server)
		await next("@6 ENTRIES c1|limit=200", from: server)
		try send(list([entry(1, "one"), entry(3, "three")]) + ["211 6|0|more=0"], from: server)
		try await wait { self.lines(session).filter { $0.hasPrefix("Mira") } == ["Mira: one", "Mira: three"] }
	}

	/// The answer that is on its way may not have what the user can read since then.
	func testNewRightWhileLoading() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, isMember: false, rights: "read-latest")
		let privileges = Array(repeating: "0", count: 23).joined(separator: "|")

		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(["602 \(privileges)|effective=read-history read-latest"] + list([entry(30, "thirty")]) + ["211 4|0|more=0"], from: server)
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(list([entry(1, "one"), entry(30, "thirty")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: one", "Mira: thirty", Self.note] }
	}

	/// What is missing in a complete answer has expired or was deleted, which makes no difference.
	func testExpiredLines() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		func answer(_ entries: [String]) async throws {
			await next("@5 ENTRIES c1|limit=200", from: server)
			try send(["211 4|0"] + list(entries) + ["211 5|0|more=0"], from: server)
		}

		func reconnect() async throws {
			try server.closeConnection()
			try await answerLogin(from: server, parameters: Self.parameters())
		}

		func texts() -> [String] { lines(session).filter { $0.hasPrefix("Mira: ") } }

		try await answer([entry(1, "one"), entry(2, "two"), entry(3, "three"), entry(4, "four")])
		try await wait { texts().count == 4 }
		try await reconnect()
		try await answer([entry(2, "two"), entry(4, "four")])
		try await wait { texts() == ["Mira: two", "Mira: four"] }
		try await reconnect()
		try await answer([])
		try await wait { texts() == [] }
	}

	/// The user begins at the first unread line, if it takes some more requests to find it.
	func testUnreadLinesOnSomePages() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|50|350", "211 4|0"] + list((201...400).map { entry($0, "line \($0)") }) + ["211 5|0|more=1"], from: server)
		await next("@6 ENTRIES c1|before=201|limit=200", from: server)
		XCTAssertNil(session.publicChat.firstUnreadID)
		XCTAssertEqual(session.publicChat.unreadCount, 350)

		// The server asks for patience.
		try send(["211 6|541|retry=1"], from: server)
		await next("@7 ENTRIES c1|before=201|limit=200", from: server)
		try send(list((1...200).map { entry($0, "line \($0)") }) + ["211 7|0|more=1"], from: server)
		try await wait { session.publicChat.firstUnreadID != nil }
		XCTAssertEqual(session.publicChat.firstUnreadID, try line("line 51", in: session).id)
		XCTAssertEqual(lines(session).count, 401)
		XCTAssertNil(alerts.current)

		// Another client of the user has read more.
		try send(["356 c1|399|1"], from: server)
		try await wait { session.publicChat.unreadCount == 1 }
		XCTAssertEqual(session.publicChat.firstUnreadID, try line("line 400", in: session).id)
		try send(["356 c1|400|0"], from: server)
		try await wait { session.publicChat.firstUnreadID == nil }
	}

	/// The chat works without its past, and the user is told once.
	func testFailure() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0", "211 5|500", "300 1|8|new|id=9|time=\(date(0))"], from: server)
		try await wait { self.lines(session).count == 3 }
		XCTAssertTrue(lines(session).contains("Mira: new"))
		XCTAssertEqual(lines(session).filter { $0.hasPrefix("The older lines could not be loaded. ") }.count, 1)
		XCTAssertNil(alerts.current)
	}

	/// What the user has removed does not come back.
	func testClear() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(1, "one"), entry(2, "two")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).count == 3 }
		session.submit("/clear", in: session.publicChat)
		XCTAssertEqual(session.publicChat.transcript.entries.count, 0)
		try send(["357 c1"], from: server)
		await next("@7 ENTRIES c1|limit=200", from: server)
		try send(["211 6|0"] + list([entry(1, "one"), entry(2, "two"), entry(3, "three")]) + ["211 7|0|more=0"], from: server)
		try await wait { self.lines(session) == ["Mira: three"] }
	}

	/// The server gets to know what was read, but not after each line.
	func testMarkers() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		session.publicChat.isShown = true
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["356 c1|1|0", "211 4|0"] + list([entry(1, "one")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).count == 2 }

		for number in 2...20 {
			try server.send("300 1|8|line|id=\(number)|time=\(date(0))")
			try await wait { session.publicChat.transcript.lastNumber == EntryID(number) }
			// There is no view that does this.
			session.publicChat.archive?.viewChanged()
		}

		await next("@6 SEEN c1|20", from: server)
		// The server wants it later.
		try send(["211 6|541|retry=1"], from: server)
		await next("@7 SEEN c1|20", from: server)
		try send(["211 7|0"], from: server)

		// The connection is lost before the server gets the next one.
		try server.send("300 1|8|last|id=21|time=\(date(0))")
		try await wait { self.lines(session).last == "Mira: last" }
		session.publicChat.archive?.viewChanged()
		try server.closeConnection()
		try await answerLogin(from: server, parameters: Self.parameters())
		await next("@5 ENTRIES c1|limit=200", from: server)
		// The server doesn't know it yet.
		try send(["356 c1|20|1", "211 4|0"] + list([entry(21, "last")]) + ["211 5|0|more=0"], from: server)
		await next("@6 SEEN c1|21", from: server)
		XCTAssertEqual(session.publicChat.unreadCount, 0)
		XCTAssertNil(session.publicChat.firstUnreadID)

		// The rest is told before the user closes the connection.
		try send(["211 6|0", "300 1|8|end|id=22|time=\(date(0))"], from: server)
		try await wait { self.lines(session).last == "Mira: end" }
		session.publicChat.archive?.viewChanged()
		session.close()
		await next("@7 SEEN c1|22", from: server)
		XCTAssertNil(alerts.current)
	}

	/// Guests have no markers on the server, so this client remembers them.
	func testMarkersOfGuests() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, isMember: false)
		let key = server.address.key

		session.publicChat.isShown = true
		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(list([entry(1, "one"), entry(2, "two")]) + ["211 4|0|more=0"], from: server)
		try await wait { session.settings.readMarkers[key] == ReadMarker(store: "A", entryID: 2) }
		session.publicChat.isShown = false

		try server.closeConnection()
		try await answerLogin(from: server, isMember: false, parameters: Self.parameters())
		await next("@4 ENTRIES c1|limit=200", from: server)
		try send(list([entry(2, "two"), entry(3, "three"), entry(4, "four")]) + ["211 4|0|more=0"], from: server)
		try await wait { session.publicChat.unreadCount == 2 }
		XCTAssertEqual(session.publicChat.firstUnreadID, try line("three", in: session).id)
	}

	/// A server that stores nothing, and one that stops or begins with it.
	func testDuration() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, parameters: Self.parameters(history: 0))

		try server.send("300 1|7|not stored|time=\(date(0))")
		try await wait { self.lines(session) == ["Alex: not stored"] }
		XCTAssertFalse(session.hasChangeableLines(session.publicChat))
		try server.send("210 \(Self.agreement)|\(Self.parameters(history: 7200))")
		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0", "211 5|0|more=0"], from: server)
		try await wait { self.lines(session).last == "The server stores this chat for up to 2 hours" }
		XCTAssertTrue(session.hasChangeableLines(session.publicChat))
		try server.send("210 \(Self.agreement)|\(Self.parameters(history: 0))")
		try await wait { !session.hasChangeableLines(session.publicChat) }
	}

	/// What is typed while the server saves the line is not saved yet, and stays.
	func testTypingWhileSaving() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let chat = session.publicChat

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(3, "mine", by: "Alex", login: "alex", minutes: 1)]) + ["211 5|0|more=0"], from: server)
		try await wait { session.lastEditableLine(in: chat) != nil }
		chat.draft = "unfinished"
		chat.edit(try line("mine", in: session))
		chat.draft = "better"
		session.submit(chat.draft, in: chat)
		await next("@6 EDIT 3|better", from: server)
		chat.draft = "better than before"
		try send(["353 c1|\(entry(3, "better", by: "Alex", login: "alex", minutes: 1, more: "|edited=\(date(0))"))", "211 6|0"], from: server)
		try await wait { chat.editing?.text == "better" }
		XCTAssertEqual(chat.draft, "better than before")

		session.submit(chat.draft, in: chat)
		await next("@7 EDIT 3|better than before", from: server)
		try server.send("211 7|0")
		try await wait { chat.editing == nil }
		XCTAssertEqual(chat.draft, "unfinished")
	}

	/// The client asks again instead of keeping everything that comes meanwhile, and less and less often if this goes on.
	func testEndlessAnswers() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		session.archive.obsoleteDelay = .milliseconds(100)
		await next("@5 ENTRIES c1|limit=200", from: server)
		try server.send(Data((1...1100).map { "300 1\u{1C}8\u{1C}line\u{1C}id=\($0)\u{4}" }.joined().utf8))
		try send(["211 4|0", "211 5|0|more=0"], from: server)

		let start = ContinuousClock.now

		for tag in stride(from: 7, through: 15, by: 2) {
			await next("@\(tag) ENTRIES c1|limit=200", from: server)
			try send(["211 \(tag - 1)|0", "357 c1", "211 \(tag)|0|more=0"], from: server)
		}

		// 100, 200, 400 and 800 ms
		XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(1500))
	}

	func testEditing() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let chat = session.publicChat

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(1, "too old", by: "Alex", login: "alex", minutes: 20), entry(2, "of others", minutes: 1),
			entry(3, "mine", by: "Alex", login: "alex", minutes: 1), entry(4, "Friday", by: "Alex", login: "alex", kind: "topic", minutes: 1)])
			+ ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).count == 5 }

		for (text, canBeEdited) in [("too old", false), ("of others", false), ("mine", true), ("Friday", false), (Self.note, false)] {
			XCTAssertEqual(session.canEdit(try line(text, in: session), in: chat), canBeEdited, text)
			XCTAssertEqual(session.canDelete(try line(text, in: session), in: chat), canBeEdited, text)
		}

		// The one before it is too old, and nothing comes after it.
		chat.edit(try line("mine", in: session))
		XCTAssertNil(session.nextEditableLine(in: chat, isForward: false))
		XCTAssertNil(session.nextEditableLine(in: chat, isForward: true))
		chat.endEditing()

		// The draft comes back, and what was not saved can be.
		chat.draft = "unfinished"
		chat.edit(try XCTUnwrap(session.lastEditableLine(in: chat)))
		XCTAssertEqual(chat.draft, "mine")
		chat.draft = "mine, changed"
		// The same again.
		chat.edit(try line("mine", in: session))
		XCTAssertEqual(chat.draft, "mine")

		var history = chat.history

		XCTAssertEqual(history.previous(current: ""), "mine, changed")
		chat.endEditing()
		XCTAssertEqual(chat.draft, "unfinished")
		XCTAssertNil(chat.editing)

		chat.edit(try line("mine", in: session))
		chat.draft = "/me is not a command here"
		session.submit(chat.draft, in: chat)
		session.submit(chat.draft, in: chat)
		await next("@6 EDIT 3|/me is not a command here", from: server)
		try server.send("211 6|546")
		try await wait { self.alerts.current != nil }
		XCTAssertEqual(chat.draft, "/me is not a command here")
		XCTAssertNotNil(chat.editing)

		session.submit("better", in: chat)
		await next("@7 EDIT 3|better", from: server)
		try send(["353 c1|\(entry(3, "better", by: "Alex", login: "alex", minutes: 1, more: "|edited=\(date(0))"))", "211 7|0"], from: server)
		try await wait { chat.editing == nil }
		XCTAssertEqual(chat.draft, "unfinished")
		XCTAssertTrue(lines(session).contains("Alex: better (edited)"))
		XCTAssertTrue(session.canEdit(try line("better", in: session), in: chat))

		// A line can't be divided.
		chat.edit(try line("better", in: session))
		session.submit("best\nof all", in: chat)
		await next("@8 EDIT 3|best of all", from: server)
		try server.send("211 8|0")
		try await wait { chat.editing == nil }

		// Somebody deletes it at the same time.
		chat.edit(try line("better", in: session))
		try server.send("354 c1|3")
		try await wait { chat.editing == nil }
		XCTAssertEqual(chat.draft, "unfinished")
	}

	/// Those who may do it delete the lines of all.
	func testDeleting() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, rights: "read-history read-latest moderate")

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(1, "bad"), entry(2, "Friday", kind: "topic"), entry(3, "", by: "", login: "", more: "|deleted=1"), entry(4, "stays")])
			+ ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).count == 5 }
		XCTAssertFalse(session.canDelete(try line("deleted", in: session), in: session.publicChat))
		XCTAssertTrue(session.canDelete(try line("Friday", in: session), in: session.publicChat))
		XCTAssertFalse(session.canEdit(try line("bad", in: session), in: session.publicChat))
		session.delete(try line("bad", in: session))
		await next("@6 DELETEENTRY 1", from: server)
		try send(["354 c1|1", "211 6|0"], from: server)
		try await wait { self.lines(session).count == 4 }

		session.delete(try line("Friday", in: session))
		await next("@7 DELETEENTRY 2", from: server)
		try server.send("211 7|540")
		try await wait { self.alerts.current != nil }
		// It is too old for the server by now.
		XCTAssertEqual(lines(session), ["This line was deleted", "Mira: stays", Self.note])
		XCTAssertTrue(session.canDelete(try line("stays", in: session), in: session.publicChat))

		// The privilege to clear the news doesn't count, as the server tells the rights.
		try server.send("602 \(Array(repeating: "1", count: 23).joined(separator: "|"))|effective=read-history")
		try await wait { session.privileges.clearNews }
		XCTAssertFalse(session.canDelete(try line("stays", in: session), in: session.publicChat))
	}

	/// What others delete must not make an idle user active. The entries are there when the user comes back.
	func testIdleUser() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(1, "gone"), entry(2, "stays")]) + ["211 5|0|more=0"], from: server)
		try await wait { self.lines(session).count == 3 }
		try send(["304 7|1|0|0|Alex|", "357 c1"], from: server)
		try await wait { session.isIdle }
		try await Task.sleep(for: .milliseconds(300))

		let ping = Task { try await session.perform([.ping]) }

		// Nothing was sent before.
		let command = await server.nextCommand()

		guard command == "@6 PING" else { return XCTFail(command ?? "closed") }

		try send(["202 Pong", "211 6|0", "304 7|0|0|0|Alex|"], from: server)
		try await ping.value
		await next("@8 ENTRIES c1|limit=200", from: server)
		try send(["211 7|0"] + list([entry(2, "stays")]) + ["211 8|0|more=0"], from: server)
		try await wait { self.lines(session).count == 2 }
	}

	/// The clocks can differ by more than the time in which a line can be edited.
	func testClocks() async throws {
		for (clock, canBeEdited) in [(60.0, [false, true]), (-60, [true, true])] {
			let server = try await startServer(.scripted)
			let session = try await logIn(to: server, parameters: Self.parameters(clock: clock))

			await next("@5 ENTRIES c1|limit=200", from: server)
			// By this clock, they are from now and from the same time as that of the server.
			try send(["211 4|0"] + list([entry(1, "here", by: "Alex", login: "alex", minutes: 0), entry(2, "there", by: "Alex", login: "alex", minutes: -clock)])
				+ ["211 5|0|more=0"], from: server)
			try await wait { self.lines(session).count == 3 }
			XCTAssertEqual(try ["here", "there"].map { session.canEdit(try line($0, in: session), in: session.publicChat) }, canBeEdited)
			session.close()
		}
	}

	/// While the server can't store anything, the chat goes on without numbers.
	func testFailedStore() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		await next("@5 ENTRIES c1|limit=200", from: server)
		try send(["211 4|0"] + list([entry(1, "one")]) + ["211 5|0|more=0"], from: server)
		try send(["300 1|8|two|time=\(date(0))", "301 1|7|waves|time=\(date(0))", "341 1|Mira|mira||\(date(0))|Saturday|time=\(date(0))|member=1",
			"300 1|8|three|id=2|time=\(date(0))"], from: server)
		try await wait { self.lines(session) == ["Mira: one", Self.note, "Mira: two", "Alex waves", "Mira: three"] }
		XCTAssertEqual(session.publicChat.topic?.text, "Saturday")
		XCTAssertFalse(session.canEdit(try line("waves", in: session), in: session.publicChat))
		XCTAssertNil(alerts.current)
	}

	/// A server without the capabilities may send whatever it likes about them.
	func testOtherServers() async throws {
		let server = try await startServer(.scripted)

		let answers = server.answer()

		defer { answers.cancel() }

		let session = try await connect(to: server, as: "alex")

		try await wait { !session.publicChat.isLoading && session.privileges.clearNews }
		try send(["350 c1|\(entry(1, "x"))", "353 c1|\(entry(1, "x"))", "354 c1|1", "356 c1|1|5", "357 c1", "300 1|9|plain|id=4|time=\(date(90))"], from: server)
		try await wait { self.lines(session) == ["Alex: plain"] }

		let line = try line("plain", in: session)

		XCTAssertNil(line.number)
		XCTAssertLessThan(abs(line.date.timeIntervalSinceNow), 60)
		XCTAssertFalse(session.hasChangeableLines(session.publicChat))
		XCTAssertFalse(session.canDelete(line, in: session.publicChat))
		XCTAssertEqual(session.publicChat.unreadCount, 0)
	}
}
