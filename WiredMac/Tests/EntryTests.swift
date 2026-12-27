import SwiftUI
import XCTest

@testable import WiredMacKit

/// Several lines, replies and reactions in the stored chat, as several users see them at the same time.
class EntryTests: ServerTestCase {
	override class var serverVersion: TestServer.Version { .extended }

	private func stored(_ session: Session) -> [Transcript.Entry] {
		session.publicChat.transcript.entries.filter { $0.number != nil }
	}

	private func line(_ text: String, in session: Session) throws -> Transcript.Entry {
		try XCTUnwrap(stored(session).last { $0.plainText.contains(text) }, text)
	}

	/// The administrator, a member and a guest.
	private func logInAll(to server: TestServer) async throws -> [Session] {
		try await server.order("account mira react=1")

		let sessions = [try await logIn("Alex", to: server, login: "admin"), try await logIn("Mira", to: server, login: "mira"), try await logIn("Noor", to: server)]

		for session in sessions {
			try await wait { session.rights != nil && session.publicChat.people.count == 3 }
		}

		return sessions
	}

	private func say(_ text: FormattedText, as session: Session, to sessions: [Session], line: UInt = #line) async throws {
		session.submit(text, in: session.publicChat)
		try await wait(line: line) { sessions.allSatisfy { self.stored($0).last?.content.text == text } }
	}

	// MARK: - Several lines

	/// They are one entry for all who know that, and a line each for the others.
	func testSeveralLines() async throws {
		let server = try await startServer(.wired)
		let all = try await logInAll(to: server)
		let (alex, mira) = (all[0], all[1])

		try await server.order("wire")
		try await wait { all.allSatisfy { $0.publicChat.people.count == 4 } }
		try await say("one\n\ntwo", as: mira, to: all)
		XCTAssertEqual(stored(alex).count, 1)
		try await server.order("shows <Mira> one")
		try await server.order("shows <Mira> two")

		// Empty lines around the text are left out, and a list keeps its numbers.
		mira.submit("\n\n/me is not a command\n", in: mira.publicChat)
		try await wait { all.allSatisfy { self.stored($0).last?.content.text == "/me is not a command" } }
		mira.submit("/me waves\nand leaves\n", in: mira.publicChat)
		try await wait { all.allSatisfy { self.stored($0).last?.plainText == "Mira waves\nand leaves" } }
		try await say(FormattedText(received: "one\ntwo", style: "number:0,3 number:4,3"), as: mira, to: all)
		XCTAssertEqual(stored(alex).last?.content.text.lines.map(\.number), [1, 2])

		// More than the server takes at once.
		mira.submit(FormattedText((1...250).map { "Line \($0)" }.joined(separator: "\n") + "\n\n"), in: mira.publicChat)
		try await wait { all.allSatisfy { self.stored($0).last?.content.text.string.hasSuffix("Line 250") == true } }
		XCTAssertEqual(stored(alex).suffix(3).map { $0.content.text.lines.count }, [100, 100, 50])

		mira.publicChat.edit(try line("two", in: mira))
		mira.submit("three\nfour\n", in: mira.publicChat)
		try await wait { all.allSatisfy { session in self.stored(session).contains { $0.plainText == "Mira: three\nfour (edited)" } } }

		// A text with too many lines stays in the field.
		mira.publicChat.edit(try line("three", in: mira))
		mira.submit(FormattedText(String(repeating: "x\n", count: 100) + "x"), in: mira.publicChat)
		try await wait { self.alerts.current != nil }
		XCTAssertEqual(alerts.failure?.title.contains("Content Refused"), true)
		XCTAssertNotNil(mira.publicChat.editing)
		alerts.dismiss()

		// A private chat has the same lines.
		alex.startPrivateChat(with: try XCTUnwrap(alex.publicChat.people.first { $0.nick == "Mira" }))
		try await wait { mira.invitations.count == 1 }
		mira.accept(mira.invitations[0])
		try await wait { alex.privateChats.first?.people.count == 2 && mira.privateChats.first?.people.count == 2 }
		alex.submit("a\nb", in: alex.privateChats[0])
		try await wait { mira.privateChats[0].transcript.entries.last?.plainText == "Alex: a\nb" }
		XCTAssertNil(alerts.current)
	}

	// MARK: - Replies

	private func answer(_ text: String, with reply: FormattedText, as session: Session, to sessions: [Session]) async throws {
		session.publicChat.answer(try line(text, in: session))
		XCTAssertNotNil(session.publicChat.answered)
		try await say(reply, as: session, to: sessions)
		XCTAssertNil(session.publicChat.answered)
	}

	func testReplies() async throws {
		let server = try await startServer(.wired)
		let all = try await logInAll(to: server)
		let (alex, mira, noor) = (all[0], all[1], all[2])
		var reports: [String] = []

		func quotes(of text: String) throws -> [Transcript.Quote?] { try all.map { try line(text, in: $0).quote } }

		mira.report = { kind, text, _ in reports.append("\(kind): \(text)") }
		try await say("Who has\nthe map?", as: mira, to: all)
		try await say("Not me", as: noor, to: all)
		try await answer("the map", with: "I have it", as: alex, to: all)
		XCTAssertEqual(try quotes(of: "I have it"), [false, true, false].map { .text("Who has the map?", by: "Mira", isOwn: $0) })
		XCTAssertNil(try line("Not me", in: alex).answeredNumber)

		// Whoever is answered gets to know it like about a highlighted word.
		XCTAssertEqual(reports, ["chat: Noor: Not me", "highlight: Alex: I have it"])

		// Actions and guests can answer as well, also something that is an answer or a topic itself.
		noor.publicChat.answer(try line("I have it", in: noor))
		noor.submit("/me is happy", in: noor.publicChat)
		try await wait { all.allSatisfy { self.stored($0).last?.plainText == "Noor is happy" } }
		XCTAssertEqual(try line("is happy", in: mira).quote, .text("I have it", by: "Alex", isOwn: false))
		alex.setTopic("Friday", of: alex.publicChat)
		try await wait { all.allSatisfy { self.stored($0).last?.plainText.contains("Friday") == true } }
		try await answer("Friday", with: "Fine", as: mira, to: all)
		XCTAssertEqual(try line("Fine", in: noor).quote, .text("Alex has set the topic “Friday”", by: nil, isOwn: false))

		// A change is also seen above the answers. The text of a command doesn't answer.
		mira.publicChat.edit(try line("the map", in: mira))
		mira.submit("Who has a map?", in: mira.publicChat)
		try await wait { try! quotes(of: "I have it").allSatisfy { if case .text("Who has a map?", _, _) = $0 { true } else { false } } }
		noor.publicChat.answer(try line("I have it", in: noor))
		noor.submit("/status Here", in: noor.publicChat)
		XCTAssertNotNil(noor.publicChat.answered)
		noor.publicChat.endAnswering()

		// What was answered leaves its place, until the answer is gone.
		noor.publicChat.answer(try line("a map", in: noor))
		mira.delete(try line("a map", in: mira))
		try await wait { try! quotes(of: "I have it") == [.deleted, .deleted, .deleted] }
		XCTAssertEqual(noor.publicChat.answered?.quote, .deleted)
		try await say("Me, too", as: noor, to: all)
		XCTAssertEqual(try line("Me, too", in: mira).quote, .deleted)
		XCTAssertFalse(alex.canDelete(try line("This line was deleted", in: alex), in: alex.publicChat))

		// Those who come later see the same.
		let zoe = try await logIn("Zoe", to: server)

		try await wait { self.stored(zoe).count == self.stored(alex).count }
		XCTAssertEqual(stored(zoe).map(\.quote), stored(alex).map(\.quote).map { quote in
			if case .text(let text, let nick, _) = quote { .text(text, by: nick, isOwn: false) } else { quote }
		})
		noor.delete(try line("Me, too", in: noor))
		alex.delete(try line("is happy", in: alex))
		try await wait { self.stored(alex).filter(\.isPlaceholder).count == 1 && !self.stored(alex).contains { $0.plainText == "Noor is happy" } }
		alex.delete(try line("I have it", in: alex))
		try await wait { all.allSatisfy { session in !self.stored(session).contains { $0.isPlaceholder } } }

		// The line can be gone before the answer arrives.
		noor.publicChat.answer(try line("Fine", in: noor))
		mira.delete(try line("Fine", in: mira))
		try await wait { noor.publicChat.answered == nil }
		XCTAssertNil(alerts.current)
	}

	/// The answered line is loaded if the user asks for it, however old it is, and only what the user may see.
	func testOlderAnsweredLine() async throws {
		let server = try await startServer(.wired)
		let all = try await logInAll(to: server)
		let (alex, mira) = (all[0], all[1])

		try await say("The first line", as: alex, to: all)

		for number in 1...700 {
			mira.submit(FormattedText("Line \(number)."), in: mira.publicChat)
		}

		try await wait { self.stored(alex).count == 701 }
		try await answer("The first line", with: "An answer", as: alex, to: all)

		let zoe = try await logIn("Zoe", to: server), other = try await logIn("Mira 2", to: server, login: "mira")

		_ = openWindow(NSHostingView(rootView: Transcription(chat: other.publicChat)), width: 500, height: 400)
		try await wait { !self.stored(zoe).isEmpty && !self.stored(other).isEmpty }
		XCTAssertEqual(try line("An answer", in: zoe).quote, .missing)
		XCTAssertEqual(try line("An answer", in: other).quote, .notLoaded)

		let count = stored(other).count
		let textView = other.publicChat.transcriptController.textView

		try await wait { textView.string.contains("Answers an older line") }

		let quote = (textView.string as NSString).range(of: "Answers an older line")

		XCTAssertLessThan(count, 600)
		XCTAssertFalse(other.publicChat.transcriptController.click(at: quote.location - 4))
		XCTAssertTrue(other.publicChat.transcriptController.click(at: quote.location))
		XCTAssertTrue(other.publicChat.isSearchingLine)
		try await wait { !other.publicChat.isSearchingLine && self.stored(other).count == 702 }
		XCTAssertEqual(try line("An answer", in: other).quote, .text("The first line", by: "Alex", isOwn: false))
		try await wait {
			textView.visibleCharacters.map { (textView.string as NSString).substring(with: $0).contains("The first line") } == true
		}
		XCTAssertNil(alerts.current)
	}

	/// Servers with an older version, or whose chat is not stored.
	func testRepliesOfOtherServers() async throws {
		for (agreement, history, isPossible) in [("change=1", 3600, false), ("change=2", 3600, true), ("change=2", 0, false), ("change=3", 3600, false)] {
			let server = try await startServer(.scripted)
			var commands: [String] = []
			let answers = server.answer(agreement: "x1 draft=1 entries=1 \(agreement)",
				parameters: "protocol=1.2 command=262144 text=65536 store=A history=\(history)") { command in
				commands.append(command)

				return []
			}

			defer { answers.cancel() }

			let session = try await logIn("Alex", to: server), chat = session.publicChat

			try server.send("300 1|9|Hello|id=7|time=2026-12-24T12:00:00+01:00|reply=5")
			try await wait { self.stored(session).count == 1 }

			let line = stored(session)[0]

			XCTAssertEqual(session.canAnswer(line, in: chat), isPossible, agreement)
			chat.answer(line)
			session.submit("Yes", in: chat)
			try await wait { commands.last?.hasPrefix("SAY") == true }
			XCTAssertEqual(commands.last, isPossible ? "SAY 1|Yes|reply=7" : "SAY 1|Yes")
			session.close()
		}
	}

	// MARK: - Reactions

	private func summary(_ session: Session, _ text: String) -> String? {
		stored(session).last { $0.plainText.contains(text) }?.reactions.map { "\($0.emoji)\($0.count)\($0.isOwn ? "!" : "")" }.joined(separator: " ")
	}

	/// Nothing answers a line that the user has removed, and an older answered line can't be shown.
	func testReplyAfterClearing() async throws {
		let server = try await startServer(.wired)
		let all = try await logInAll(to: server)
		let (alex, mira) = (all[0], all[1])

		try await say("Hello", as: mira, to: all)
		alex.publicChat.answer(try line("Hello", in: alex))
		alex.submit("/clear", in: alex.publicChat)
		XCTAssertNil(alex.publicChat.answered)
		mira.publicChat.answer(try line("Hello", in: mira))
		mira.submit("Myself", in: mira.publicChat)
		try await wait { self.stored(alex).count == 1 }
		XCTAssertEqual(stored(alex)[0].item.quote, .missing)
	}

	func testReactions() async throws {
		let server = try await startServer(.wired)
		let all = try await logInAll(to: server)
		let (alex, mira, noor) = (all[0], all[1], all[2])
		var reports: [String] = []

		for session in all {
			session.report = { kind, text, _ in reports.append("\(kind): \(text)") }
		}

		try await say("Hello", as: mira, to: all)
		reports = []

		let number = try XCTUnwrap(line("Hello", in: alex).number)

		XCTAssertTrue(alex.canReact(to: number))
		// Guests only see them.
		XCTAssertFalse(noor.canReact(to: number))
		XCTAssertTrue(noor.hasReactions)

		alex.react(with: "👍", to: number)
		// A second click before the answer does nothing.
		alex.react(with: "👍", to: number)
		try await wait { all.map { self.summary($0, "Hello") } == ["👍1!", "👍1", "👍1"] }
		mira.react(with: "👍", to: number)
		mira.react(with: "🦉", to: number)
		try await wait { all.map { self.summary($0, "Hello") } == ["👍2! 🦉1", "👍2! 🦉1!", "👍2 🦉1"] }

		// They stay when the text changes, and tell nobody.
		mira.publicChat.edit(try line("Hello", in: mira))
		mira.submit("Hello all", in: mira.publicChat)
		try await wait { all.allSatisfy { self.stored($0).last?.content.text == "Hello all" } }
		XCTAssertEqual(summary(noor, "Hello all"), "👍2 🦉1")
		XCTAssertEqual(reports, [])

		let list = ReactorList()

		try await list.load(number, from: noor)
		XCTAssertEqual(list.reactors?.map(\.emoji), ["👍", "🦉"])
		XCTAssertEqual(list.reactors?.map(\.nicks), [["Alex", "Mira"], ["Mira"]])

		// Those who come later see them as well.
		let zoe = try await logIn("Zoe", to: server, login: "mira")

		try await wait { self.summary(zoe, "Hello all") == "👍2! 🦉1!" }
		zoe.react(with: "👍", to: number)
		try await wait { all.map { self.summary($0, "Hello all") } == ["👍1! 🦉1", "👍1 🦉1!", "👍1 🦉1"] }

		// The server takes only some of each user.
		for emoji in ["😀", "😁", "😂"] {
			alex.react(with: emoji, to: number)
		}

		try await wait { try! self.line("Hello all", in: alex).reactions.count == 5 }
		XCTAssertNil(alerts.current)
		XCTAssertTrue(alex.hasRoomForReaction(to: number))
		alex.react(with: "🤣", to: number)
		try await wait { self.alerts.current != nil }
		XCTAssertEqual(alerts.failure?.title.contains(TooManyReactions().localizedDescription), true)
		alerts.dismiss()

		// And only some different ones of all together.
		try await server.order("account una react=1")
		try await server.order("account ida react=1")

		let una = try await logIn("Una", to: server, login: "una"), ida = try await logIn("Ida", to: server, login: "ida")

		try await wait { [una, ida].allSatisfy { $0.canReact(to: number) } }

		for emoji in ["🤣", "😃", "😄"] {
			mira.react(with: emoji, to: number)
		}

		for emoji in ["😅", "😆", "😉", "😊"] {
			una.react(with: emoji, to: number)
		}

		try await wait { [noor, ida].allSatisfy { try! self.line("Hello all", in: $0).reactions.count == 12 } }
		XCTAssertFalse(ida.hasRoomForReaction(to: number))
		ida.react(with: "🦉", to: number)
		try await wait { try! self.line("Hello all", in: noor).reactions[1].count == 2 }
		alex.react(with: "no", to: number)
		XCTAssertNil(alerts.current)

		// Nothing is left of them when only the place is kept.
		try await answer("Hello all", with: "Hi", as: noor, to: all)
		mira.delete(try line("Hello all", in: mira))
		try await wait { self.stored(alex).first?.isPlaceholder == true }
		XCTAssertEqual(stored(alex)[0].reactions, [])
		XCTAssertFalse(alex.canReact(to: number))

		// The right can go.
		let answer = try XCTUnwrap(line("Hi", in: mira).number)

		XCTAssertTrue(mira.canReact(to: answer))
		try await server.order("account mira react=0")
		try await wait { !mira.canReact(to: answer) }
		XCTAssertNil(alerts.current)
	}

	// MARK: - Other servers

	/// What is sent depends on what the server says.
	func testLinesOfOtherServers() async throws {
		for (agreement, parameters, expected) in [
			("x1 draft=1 entries=1", "", ["SAY 1|one", "SAY 1|two", "SAY 1|three"]),
			("x1 draft=1 entries=1", " lines=2", ["SAY 1|one", "SAY 1|two\nthree"]),
			("x1 draft=1", " lines=100", ["SAY 1|one\n\ntwo\nthree"]),
			(nil, "", ["SAY 1|one\n\ntwo\nthree"]),
		] as [(String?, String, [String])] {
			let server = try await startServer(.scripted)
			var commands: [String] = []
			let answers = server.answer(agreement: agreement, parameters: "protocol=1.2 command=262144 text=65536" + parameters) { command in
				commands.append(command)

				return []
			}

			defer { answers.cancel() }

			let session = try await logIn("Alex", to: server)

			session.submit("one\n\ntwo\nthree", in: session.publicChat)
			try await wait { commands.filter { $0.hasPrefix("SAY") }.count == expected.count }
			XCTAssertEqual(commands.filter { $0.hasPrefix("SAY") }, expected)
			XCTAssertEqual(session.takesLinesInChat, parameters == " lines=2")
			session.close()
		}
	}
}

/// The same with the script that other tests use, so that both behave the same.
final class SimulatedEntryTests: EntryTests {
	override class var serverVersion: TestServer.Version { .simulated }
}
