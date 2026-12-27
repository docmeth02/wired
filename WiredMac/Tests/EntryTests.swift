import XCTest

@testable import WiredMacKit

/// Several lines, replies and reactions in the stored chat, as several users see them at the same time.
class EntryTests: ServerTestCase {
	override class var serverVersion: TestServer.Version { .simulated }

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
