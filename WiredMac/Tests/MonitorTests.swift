import XCTest
@testable import WiredMacKit

/// Answers like a server that shows what its users are doing, and its bans.
@MainActor
final class ScriptedMonitor {
	static let agreement = "x1 draft=1 rights=1 monitor=1"
	static let people = ["302 1|10|1|0|0|Mira|mira|||||member=1|extended=1", "302 1|11|0|0|0|Guest of Honor|guest|||||member=0|extended=0"]

	private(set) var asked: [String] = []
	var users: [String]
	var bans: [String]
	var end = "0"
	/// Whether the server says that it has banned somebody.
	var banned: Int?
	/// The errors for the next commands.
	var refusals: [String] = []

	init() {
		func date(_ seconds: Double) -> String { Date.now.addingTimeInterval(seconds).protocolString }

		users = [
			"660 9|\(date(-7300))|\(date(-2))|Wired Classic/2.1 (macOS; 27.0; arm64)",
			"661 9|0|/Music/Harbor at night.aiff|40000000|state=running|transferred=10000000|speed=2500000",
			"660 10|\(date(-300_000))|\(date(-4000))|Wired/1.4.2 (Linux; 6.1; x86_64)",
			"661 10|1|/Uploads/Lighthouse.tiff|9000000|state=queued|position=3",
			"661 10|0|/Movies/A very long name of a movie about ships and the people who work on them.mov|900000000|state=waiting",
			"660 11|\(date(-60))|\(date(-60))|iWired",
			// Nobody knows who this is yet.
			"660 99|\(date(-1))|\(date(-1))|Wired",
		]
		bans = [
			"662 4|\(date(-600))|\(date(1200))|user=guest|user-nick=Barnacle|member=0|nick=Alex|login=alex|reason=Flooding the chat|ip=192.0.2.7",
			"662 7|\(date(-60))|\(date(2_500_000))|user=quentin|user-nick=Quentin|member=1|nick=Mira|login=mira|reason=",
		]
		end = "0|since=\(date(-1_000_000))|logins=340|downloads=52|uploads=8|sent=12000000000|received=300000000"
	}

	func answer(_ command: String) -> [String] {
		let name = command.prefix { $0 != " " }

		guard ["MONITOR", "BANS", "BAN", "LIFTBAN"].contains(name) else { return [] }

		asked.append(command)

		if !refusals.isEmpty { return ["211 \(refusals.removeFirst())"] }

		switch name {
		case "MONITOR": return users + ["211 \(end)"]
		case "BANS": return bans
		case "BAN": return ["211 0" + (banned.map { "|banned=\($0)" } ?? "")]
		default:
			let count = bans.count

			bans.removeAll { $0.hasPrefix("662 \(command.dropFirst(8))|") }

			return bans.count == count ? ["540 Not Found"] : []
		}
	}
}

/// Who is doing what, and who is banned.
final class MonitorTests: ServerTestCase {
	private var server: TestServer!
	/// Its times are those of the beginning of the test.
	private lazy var script = ScriptedMonitor()

	private func logIn() async throws -> Session {
		server = try await startServer(.scripted)

		let work = server.answer(agreement: ScriptedMonitor.agreement) { [script] in script.answer($0) }

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server)

		try ScriptedMonitor.people.forEach(server.send)
		try await wait { session.publicChat.people.count == 3 }

		return session
	}

	private func setPrivileges(_ flags: String) throws {
		try server.send("602 \(flags)|0|0|0|0|1")
	}

	func testUsers() async throws {
		let session = try await logIn(), monitor = session.monitor

		XCTAssertTrue(session.has(.monitor))
		XCTAssertEqual(monitor.parts, [.users, .bans])
		monitor.isShown = true
		try await wait { monitor.date != nil }
		XCTAssertEqual(monitor.rows.map(\.person.nick), ["Alex", "Guest of Honor", "Mira"])
		XCTAssertEqual(monitor.rows[0].transfers.map(\.state), [.running(transferred: 10_000_000, speed: 2_500_000)])
		XCTAssertEqual(monitor.rows[2].transfers.map(\.state), [.queued(3), .waiting])
		XCTAssertEqual(monitor.rows[2].transfers.map(\.isUpload), [true, false])
		XCTAssertEqual(monitor.totals?.logins, 340)
		XCTAssertEqual(monitor.totals?.sent, 12_000_000_000)
	}

	/// The server is asked again only while the page can be seen, and not more often than it wants.
	func testRefreshing() async throws {
		let session = try await logIn(), monitor = session.monitor

		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(script.asked, [])
		monitor.isShown = true
		try await wait { self.script.asked.count == 2 }
		script.users = []
		try await wait { monitor.rows.isEmpty }

		let count = script.asked.count

		XCTAssertLessThanOrEqual(count, 3)
		monitor.isShown = false
		try await Task.sleep(for: .seconds(4))
		XCTAssertEqual(script.asked.count, count)
	}

	func testTooManyRequests() async throws {
		let session = try await logIn(), monitor = session.monitor

		script.refusals = ["541|retry=2"]
		monitor.isShown = true
		try await wait { self.script.asked.count == 1 }
		try await Task.sleep(for: .seconds(1))
		XCTAssertEqual(script.asked.count, 1)
		XCTAssertNil(monitor.date)
		try await wait { monitor.date != nil }
		XCTAssertNil(alerts.current)
	}

	/// The page goes on after errors, of which only the first in a row is told, and says that it is not current.
	func testErrors() async throws {
		let session = try await logIn(), monitor = session.monitor, refresher = monitor.refresher

		refresher.failureDelays = [.milliseconds(300), .milliseconds(600)]
		script.refusals = ["500", "500", "500"]
		monitor.isShown = true
		try await wait { self.alerts.current != nil }
		alerts.dismiss()
		XCTAssertTrue(refresher.hasFailed)
		XCTAssertNil(refresher.lastSuccess)
		XCTAssertFalse(monitor.isLoading)
		try await wait { monitor.rows.count == 3 }
		XCTAssertEqual(script.asked.count, 4)
		XCTAssertFalse(refresher.hasFailed)
		XCTAssertNotNil(refresher.lastSuccess)
		XCTAssertNil(alerts.current)

		// The next one is the first again. What was there stays.
		script.refusals = ["500"]
		try await wait { refresher.hasFailed }
		XCTAssertNotNil(alerts.current)
		XCTAssertEqual(monitor.rows.count, 3)
		alerts.dismiss()
		try await wait { !refresher.hasFailed }

		// Being asked to wait is no reason for an alert, but the page stands still.
		script.refusals = ["541|retry=1"]
		try await wait { refresher.hasFailed }
		try await wait { !refresher.hasFailed }
		XCTAssertNil(alerts.current)
	}

	/// Asking again doesn't help until the rights change.
	func testMissingPermission() async throws {
		let session = try await logIn(), monitor = session.monitor

		monitor.refresher.failureDelays = [.milliseconds(50)]
		script.refusals = ["516", "516"]
		monitor.isShown = true
		try await wait { self.alerts.current != nil }
		try await Task.sleep(for: .milliseconds(500))
		XCTAssertEqual(script.asked.count, 1)
		alerts.dismiss()

		// Nothing is left of it.
		try setPrivileges(Array(repeating: "0", count: 18).joined(separator: "|"))
		try await wait { !session.has(.monitor) }
		XCTAssertFalse(monitor.refresher.hasFailed)
		script.refusals = []
		try setPrivileges(Array(repeating: "1", count: 18).joined(separator: "|"))
		try await wait { monitor.rows.count == 3 }
	}

	/// Those that have gone can't be selected any more.
	func testSelection() async throws {
		let session = try await logIn(), monitor = session.monitor

		monitor.isShown = true
		try await wait { monitor.rows.count == 3 }
		monitor.selection = 10
		monitor.load()
		try await wait { !monitor.isLoading }
		XCTAssertEqual(monitor.selection, 10)
		script.users.removeAll { $0.contains(" 10|") }
		monitor.load()
		try await wait { monitor.rows.count == 2 }
		XCTAssertNil(monitor.selection)

		monitor.part = .bans
		try await wait { monitor.bans.count == 2 }
		monitor.selectedBan = 4
		script.bans.removeFirst()
		monitor.load()
		try await wait { monitor.bans.count == 1 }
		XCTAssertNil(monitor.selectedBan)
		monitor.selectedBan = 7
		monitor.load()
		try await wait { !monitor.isLoading }
		XCTAssertEqual(monitor.selectedBan, 7)
	}

	/// An answer can't have more than there are users, and only a part of the transfers of each.
	func testLongAnswers() async throws {
		let session = try await logIn(), monitor = session.monitor
		let transfer = script.users[1]

		script.users += Array(repeating: script.users[0], count: 500) + Array(repeating: transfer, count: 500)
			+ (1000..<1500).map { transfer.replacing("661 9|", with: "661 \($0)|") }
		monitor.isShown = true
		try await wait { monitor.date != nil }
		XCTAssertEqual(monitor.rows.count, 3)
		XCTAssertEqual(monitor.rows[0].transfers.count, 100)
	}

	func testBans() async throws {
		let session = try await logIn(), monitor = session.monitor

		monitor.isShown = true
		monitor.part = .bans
		try await wait { monitor.bans.count == 2 }
		XCTAssertEqual(monitor.bans.map(\.id), [7, 4])

		let ban = monitor.bans[1]

		XCTAssertEqual([ban.login, ban.nick, ban.bannedByLogin, ban.bannedByNick, ban.reason, ban.address],
			["guest", "Barnacle", "alex", "Alex", "Flooding the chat", "192.0.2.7"])
		XCTAssertEqual(ban.isMember, false)
		XCTAssertEqual(monitor.timeLeft(of: ban), 1200, accuracy: 10)

		monitor.lift(ban)
		try await wait { monitor.bans.map(\.id) == [7] }
		XCTAssertTrue(script.asked.contains("LIFTBAN 4"))

		// It has ended meanwhile, which is what the user wanted.
		monitor.lift(ban)
		try await wait { self.script.asked.filter { $0 == "LIFTBAN 4" }.count == 2 }
		try await wait { self.script.asked.last == "BANS" }
		XCTAssertNil(alerts.current)

		script.refusals = ["500"]
		monitor.lift(monitor.bans[0])
		try await wait { self.alerts.current != nil }
		XCTAssertEqual(monitor.bans.map(\.id), [7])
	}

	/// The user learns that somebody with the same address was only disconnected, if the server says so.
	func testBanOfOwnAddress() async throws {
		let session = try await logIn()
		let mira = try XCTUnwrap(session.publicChat.people.first { $0.nick == "Mira" })

		for banned in [nil, 1] {
			script.banned = banned
			session.ban(mira, reason: "Flooding the chat")
			try await wait { self.script.asked.count == (banned == nil ? 1 : 2) }
			try await Task.sleep(for: .milliseconds(200))
			XCTAssertNil(alerts.current)
		}

		XCTAssertEqual(script.asked.last, "BAN 10|Flooding the chat")
		script.banned = 0
		session.ban(mira, reason: "")
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.title, "Harbor: Nobody Was Banned")
		XCTAssertEqual(alerts.failure?.message.contains("Mira"), true)
		alerts.dismiss()
		script.refusals = ["515"]
		session.ban(mira, reason: "")
		try await wait { self.alerts.failure?.title == "Harbor: Cannot Be Disconnected" }
	}

	/// The page and its parts come and go with the privileges.
	func testPrivileges() async throws {
		let session = try await logIn(), monitor = session.monitor
		var info = Array(repeating: "0", count: 18), ban = info

		info[0] = "1"
		ban[16] = "1"
		monitor.isShown = true
		monitor.part = .bans
		try await wait { monitor.bans.count == 2 }

		try setPrivileges(info.joined(separator: "|"))
		try await wait { monitor.parts == [.users] }
		XCTAssertEqual(monitor.part, .users)
		XCTAssertTrue(monitor.bans.isEmpty)
		try await wait { monitor.rows.count == 3 }

		try setPrivileges(ban.joined(separator: "|"))
		try await wait { monitor.parts == [.bans] }
		XCTAssertTrue(monitor.rows.isEmpty)
		XCTAssertNil(monitor.totals)

		try setPrivileges(Array(repeating: "0", count: 18).joined(separator: "|"))
		try await wait { !session.has(.monitor) }
		XCTAssertTrue(monitor.bans.isEmpty)
		XCTAssertFalse(monitor.canLoad)
		XCTAssertNil(alerts.current)
	}

	func testServersWithoutMonitor() async throws {
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: "x1 draft=1 rights=1")

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		XCTAssertFalse(session.has(.monitor))
		session.monitor.isShown = true
		XCTAssertFalse(session.monitor.isLoading)
	}
}

/// The same with the server itself.
final class ServerMonitorTests: ServerTestCase {
	func testMonitor() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), monitor = session.monitor
		let guest = try await logIn("Barnacle", to: server)

		XCTAssertEqual(guest.monitor.parts, [.users])
		try await wait { session.publicChat.people.count == 2 }
		monitor.isShown = true
		try await wait { monitor.rows.count == 2 }
		XCTAssertEqual(monitor.rows.map(\.person.nick), ["Alex", "Barnacle"])
		XCTAssertTrue(monitor.rows.allSatisfy { $0.activity.loginDate != nil && $0.activity.activeDate != nil && !$0.activity.clientVersion.isEmpty })
		XCTAssertGreaterThanOrEqual(try XCTUnwrap(monitor.totals?.logins), 2)

		monitor.part = .bans
		try await wait { monitor.date != nil }
		XCTAssertTrue(monitor.bans.isEmpty)
		XCTAssertNil(alerts.current)
	}

	/// One that runs, one whose client doesn't connect, and some that have to wait for them. After ten seconds, the server
	/// gives up the one that doesn't connect and the next takes its place, so there are enough for a slow computer. A
	/// download ends for the server when the rest is in the buffers of the system, so it is larger than they can get.
	func testTransfers() async throws {
		let server = try await startServer(.proxied, version: .extended)
		let path = await server.nextLine()
		let folder = URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory)
		let session = try await logIn("Alex", to: server, login: "admin"), monitor = session.monitor
		var account: UserAccount?

		session.settings.downloadFolder = try makeFolder("Downloads")

		let others = (1...8).map { "/\($0)" }

		let size: UInt64 = 200_000_000

		for name in ["/one"] + others {
			let file = folder.appending(path: name)

			// They take no space on the disk.
			try Data().write(to: file)
			try FileHandle(forWritingTo: file).truncate(atOffset: size)
		}

		try await session.perform([.readUser("admin")]) { message in
			if case .userAccount(let user) = message { account = user }
		}

		account?.privileges.downloadLimit = 2
		try await session.perform([.editUser(try XCTUnwrap(account))])
		try await server.order("hold 500000")
		session.transfers.download(try file("/one"))
		try await wait { session.transfers.transfers[0].state == .running && session.transfers.transfers[0].transferred > 0 }

		for path in others {
			try await session.perform([.get(path: path, offset: 0)])
		}

		monitor.isShown = true
		// The server gives them their places a moment later.
		try await wait { monitor.rows.first?.transfers.contains { $0.state == .queued(1) } == true }

		let transfers = monitor.rows[0].transfers

		guard case .running(let transferred, _) = transfers.first(where: { $0.path == "/one" })?.state else { return XCTFail("\(transfers)") }

		XCTAssertGreaterThan(transferred, 0)
		XCTAssertLessThan(transferred, size)
		XCTAssertEqual(transfers.filter { $0.path != "/one" }.map(\.state), [.waiting] + (1..<transfers.count - 1).map { .queued($0) })
		XCTAssertEqual(transfers.filter { $0.path != "/one" }.map(\.path), Array(others.suffix(transfers.count - 1)))
		XCTAssertTrue(transfers.allSatisfy { $0.size == size && !$0.isUpload })

		// Those that have ended are not listed any more.
		try await server.order("release")
		try await wait { session.transfers.transfers[0].state == .finished }
		try await wait { !monitor.rows[0].transfers.contains { $0.path == "/one" } }
		XCTAssertGreaterThanOrEqual(try XCTUnwrap(monitor.totals?.sent), size)
		XCTAssertNil(alerts.current)
	}

	/// The one who bans comes from another address, as nobody can ban their own.
	func testBans() async throws {
		let server = try await startServerWithTwoAddresses()
		let session = try await logIn("Alex", to: server, at: "::1", login: "admin"), monitor = session.monitor
		let guest = try await logIn("Barnacle", to: server)

		try await wait { session.publicChat.people.count == 2 }

		let person = try XCTUnwrap(session.publicChat.people.first { $0.nick == "Barnacle" })

		session.ban(person, reason: "Flooding the chat")
		try await wait { session.publicChat.people.count == 1 && !guest.isConnected }
		monitor.isShown = true
		monitor.part = .bans
		try await wait { monitor.bans.count == 1 }

		let ban = monitor.bans[0]

		XCTAssertEqual([ban.login, ban.nick, ban.bannedByLogin, ban.bannedByNick, ban.reason, ban.address],
			["guest", "Barnacle", "admin", "Alex", "Flooding the chat", "127.0.0.1"])
		XCTAssertEqual(monitor.timeLeft(of: ban), 1800, accuracy: 60)

		do {
			_ = try await logIn("Barnacle", to: server)
			XCTFail("the ban has no effect")
		} catch {}

		monitor.lift(ban)
		try await wait { monitor.bans.isEmpty }
		_ = try await logIn("Barnacle", to: server)
		XCTAssertNil(alerts.current)
	}

	func testBanOfOwnAddress() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), monitor = session.monitor
		let guest = try await logIn("Barnacle", to: server)

		try await wait { session.publicChat.people.count == 2 }
		session.ban(try XCTUnwrap(session.publicChat.people.first { $0.nick == "Barnacle" }), reason: "")
		try await wait { self.alerts.failure?.title == "Test Server: Nobody Was Banned" }
		try await wait { !guest.isConnected }
		monitor.isShown = true
		monitor.part = .bans
		try await wait { monitor.date != nil }
		XCTAssertTrue(monitor.bans.isEmpty)
		_ = try await logIn("Barnacle", to: server)
	}
}
