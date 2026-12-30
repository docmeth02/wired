import XCTest
@testable import WiredMacKit

/// Answers like a server that keeps a log of events.
@MainActor
final class ScriptedEvents {
	static let agreement = "x1 draft=1 rights=1 settings=1 events=1"

	private(set) var asked: [String] = []
	/// By their number, with the group of each.
	private(set) var events: [(id: Int, group: String, message: String)] = []
	var kept: String? = "2592000"
	/// The errors for the next commands.
	var refusals: [String] = []
	/// It has settings as well.
	let settings = ScriptedSettings()

	/// The server deletes everything then.
	func switchOff() {
		(events, kept) = ([], "0")
	}

	/// Adds an event, some minutes ago.
	func add(_ group: String, _ text: String, minutes: Double = 0) {
		let id = (events.last?.id ?? 0) + 1

		events.append((id, group, "670 \(id)|\(Date.now.addingTimeInterval(-minutes * 60).protocolString)|\(text)"))
	}

	/// Changes one that was there already.
	func replace(_ id: Int, _ old: String, with new: String) {
		for index in events.indices where events[index].id == id {
			events[index].message = events[index].message.replacing(old, with: new)
		}
	}

	/// One of each kind, and one that this client doesn't know.
	func addAll() {
		let admin = "nick=Alex|login=alex|member=1"

		add("logins", "login-failed|user=mira|ip=192.0.2.7|count=12|last=2026-12-28T10:00:00+01:00", minutes: 5000)
		add("moderation", "user-kicked|\(admin)|user=guest|user-nick=Barnacle|ip=192.0.2.7|reason=Flooding the chat", minutes: 4000)
		add("moderation", "user-banned|\(admin)|user=guest|user-nick=Barnacle|ip=192.0.2.7|reason=Again|until=2026-12-29T10:00:00+01:00", minutes: 3990)
		add("moderation", "ban-lifted|\(admin)|user=guest|user-nick=Barnacle|ip=192.0.2.7", minutes: 3000)
		add("moderation", "entry-deleted|\(admin)|user=mira|user-nick=Mira|board=3|name=Harbor", minutes: 2900)
		add("moderation", "news-cleared|\(admin)", minutes: 2800)
		add("accounts", "user-created|\(admin)|user=noor", minutes: 2700)
		add("accounts", "user-changed|\(admin)|user=noor|changes=password\u{1D}rights\u{1D}shoes", minutes: 2600)
		add("accounts", "user-deleted|\(admin)|user=quentin|entries=1", minutes: 2500)
		add("accounts", "user-registered|user=okapi|ip=2001:db8::/64|code=4", minutes: 2400)
		add("accounts", "group-created|\(admin)|group=Keepers", minutes: 2300)
		add("accounts", "group-changed|\(admin)|group=Keepers|changes=privileges", minutes: 2200)
		add("accounts", "group-deleted|\(admin)|group=Keepers", minutes: 2100)
		add("accounts", "application-approved|\(admin)|user=walrus", minutes: 2000)
		add("accounts", "application-refused|\(admin)|user=spam", minutes: 1900)
		add("accounts", "code-created|\(admin)|code=5", minutes: 1800)
		add("accounts", "code-deleted|\(admin)|code=5", minutes: 1700)
		add("boards", "board-created|\(admin)|board=4|name=Lighthouses", minutes: 1600)
		add("boards", "board-changed|\(admin)|board=4", minutes: 1500)
		add("boards", "board-deleted|\(admin)|board=4|name=Lighthouses", minutes: 1400)
		add("files", "folder-created|nick=Mira|login=mira|member=1|path=/Recordings", minutes: 1300)
		add("files", "file-changed|nick=Mira|login=mira|member=1|path=/Recordings/Night.aiff", minutes: 1200)
		add("files", "file-moved|nick=Mira|login=mira|member=1|path=/Recordings/Night.aiff|to=/Music/Night.aiff", minutes: 1100)
		add("files", "file-deleted|nick=Mira|login=mira|member=1", minutes: 1000)
		add("files", "file-uploaded|nick=Guest of Honor|login=guest|member=0|ip=192.0.2.9|path=/Uploads/Harbor.aiff|size=40000000|complete=0", minutes: 900)
		add("settings", "setting-changed|\(admin)|setting=history-time|old=2592000|new=604800", minutes: 60)
		add("settings", "setting-changed|setting=name|old=Harbor|new=Quay", minutes: 30)
		add("settings", "tide-turned|\(admin)|height=3", minutes: 2)
	}

	func answer(_ command: String) -> [String] {
		guard command.hasPrefix("EVENTS") else { return settings.answer(command) }

		asked.append(command)

		if !refusals.isEmpty { return ["211 \(refusals.removeFirst())"] }

		let pairs = command.dropFirst(7).split(separator: "|").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
		let options = Dictionary(uniqueKeysWithValues: pairs.map { ($0[0], $0[1]) })
		let limit = options["limit"].flatMap(Int.init) ?? 50
		let found = events.filter { event in
			event.id > options["after"].flatMap(Int.init) ?? 0 && event.id < options["before"].flatMap(Int.init) ?? .max
				&& options["group"].map { $0 == event.group } ?? true && options["search"].map(event.message.contains) ?? true
				&& options["login"].map { event.message.contains("login=\($0)|") || event.message.contains("user=\($0)|") } ?? true
		}
		let page = options["after"] == nil ? Array(found.suffix(limit)) : Array(found.prefix(limit))

		return page.map(\.message) + ["211 0|more=\(found.count > page.count ? 1 : 0)" + (kept.map { "|kept=\($0)" } ?? "")]
	}
}

/// What others did to the server.
final class EventLogTests: ServerTestCase {
	private var server: TestServer!
	private let script = ScriptedEvents()

	private func logIn() async throws -> (Session, EventLog) {
		server = try await startServer(.scripted)

		let work = server.answer(agreement: ScriptedEvents.agreement) { [script] in script.answer($0) }

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server)

		return (session, session.eventLog)
	}

	private func setRights(_ rights: String) throws {
		try server.send("602 \(Array(repeating: "1", count: 18).joined(separator: "|"))|0|0|0|0|1|effective=\(rights)")
	}

	private func show(_ log: EventLog) async throws {
		log.isShown = true
		try await wait { log.isLoaded }
	}

	func testKinds() async throws {
		script.addAll()

		let (_, log) = try await logIn()

		try await show(log)
		XCTAssertEqual(log.events.count, ServerEvent.Kind.allCases.count + 2)
		XCTAssertEqual(log.events.map(\.id), (1...28).reversed().map(Int64.init))
		XCTAssertEqual(log.keptTime, 2_592_000)
		XCTAssertFalse(log.hasMore)

		let events = Array(log.events.reversed()), titles = Set(events.map(\.title))

		// Both changes of settings have the same.
		XCTAssertEqual(titles.count, events.count - 1)
		XCTAssertFalse(titles.contains { ServerEvent.Kind(rawValue: $0) != nil })
		XCTAssertEqual(events[0].concerns, "mira")
		XCTAssertNil(events[0].actor)
		XCTAssertEqual(events.filter(\.isFromFile).map(\.id), [27])
		XCTAssertEqual(events[1].actor, "alex")
		XCTAssertEqual(events[1].concerns, "guest")
		XCTAssertEqual(events[7].changes, ["password", "rights", "shoes"])
		XCTAssertEqual(events[15].concerns, "#5")
		XCTAssertEqual(events[17].concerns, "Lighthouses")
		XCTAssertEqual(events[18].concerns, "#4")
		// The user can't see where it was.
		XCTAssertNil(events[23].concerns)
		XCTAssertEqual(events[25].replacedSetting?.key, .historyTime)
		XCTAssertEqual(events[26].actor, "wired.conf")
		XCTAssertNil(events[27].kind)
		XCTAssertEqual(events[27].title, "tide-turned")
		XCTAssertEqual(events[27].actor, "alex")

		for event in events {
			XCTAssertEqual(Set(event.details.map(\.field)).count, event.details.count)
			XCTAssertFalse(event.details.contains { $0.text.isEmpty })
		}
	}

	func testMalformedEvents() {
		for text in ["0|2026-12-28T10:00:00+01:00|x", "5||x", "5|2026-12-28T10:00:00+01:00|", "x|2026-12-28T10:00:00+01:00|x"] {
			XCTAssertThrowsError(try ServerEvent(Fields(text.replacing("|", with: "\u{1C}"))), text)
		}
	}

	func testPaging() async throws {
		for number in 1...120 {
			script.add("files", "file-deleted|nick=Mira|login=mira|path=/\(number)", minutes: Double(1000 - number))
		}

		let (_, log) = try await logIn()

		try await show(log)
		XCTAssertEqual(log.events.count, 50)
		XCTAssertTrue(log.hasMore)

		// In the middle, nothing is loaded.
		log.reached(log.events[20])
		XCTAssertFalse(log.isLoadingOlder)
		log.reached(log.events[45])
		log.reached(log.events[49])
		try await wait { !log.isLoadingOlder }
		XCTAssertEqual(log.events.count, 100)
		log.reached(log.events[99])
		try await wait { !log.isLoadingOlder }
		XCTAssertEqual(log.events.map(\.id), (1...120).reversed().map(Int64.init))
		XCTAssertFalse(log.hasMore)
		log.reached(log.events[119])
		XCTAssertFalse(log.isLoadingOlder)
		XCTAssertEqual(script.asked, ["EVENTS limit=50", "EVENTS before=71|limit=50", "EVENTS before=21|limit=50"])
	}

	/// New ones appear by themselves, and more attempts to log in are counted.
	func testNewEvents() async throws {
		script.add("files", "folder-created|login=mira|path=/A", minutes: 2000)
		script.add("logins", "login-failed|user=mira|count=2", minutes: 3)

		let (_, log) = try await logIn()

		try await show(log)
		log.selection = 1
		script.replace(2, "count=2", with: "count=7")

		for number in 1...250 {
			script.add("files", "file-deleted|login=mira|path=/\(number)")
		}

		try await wait { log.events.count == 252 }
		XCTAssertEqual(log.events.map(\.id), (1...252).reversed().map(Int64.init))
		XCTAssertEqual(log.events[250].number(.count), 7)
		XCTAssertEqual(log.selection, 1)
		XCTAssertEqual(script.asked, ["EVENTS limit=50", "EVENTS after=1|limit=200", "EVENTS after=201|limit=200"])
		log.isShown = false

		let count = script.asked.count

		try await Task.sleep(for: .seconds(6))
		XCTAssertEqual(script.asked.count, count)
	}

	/// Even if a lot has happened since the first attempt.
	func testLateAttempts() async throws {
		script.add("logins", "login-failed|user=mira|count=2", minutes: 3)

		for number in 1...100 {
			script.add("files", "file-deleted|login=mira|path=/\(number)", minutes: 2)
		}

		let (_, log) = try await logIn()

		try await show(log)
		log.loadOlder()
		try await wait { !log.isLoadingOlder }
		log.loadOlder()
		try await wait { log.events.count == 101 }
		script.replace(1, "count=2", with: "count=9")
		try await wait { log.events.last?.number(.count) == 9 }
	}

	func testFilters() async throws {
		script.addAll()

		let (_, log) = try await logIn()

		try await show(log)
		log.filter.group = .boards
		try await wait { log.isLoaded }
		XCTAssertEqual(log.events.map(\.name), ["board-deleted", "board-changed", "board-created"])

		// Only what is there after typing is asked for.
		log.filter = EventFilter()
		try await wait { log.isLoaded }

		for length in 1...4 {
			log.filter.login = String("mira".prefix(length))
		}

		try await wait { log.isLoaded }
		XCTAssertEqual(script.asked.last, "EVENTS limit=50|login=mira")
		XCTAssertFalse(script.asked.contains { $0.hasSuffix("login=mir") })
		XCTAssertEqual(log.events.count, 6)

		let count = script.asked.count

		log.filter.login = "mira "
		XCTAssertTrue(log.isLoaded)
		log.filter.search = "Night"
		try await wait { log.isLoaded }
		XCTAssertEqual(script.asked.dropFirst(count), ["EVENTS limit=50|login=mira|search=Night"])
		XCTAssertEqual(log.events.map(\.name), ["file-moved", "file-changed"])
		log.filter.search = "nothing like this"
		try await wait { log.isLoaded }
		XCTAssertTrue(log.events.isEmpty)
	}

	func testErrors() async throws {
		script.addAll()
		script.refusals = ["541|retry=1", "500"]

		let (_, log) = try await logIn()

		log.isShown = true
		try await wait { self.alerts.current != nil }
		XCTAssertFalse(log.isLoading)
		XCTAssertEqual(script.asked.count, 2)
		log.load()
		try await wait { log.isLoaded }
	}

	/// New events appear again after an error, without the user.
	func testGoingOnAfterErrors() async throws {
		script.addAll()

		let (_, log) = try await logIn()

		log.refresher.failureDelays = [.milliseconds(100)]
		try await show(log)
		log.selection = 5
		script.refusals = ["500", "500"]
		script.add("moderation", "news-cleared|login=alex")
		try await wait { log.refresher.hasFailed }
		XCTAssertEqual(log.events.count, 28)
		try await wait { log.events.count == 29 }
		XCTAssertFalse(log.refresher.hasFailed)
		XCTAssertEqual(log.selection, 5)
		XCTAssertNotNil(alerts.current)
		alerts.dismiss()
		XCTAssertNil(alerts.current)

		// Those of another group are not what the user looks for.
		script.refusals = ["500"]
		log.refresher.failureDelays = [.seconds(2)]
		log.filter.group = .boards
		try await wait { log.refresher.hasFailed }
		XCTAssertTrue(log.events.isEmpty)
		try await wait { log.isLoaded }
		XCTAssertEqual(log.events.count, 3)
	}

	/// The user asks for older ones by scrolling, which must not repeat an error with each line.
	func testErrorsWithOlderEvents() async throws {
		for number in 1...120 {
			script.add("files", "file-deleted|nick=Mira|login=mira|path=/\(number)", minutes: Double(1000 - number))
		}

		let (_, log) = try await logIn()

		try await show(log)
		script.refusals = ["541|retry=1"]
		log.reached(log.events[49])
		try await wait { log.events.count == 100 }
		XCTAssertNil(alerts.current)

		script.refusals = ["500"]
		log.reached(log.events[99])
		try await wait { self.alerts.current != nil }
		alerts.dismiss()
		log.reached(log.events[98])
		XCTAssertFalse(log.isLoadingOlder)
		log.loadOlder()
		try await wait { log.events.count == 120 }
		XCTAssertNil(alerts.current)
	}

	func testSwitchedOff() async throws {
		script.switchOff()

		let (_, log) = try await logIn()

		try await show(log)
		XCTAssertEqual(log.keptTime, 0)
		script.kept = nil
		log.load()
		try await wait { log.isLoaded }
		XCTAssertNil(log.keptTime)
	}

	func testRights() async throws {
		script.addAll()

		let (session, log) = try await logIn()

		XCTAssertTrue(session.has(.eventLog))
		try await show(log)
		log.filter.group = .files
		try await wait { log.isLoaded }

		try setRights("read-history")
		try await wait { !session.has(.eventLog) }
		XCTAssertTrue(log.events.isEmpty)
		XCTAssertTrue(log.filter.isEmpty)
		XCTAssertFalse(log.canLoad)

		try setRights("read-events")
		try await wait { log.events.count == 28 }
		XCTAssertNil(alerts.current)
	}

	/// The server tells the rights before it tells that the user is a member, without whom they don't count.
	func testReconnecting() async throws {
		script.add("files", "folder-created|login=mira|path=/A")

		let (session, log) = try await logIn()

		try await show(log)
		log.filter.group = .files
		try await wait { log.isLoaded && log.events.count == 1 }
		log.selection = log.events[0].id

		try server.closeConnection()
		try await wait { !session.isConnected }
		script.add("files", "folder-created|login=mira|path=/B")
		session.reconnect()
		try await wait { log.isLoaded && log.events.count == 2 }
		XCTAssertEqual(log.filter.group, .files)
		XCTAssertEqual(log.selection, log.events[1].id)
		XCTAssertNil(alerts.current)
	}

	/// A part of a value must not take the place of the whole, and some settings can't be changed from here.
	func testValuesThatCannotBeRestored() throws {
		func event(_ setting: String, _ old: String, shortened: String? = nil) throws -> ServerEvent {
			let attributes = ["setting=\(setting)", "old=\(old)", "new=Quay"] + (shortened.map { ["shortened=\($0)"] } ?? [])

			return try ServerEvent(Fields((["5", "2026-12-28T10:00:00+01:00", "setting-changed"] + attributes).joined(separator: "\u{1C}")))
		}

		let long = String(repeating: "a", count: 1000)

		XCTAssertEqual(try event("description", long).replacedSetting?.value, long)
		XCTAssertEqual(try event("description", "").replacedSetting?.value, "")
		XCTAssertEqual(try event("description", "Harbor", shortened: "new").replacedSetting?.value, "Harbor")
		XCTAssertNil(try event("description", long, shortened: "old").replacedSetting)
		XCTAssertNil(try event("description", long, shortened: "old\u{1D}new").replacedSetting)
		XCTAssertNil(try event("banner", "x").replacedSetting)
		XCTAssertNil(try event("port", "2000").replacedSetting)
		XCTAssertNil(try event("tide", "2").replacedSetting)

		// The user sees that something is missing.
		let details = try event("description", long, shortened: "old").details

		XCTAssertEqual(details.first { $0.field == .old }?.text, long + "…")
		XCTAssertEqual(details.first { $0.field == .new }?.text, "Quay")
	}

	/// The old value of a setting is entered on the page of the settings, and only saved by the user.
	func testRestoringSetting() async throws {
		script.addAll()

		let (session, log) = try await logIn()

		try await show(log)

		let old = try XCTUnwrap(log.events.lazy.compactMap(\.replacedSetting).first { $0.key == .historyTime })
		let configuration = session.configuration

		configuration.restore(old.value, for: old.key)
		// The page loads the settings when it appears.
		configuration.load()
		try await wait { configuration.hasChanges }
		XCTAssertEqual(configuration.text(.historyTime), "30")
		XCTAssertEqual(script.settings.asked.filter { $0 != "SETTINGS" }, [])
		configuration.revert()

		// It has this value already.
		configuration.restore("604800", for: .historyTime)
		try await wait { !configuration.isLoading }
		XCTAssertFalse(configuration.hasChanges)
	}
}

/// The same with the server itself.
final class ServerEventLogTests: ServerTestCase {
	private func show(_ log: EventLog, of group: ServerEvent.Group? = nil) async throws {
		log.filter.group = group
		log.isShown = true
		try await wait { log.isLoaded }
	}

	func testEvents() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), log = session.eventLog
		let guest = try await logIn("Barnacle", to: server)

		XCTAssertTrue(session.has(.eventLog))
		XCTAssertFalse(guest.has(.eventLog))
		try await wait { session.publicChat.people.count == 2 }

		let person = try XCTUnwrap(session.publicChat.people.first { $0.nick == "Barnacle" })

		session.kick(person, reason: "Flooding the chat")
		try await wait { !guest.isConnected }
		try await session.perform([.createFolder(path: "/Harbor"), .setComment("At night", path: "/Harbor"), .move(from: "/Harbor", to: "/Quay"),
			.delete(path: "/Quay"), .clearNews, .createBoard("Lighthouses", BoardChanges())])
		try await show(log)
		XCTAssertEqual(log.events.reversed().map(\.kind), [.userKicked, .folderCreated, .fileChanged, .fileMoved, .fileDeleted, .newsCleared, .boardCreated])
		XCTAssertNotNil(log.keptTime)

		let events = Array(log.events.reversed())

		XCTAssertTrue(events.allSatisfy { $0.actor == "admin" && $0[.nick] == "Alex" && $0.flag(.member) == true && abs($0.date.timeIntervalSinceNow) < 60 })
		XCTAssertEqual([events[0][.user], events[0][.userNick], events[0][.reason], events[0][.ip]], ["guest", "Barnacle", "Flooding the chat", "127.0.0.1"])
		XCTAssertEqual([events[3][.path], events[3][.to]], ["/Harbor", "/Quay"])
		XCTAssertEqual(events[6].concerns, "Lighthouses")

		log.filter = EventFilter(group: .files, search: "QUAY")
		try await wait { log.isLoaded }
		XCTAssertEqual(log.events.map(\.kind), [.fileDeleted, .fileMoved])
		log.filter = EventFilter(login: "guest")
		try await wait { log.isLoaded }
		XCTAssertEqual(log.events.map(\.kind), [.userKicked])
		XCTAssertNil(alerts.current)
	}

	/// More attempts are added to an event that is there already.
	func testFailedLogins() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), log = session.eventLog

		func fail() async {
			_ = try? await logIn("Mallory", to: server, login: "admin", password: "wrong")
		}

		await fail()
		try await show(log, of: .logins)
		XCTAssertEqual(log.events.map(\.kind), [.loginFailed])
		XCTAssertEqual(log.events.first?.number(.count), 1)
		XCTAssertEqual(log.events.first?[.user], "admin")
		XCTAssertNil(log.events.first?.actor)
		await fail()
		try await wait { log.events.first?.number(.count) == 2 }
		XCTAssertEqual(log.events.count, 1)
		XCTAssertNil(alerts.current)
	}

	func testPaging() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), log = session.eventLog

		for number in 1...120 {
			try await session.perform([.createFolder(path: "/\(number)")])
		}

		try await show(log, of: .files)
		XCTAssertEqual(log.events.count, 50)

		while log.hasMore {
			let count = log.events.count

			log.reached(try XCTUnwrap(log.events.last))
			try await wait { log.events.count > count }
		}

		XCTAssertEqual(log.events.map { $0[.path] }, (1...120).reversed().map { "/\($0)" })

		// Another one appears by itself.
		try await session.perform([.createFolder(path: "/new")])
		try await wait { log.events.first?[.path] == "/new" }
		XCTAssertEqual(log.events.count, 121)
		XCTAssertNil(alerts.current)
	}

	/// Changes on the page and in the file, of which the server only sends the beginning if they are long.
	func testSettings() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), log = session.eventLog, configuration = session.configuration

		configuration.load()
		try await wait { !configuration.settings.isEmpty }

		let idleTime = try XCTUnwrap(configuration.setting(.idleTime)?.value)

		configuration.setText("20", for: .idleTime)
		configuration.saveAnyway()
		try await wait { !configuration.isSaving }
		try await show(log, of: .settings)

		let event = try XCTUnwrap(log.events.first)

		XCTAssertEqual(log.events.count, 1)
		XCTAssertEqual(event.actor, "admin")
		XCTAssertEqual(event.replacedSetting?.key, .idleTime)
		XCTAssertEqual(event.replacedSetting?.value, idleTime)
		XCTAssertEqual(event.value(.new), "1200")
		configuration.restore(idleTime, for: .idleTime)
		try await wait { configuration.hasChanges }
		configuration.saveAnyway()
		try await wait { !configuration.isSaving && configuration.setting(.idleTime)?.value == idleTime }
		try await wait { log.events.count == 2 }

		for description in [String(repeating: "a", count: 1200), "Quay"] {
			try await server.order("set description \(description)")
			try await server.order("reload")
			try await wait { log.events.first?.value(.new)?.first == description.first }
		}

		let last = log.events[0]

		XCTAssertEqual(last.actor, "wired.conf")
		XCTAssertNil(last[.login])
		XCTAssertTrue(last.isShortened(.old))
		XCTAssertFalse(last.isShortened(.new))
		XCTAssertNil(last.replacedSetting)
		XCTAssertTrue(log.events[1].isShortened(.new))
		XCTAssertNil(alerts.current)
	}
}
