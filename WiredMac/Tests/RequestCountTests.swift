import SwiftUI
import XCTest

@testable import WiredMacKit

/// How often a server is asked. Its messages must not make the client ask the same again, as the server limits that.
final class RequestCountTests: ViewTestCase {
	private static let agreement = "x1 draft=1 entries=1 change=2 account=2 boards=1 page=1 profile=1 files=1"
	private static let rights = "602 " + Array(repeating: "1", count: 18).joined(separator: "|") + "|0|0|0|0|1|approve-accounts=1|answer-pages=1|read-connects=1|react=1"
	private static let active = "304 9|0|1|0|Alex|", idle = "304 9|1|1|0|Alex|"

	private static func parameters(store: String) -> String {
		"protocol=1.2 command=262144 text=65536 store=\(store) history=3600 reactions=12 register=approval image-size=49152"
	}

	private static func application(_ code: Int, _ login: String) -> String {
		"\(code) \(login)|2026-12-24T12:00:00+01:00|Hello"
	}

	/// Logs in somebody with all rights. What `answers` has for a command comes before its end. `count` tells how often it has come.
	private func logIn(answering answers: @escaping (String) -> [String] = { _ in [] }) async throws -> (server: TestServer, session: Session, count: (String) -> Int) {
		let server = try await startServer(.scripted)
		var commands: [String] = []
		let work = server.answer(agreement: Self.agreement, parameters: Self.parameters(store: "A")) { command in
			let name = String(command.prefix { $0 != " " })

			commands.append(name)

			return answers(name)
		}

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server)

		try server.send(Self.rights)
		try await wait { session.canDecideApplications && !session.applications.isLoading && !session.pages.isLoading && !session.newFiles.isLoading && session.boards.isLoaded }
		try await session.perform([.ping])

		return (server, session, { name in commands.count { $0 == name } })
	}

	/// Those who apply while the list is on its way are not asked for once more, and not forgotten.
	func testApplicationsInBetween() async throws {
		let new = (1...50).map { "new\($0)" }
		let (_, session, count) = try await logIn { command in
			command == "APPLICATIONS" ? new.map { Self.application(641, $0) } + [Self.application(640, "first"), Self.application(640, "new1")] : []
		}

		XCTAssertEqual(count("APPLICATIONS"), 1)
		XCTAssertEqual(session.applications.list.map(\.login), ["first"] + new)
		session.applications.load()
		try await wait { !session.applications.isLoading }
		try await session.perform([.ping])
		XCTAssertEqual(count("APPLICATIONS"), 2)
		XCTAssertEqual(session.applications.list.map(\.login), ["first"] + new)
	}

	/// The panel follows what others do without asking again.
	func testReactionsInBetween() async throws {
		let (server, session, count) = try await logIn { command in
			// Somebody takes a reaction back before the list, which doesn't have it, and somebody gives one after it.
			command == "REACTIONS" ? ["355 7|👍|0|Noor|noor|1", "355 7|👍|1|Mira|mira|1", "355 7|👍|1|Zoe|zoe|2", "355 7|👍|0|Mira|mira|1"] : []
		}

		try server.send("300 1|9|Hello|id=7|time=2026-12-24T12:00:00+01:00")
		try server.send("355 7|👍|1|Noor|noor|1")
		try await wait { session.reactions(to: 7).count == 1 }

		let list = ReactorList()

		try await list.load(7, from: session)
		XCTAssertEqual(list.reactors?.map(\.nicks), [["Zoe"]])
		XCTAssertEqual(count("REACTIONS"), 1)
		_ = openWindow(NSHostingView(rootView: ReactionPanel(session: session, number: 7) { _ in }), width: 300, height: 200)
		try await wait { count("REACTIONS") == 2 }

		for number in 1...50 {
			try server.send("355 7|👍|1|User \(number)|user\(number)|\(number + 1)")
			try await wait { session.reactions(to: 7).first?.count == number + 1 }
		}

		try server.send("355 7|🎉|1|Mira|mira|1")
		try server.send("355 7|👍|0|Zoe|zoe|50")
		try await wait { session.reactions(to: 7).map(\.count) == [50, 1] }
		try await session.perform([.ping])
		XCTAssertEqual(count("REACTIONS"), 2)
		XCTAssertEqual(list.reactors?.map(\.nicks), [(1...50).map { "User \($0)" }, ["Mira"]])
	}

	/// A server can limit how many different ones each user gives, which only its answer tells.
	func testRefusedReaction() async throws {
		let (server, session, count) = try await logIn { $0 == "REACT" ? ["542 Refused"] : [] }

		try server.send("300 1|9|Hello|id=7|time=2026-12-24T12:00:00+01:00")
		try await wait { session.canReact(to: 7) }
		session.react(with: "👍", to: 7)
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.title, "Harbor: Reaction Not Possible")
		XCTAssertEqual(count("REACT"), 1)
	}

	/// Whoever is idle and loads a list is active again because of that, which is no reason to load it once more.
	func testListsForIdleUser() async throws {
		let (server, session, count) = try await logIn { command in
			["APPLICATIONS", "PAGES", "CONNECTS"].contains(command) ? [Self.active] : []
		}
		let model = try makeModel(bookmarks: [])

		_ = openWindow(NSHostingView(rootView: ConnectsView(model: model, session: session, connects: session.connects)), width: 500, height: 300)
		try await wait { count("CONNECTS") == 1 && !session.connects.isLoading }

		for (command, load) in [("APPLICATIONS", session.applications.load), ("PAGES", session.pages.load), ("CONNECTS", session.connects.load)] {
			try server.send(Self.idle)
			try await wait { session.isIdle }

			let old = count(command)

			load()
			try await wait { !session.isIdle }
			try await wait { !session.applications.isLoading && !session.pages.isLoading && !session.connects.isLoading }
			// The view hears about it a little later.
			try await Task.sleep(for: .milliseconds(100))
			try await session.perform([.ping])
			XCTAssertEqual(count(command), old + 1, command)
		}
	}

	/// With other data, all numbers mean something else, also those that are lower than before.
	func testOtherData() async throws {
		var number = 900
		let (server, session, count) = try await logIn { command in
			command == "NEWFILES" ? ["420 /a.txt|0|5|2026-12-24T12:00:00+01:00|2026-12-24T12:00:00+01:00|id=\(number)|found=2099-01-01T12:00:00+01:00"] : []
		}
		let newFiles = session.newFiles

		// The server doesn't tell the last visit, and at the first one nothing is new.
		XCTAssertEqual(newFiles.rows.map(\.id), ["/a.txt"])
		XCTAssertEqual(newFiles.period, .month)

		let commands = ["NEWFILES", "BOARDS", "PAGES"], old = commands.map(count)

		try server.send("210 \(Self.agreement)|\(Self.parameters(store: "A"))")
		try await session.perform([.ping])
		XCTAssertEqual(commands.map(count), old)
		number = 3
		try server.send("210 \(Self.agreement)|\(Self.parameters(store: "B"))")
		try await wait { commands.map(count) == old.map { $0 + 1 } && !newFiles.isLoading && !session.pages.isLoading && session.boards.isLoaded }
		XCTAssertEqual(newFiles.shownFiles.map(\.number), [3])
		XCTAssertEqual(newFiles.period, .month)
		XCTAssertNil(newFiles.lastVisit)
	}

	/// The server gets other data while it lists the old one. The list for an idle user stays empty until that one is back.
	func testOtherDataInBetween() async throws {
		let times = "2026-12-24T12:00:00+01:00"
		var isChanging = false, number = 900
		let (server, session, count) = try await logIn { command in
			let change = isChanging && ["PAGES", "CODES"].contains(command) ? ["210 \(Self.agreement)|\(Self.parameters(store: command))"] : []

			return switch command {
			case "PAGES": change + ["380 \(number)|\(times)|Zoe|zoe|Hello"]
			case "CODES": change + ["630 \(number)|alex|\(times)|2099-01-01T12:00:00+01:00"]
			default: []
			}
		}
		let pages = session.pages, codes = session.codes

		try await wait { pages.list.map(\.id) == [900] && codes.list.map(\.id) == [900] }
		pages.isShown = true
		pages.selection = [900]
		codes.selection = [900]
		pages.deletion = pages.list
		codes.deletion = codes.list
		try server.send(Self.idle)
		try await wait { session.isIdle }
		isChanging = true

		for (command, load) in [("PAGES", pages.load), ("CODES", codes.load)] {
			let old = count(command)

			load()
			try await wait { count(command) == old + 1 }
			try await session.perform([.ping])
			XCTAssertEqual([pages.list.count, codes.list.count], [0, 0])
			XCTAssertFalse(pages.isLoading || codes.isLoading)
		}

		XCTAssertTrue(pages.selection.isEmpty && codes.selection.isEmpty)
		XCTAssertTrue(pages.deletion == nil && codes.deletion == nil)

		let old = [count("PAGES"), count("CODES")]

		(isChanging, number) = (false, 3)
		pages.isShown = false
		try server.send(Self.active)
		try await wait { pages.list.map(\.id) == [3] && codes.list.map(\.id) == [3] }
		XCTAssertEqual([count("PAGES"), count("CODES")], old.map { $0 + 1 })
		// The number of the old page doesn't count.
		XCTAssertEqual(pages.unreadCount, 1)
	}
}
