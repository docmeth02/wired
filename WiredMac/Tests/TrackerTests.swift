import XCTest

@testable import WiredMacKit

struct FakeBrowser: ServiceBrowser {
	private let found: [LocalServer]
	private let serverAddress: ServerAddress?

	init(_ found: [LocalServer] = [], address: ServerAddress? = nil) {
		self.found = found
		serverAddress = address
	}

	func servers() -> AsyncStream<[LocalServer]> {
		AsyncStream { $0.yield(found) }
	}

	func address(of server: LocalServer) async throws -> ServerAddress {
		guard let serverAddress else { throw LinkError.notConnected("gone") }

		return serverAddress
	}
}

final class TrackerTests: ServerTestCase {
	private func makeModel(browser: FakeBrowser = FakeBrowser()) throws -> AppModel {
		AppModel(settings: Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))), certificates: certificates,
			passwords: TestPasswords(), serviceBrowser: browser)
	}

	private func names(_ tracker: Tracker) -> [String] {
		tracker.servers.map(\.name)
	}

	func testTracker() async throws {
		let server = try await startServer(.trackerd)

		for registration in [
			"Regional/Europe|wired://127.0.0.1:41001/|Harbor|Field recordings", "Chat|wired://127.0.0.1:41002/|attic|Quiet",
			"Regional|wired://127.0.0.1:41003/|Owls|Late",
		] {
			try await server.order(registration)
		}

		let model = try makeModel()

		model.addTracker(name: "", address: server.address)

		let bookmark = try XCTUnwrap(model.settings.trackers.first)
		let tracker = model.tracker(for: bookmark)

		XCTAssertEqual(bookmark.name, server.address.hostAndPort)
		XCTAssertEqual(model.page, .tracker(bookmark.id))
		tracker.loadIfNeeded()
		try await wait { tracker.isLoaded }
		XCTAssertEqual(tracker.categories, ["Chat", "Regional", "Regional/Europe"])
		XCTAssertEqual(names(tracker), ["attic", "Harbor", "Owls"])
		XCTAssertEqual(tracker.servers[1].address, ServerAddress(host: "127.0.0.1", port: 41001))
		XCTAssertFalse(tracker.isIncomplete)

		tracker.category = "Regional"
		XCTAssertEqual(names(tracker), ["Harbor", "Owls"])
		tracker.searchText = "FIELD"
		XCTAssertEqual(names(tracker), ["Harbor"])
		tracker.searchText = ""
		tracker.category = nil
		tracker.order = [KeyPathComparator(\.name, comparator: .localizedStandard, order: .reverse)]
		XCTAssertEqual(names(tracker), ["Owls", "Harbor", "attic"])

		// Without guests, the user has to fill in the form.
		model.connect(to: ServerAddress(host: "127.0.0.1", port: 41001), allowsGuests: false)
		XCTAssertEqual(model.page, .start)
		XCTAssertEqual(model.form.address, "127.0.0.1:41001")
		XCTAssertFalse(model.isConnecting)

		// It is the same tracker, which stays as it was.
		model.addTracker(name: "Again", address: server.address)
		XCTAssertEqual(try makeModel().settings.trackers, [bookmark])
		XCTAssertTrue(model.tracker(for: bookmark) === tracker)
		model.remove(bookmark)
		XCTAssertEqual(model.page, .start)
		XCTAssertEqual(try makeModel().settings.trackers, [])
	}

	func testHostileTracker() async throws {
		let server = try await startServer(.scripted)
		let tracker = Tracker(address: server.address, certificates: certificates, alerts: alerts)
		let long = String(repeating: "x", count: 5000)

		tracker.load()
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("200 a|1.0|Tracker")
		try server.send("500 Command Failed")

		for index in 0..<1200 {
			try server.send("710 " + Array(repeating: "\(index)", count: 100).joined(separator: "/"))
		}

		for url in ["file:///etc/passwd", "http://example.com/", "wired://user:secret@example.com/", "", "wired://a:99999/", "wired://ok:3000/"] {
			try server.send("720 |\(url)||4294967295|x|2|1|18446744073709551615|-1|\(long)")
		}

		for index in 0..<10_100 {
			// Everybody would have to wait for this much text otherwise.
			let long = index < 1000 ? long : ""

			try server.send("720 \(long)|wired://h\(index)/|a\u{202E}\(long)|1|1|1|1|1|1|\(long)")
		}

		try await wait { tracker.isLoaded }
		XCTAssertTrue(tracker.isIncomplete)
		XCTAssertEqual(tracker.categories.count, 1000)
		XCTAssertEqual(tracker.servers.count, 10_000)
		XCTAssertLessThanOrEqual(tracker.servers.map { max($0.name.count, $0.server.category.count, $0.server.description.count) }.max() ?? 0, 1500)
		XCTAssertFalse(tracker.servers.contains { $0.name.contains("\u{202E}") })
		tracker.searchText = "ok"
		XCTAssertEqual(tracker.servers.compactMap(\.address), [ServerAddress(host: "ok", port: 3000)])
		XCTAssertNil(alerts.failure)
	}

	/// One character can be as long as a whole message, and a part of an address is another one.
	func testLongTextsOfTracker() async throws {
		let server = try await startServer(.scripted)
		let tracker = Tracker(address: server.address, certificates: certificates, alerts: alerts)
		let marks = "a" + String(repeating: "\u{301}", count: 15_000)

		XCTAssertEqual(marks.count, 1)
		tracker.load()
		while let command = await server.nextCommand(), command != "HELLO" {}

		for message in ["200 a|1.0|Tracker", "710 \(marks)", "720 \(marks)|wired://\(String(repeating: "h", count: 5000))/|\(marks)|1|1|1|1|1|1|\(marks)", "721 Done"] {
			try server.send(message)
		}

		try await wait { tracker.isLoaded }

		let listed = try XCTUnwrap(tracker.servers.first)

		XCTAssertNil(listed.address)
		XCTAssertEqual(listed.server.url, "")
		XCTAssertLessThanOrEqual(tracker.categories[0].utf8.count, 500)
		XCTAssertLessThanOrEqual(listed.name.utf8.count, 500)
		XCTAssertLessThanOrEqual(listed.server.description.utf8.count, 1500)

		// All of it together has a limit, too.
		let text = String(repeating: "x", count: 1500)
		let servers = Data(String(repeating: "720 \(text)\u{1C}wired://a/\u{1C}\(text)\u{1C}1\u{1C}1\u{1C}1\u{1C}1\u{1C}1\u{1C}1\u{1C}\(text)\u{4}", count: 100).utf8)

		tracker.load()
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("200 a|1.0|Tracker")
		try (0..<80).forEach { _ in try server.send(servers) }
		try await wait { tracker.isIncomplete }
		XCTAssertLessThan(tracker.servers.count, 7000)
		XCTAssertGreaterThan(tracker.servers.count, 6000)
	}

	/// A service can announce anything, also a port that can't be used.
	func testUnusableService() async throws {
		let service = NetService(domain: "local.", type: "_wired._tcp.", name: "WiredMacTest-\(UUID())", port: 0)
		let resolution = Resolution(service)
		let attempt = Task { try await resolution.address(timeout: 30) }

		try await Task.sleep(for: .milliseconds(100))
		resolution.netServiceDidResolveAddress(service)

		let start = ContinuousClock.now
		let results = [await attempt.result, await Task { try await Resolution(service).address(timeout: 0.3) }.result]

		for result in results {
			XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is LinkError) }
		}

		XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
	}

	/// The question about a certificate goes away with its tracker.
	func testQuestionOfRemovedTracker() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()

		try await certificates.add([server.address: "00"])
		model.addTracker(name: "Tracker", address: server.address)

		let tracker = model.tracker(for: model.settings.trackers[0])

		tracker.load()
		try await wait { model.alerts.certificateQuestion != nil }

		let question = try XCTUnwrap(model.alerts.certificateQuestion)

		model.remove(model.settings.trackers[0])
		XCTAssertNil(model.alerts.certificateQuestion)
		question.accept()
		XCTAssertFalse(tracker.isLoading)
	}

	/// An answer from an address that the user has changed meanwhile doesn't count.
	func testChangedAddress() async throws {
		let silence = try await startServer(.silent)
		let model = try makeModel()

		model.addTracker(name: "Tracker", address: silence.address)

		let old = model.tracker(for: model.settings.trackers[0])

		old.loadIfNeeded()
		XCTAssertTrue(old.isLoading)
		// It has to be connected first.
		try await Task.sleep(for: .milliseconds(300))
		model.settings.trackers[0].address.port = 1

		let new = model.tracker(for: model.settings.trackers[0])

		XCTAssertFalse(old === new)
		XCTAssertFalse(old.isLoading)

		let line = await silence.nextLine()

		XCTAssertEqual(line, "closed")
		XCTAssertNil(model.alerts.failure)
	}

	func testRefusals() async throws {
		let server = try await startServer(.scripted)
		let tracker = Tracker(address: server.address, certificates: certificates, alerts: alerts)

		tracker.load()
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("511 Banned")
		try await wait { !tracker.isLoading }
		XCTAssertFalse(tracker.isLoaded)
		XCTAssertNotNil(alerts.failure)

		// One that never ends its list.
		let listing = Task { try await TrackerListing(from: server.address, certificates: certificates, timeLimit: .seconds(1)) }

		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("200 a|1.0|Tracker")
		try server.send("720 |wired://a/|A|1|1|1|1|1|1|")

		let result = try await listing.value

		XCTAssertTrue(result.isIncomplete)
		XCTAssertEqual(result.servers.count, 1)

		do {
			_ = try await TrackerListing(from: server.address, certificates: certificates, timeLimit: .milliseconds(300))
			XCTFail("no error")
		} catch {
			XCTAssertEqual(error as? LinkError, .trackerNotAnswered)
		}
	}

	func testChangedCertificate() async throws {
		let server = try await startServer(.trackerd)
		let tracker = Tracker(address: server.address, certificates: certificates, alerts: alerts)

		_ = try await certificates.check("other", of: server.address)
		tracker.load()
		try await wait { self.alerts.certificateQuestion != nil }

		let question = try XCTUnwrap(alerts.certificateQuestion)

		XCTAssertTrue(question.isTracker)
		XCTAssertFalse(tracker.isLoaded)
		alerts.dismiss()
		question.accept()
		try await wait { tracker.isLoaded }
	}

	func testConnectToFoundServers() async throws {
		let server = try await startServer(.wired)
		let found = LocalServer(name: "Harbor", domain: "local.")
		let model = try makeModel(browser: FakeBrowser([found], address: server.address))
		let updates = Task { await model.localServers.update() }

		try await wait { model.localServers.servers == [found] }
		XCTAssertFalse(model.localServers.isSearching)
		updates.cancel()
		model.connect(to: found)
		try await wait { model.sessions.count == 1 }
		XCTAssertEqual(model.sessions[0].credentials.login, "guest")
		model.close(model.sessions[0])

		let missing = try makeModel()

		missing.connect(to: found)
		try await wait { !missing.isConnecting }
		XCTAssertEqual(missing.alerts.failure?.title, "Harbor: Could Not Connect")

		// A bookmark is used if there is one.
		model.addBookmark(serverName: "Harbor", address: server.address)
		model.addBookmark(serverName: "Again", address: server.address)
		XCTAssertEqual(model.settings.bookmarks.map(\.label), ["Harbor"])
		model.connect(to: server.address, allowsGuests: false)
		try await wait { model.sessions.count == 1 }
		XCTAssertEqual(model.sessions[0].bookmarkID, model.settings.bookmarks[0].id)
		model.close(model.sessions[0])
	}

	func testLinks() async throws {
		let model = try makeModel()

		model.open(try XCTUnwrap(URL(string: "wiredtracker://sam:secret@tracker.example.com:3000/")))

		guard case .newTracker(let address) = model.sheet else { return XCTFail("no sheet") }

		XCTAssertEqual(address, "tracker.example.com:3000")

		// It doesn't take the place of a sheet that the user is busy with.
		model.open(try XCTUnwrap(URL(string: "wiredtracker://other.example.com/")))
		guard case .newTracker("tracker.example.com:3000") = model.sheet else { return XCTFail("the sheet was replaced") }

		model.sheet = nil
		try await wait { model.sheet != nil }
		guard case .newTracker("other.example.com") = model.sheet else { return XCTFail("the link was lost") }

		XCTAssertEqual(model.settings.trackers, [])
		XCTAssertEqual(TextLink.all(in: "see wiredtracker://tracker.example.com, or").map(\.url.absoluteString), ["wiredtracker://tracker.example.com"])
	}
}
