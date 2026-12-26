import WiredNetworking
import os
import XCTest

@testable import WiredMacKit

@MainActor
final class LinkTests: ServerTestCase {
	private func open(_ server: TestServer, pingInterval: Duration = .seconds(60)) async throws -> Link {
		try await Link.open(server.address, certificates: certificates, pingInterval: pingInterval)
	}

	private func assertThrows(_ expected: LinkError, _ body: () async throws -> Void, line: UInt = #line) async {
		do {
			try await body()
			XCTFail("no error", line: line)
		} catch {
			XCTAssertEqual(error as? LinkError, expected, "\(error)", line: line)
		}
	}

	private func receive(from link: Link, until isDone: ([ServerMessage]) -> Bool = { _ in false }) async throws -> [ServerMessage] {
		var received: [ServerMessage] = []

		for try await messages in link.messages {
			received += messages

			if isDone(received) { break }
		}

		return received
	}

	/// Reads messages until one is a reply to a ping.
	private func messages(of link: Link) async throws -> [ServerMessage] {
		link.send(.ping)

		return try await receive(from: link) { $0.last == .pong }.dropLast()
	}

	// MARK: - Real servers

	/// Messages can be long, so their number alone doesn't limit the memory.
	func testFullInbox() async throws {
		let inbox = Inbox()
		let isAdded = OSAllocatedUnfairLock(initialState: false)

		XCTAssertTrue(inbox.add([.pong], size: Inbox.maximumSize))
		Thread.detachNewThread {
			let result = inbox.add([.pong, .pong], size: 1)

			isAdded.withLock { $0 = result }
		}
		try await Task.sleep(for: .milliseconds(100))
		XCTAssertFalse(isAdded.withLock { $0 })
		XCTAssertEqual(inbox.takeAll().count, 1)
		try await wait { isAdded.withLock { $0 } }
		XCTAssertEqual(inbox.takeAll().count, 2)
		inbox.close()
		XCTAssertFalse(inbox.add([.pong], size: 1))
	}

	func testWired() async throws {
		let link = try await open(startServer(.wired))

		link.send(.hello)
		link.send(.nick("Mira"))
		link.send(.status("Hi"))
		link.send(.user("admin"))
		link.send(.pass(PasswordHash(password: "secret")))
		link.send(.who(1))

		let login = try await messages(of: link)

		guard case .serverInfo(let info) = login.first else { return XCTFail("\(login)") }

		XCTAssertEqual(info.name, "Test Server")
		XCTAssertNotNil(info.started)

		let users = login.compactMap { message in
			if case .user(1, let user) = message { user } else { nil }
		}

		XCTAssertEqual(users.map(\.nick), ["Mira"])
		XCTAssertEqual(users.map(\.status), ["Hi"])
		XCTAssertTrue(login.contains(.usersCompleted(1)))

		link.send(.list(path: "/"))

		let files = try await messages(of: link).compactMap { message in
			if case .file(let file) = message { file } else { nil }
		}

		XCTAssertEqual(Set(files.map(\.path)), ["/readme.txt", "/folder", "/Uploads", "/Drop Box"])
		XCTAssertEqual(files.first { $0.path == "/Drop Box" }?.kind, .dropBox)
		XCTAssertTrue(files.allSatisfy { $0.modified != nil })

		var privileges = Privileges()

		privileges.download = true
		privileges.uploadLimit = 3

		let account = UserAccount(name: "new", password: PasswordHash(password: "a"), group: "", privileges: privileges)

		link.send(.createUser(account))
		link.send(.readUser("new"))

		guard case .userAccount(let created) = try await messages(of: link).last else { return XCTFail("no account") }

		XCTAssertEqual(created.name, "new")
		XCTAssertEqual(created.privileges, privileges)

		link.send(.readUser("missing"))

		let errors = try await messages(of: link)

		XCTAssertEqual(errors, [.error(ServerError(code: .accountNotFound, text: "Account Not Found"))])
	}

	func testTracker() async throws {
		let link = try await open(startServer(.trackerd))

		link.send(.hello)
		link.send(.client(version: "Test"))
		link.send(.trackerCategories)
		link.send(.trackerServers)

		let received = try await receive(from: link) { $0.last == .trackedServersCompleted }

		XCTAssertEqual(received.dropFirst(), [.trackerCategory("Chat"), .trackerCategory("Regional"), .trackerCategory("Regional/Europe"),
			.trackerCategoriesCompleted, .trackedServersCompleted])
	}

	// MARK: - Certificates

	func testCertificateIsRememberedAndRequired() async throws {
		let server = try await startServer(.scripted)
		let first = try await open(server)
		let second = try await open(server)
		let fingerprint = first.security.fingerprint

		XCTAssertTrue(first.isNewServer)
		XCTAssertFalse(second.isNewServer)
		XCTAssertEqual(second.security, first.security)
		XCTAssertTrue(first.security.protocolVersion.hasPrefix("TLSv1."), first.security.protocolVersion)
		XCTAssertGreaterThanOrEqual(first.security.cipherBits, 128)

		let other = String(fingerprint.reversed())
		let change = CertificateChange(address: server.address, knownFingerprint: other, newFingerprint: fingerprint)

		CFPreferencesSetAppValue("CertificateFingerprints" as CFString, [server.address.hostAndPort: other] as CFDictionary,
			applicationID as CFString)

		await assertThrows(.certificateChanged(change)) { _ = try await open(server) }
		await assertThrows(.certificateChanged(change)) { _ = try await open(server) }

		try await certificates.accept(change)

		let link = try await open(server)

		link.send(.hello)

		// Nothing was sent on the refused connections.
		let command = await server.nextCommand()

		XCTAssertEqual(command, "HELLO")
	}

	func testUnreadableCertificates() async throws {
		let server = try await startServer(.scripted)

		CFPreferencesSetAppValue("CertificateFingerprints" as CFString, "nonsense" as CFString, applicationID as CFString)

		await assertThrows(.certificatesNotAccessible) { _ = try await open(server) }
	}

	// MARK: - Connecting and closing

	/// A certificate that can't be remembered is not trusted.
	func testUnsavedCertificate() async throws {
		let server = try await startServer(.scripted)
		let store = CertificateStore(applicationID: "/dev/null/Preferences")

		await assertThrows(.certificatesNotAccessible) {
			_ = try await Link.open(server.address, certificates: store)
		}
	}

	func testNoFileDescriptors() async throws {
		let server = try await startServer(.silent)
		let address = try XCTUnwrap(WIAddress(string: "127.0.0.1", error: nil))
		var limit = rlimit()

		getrlimit(RLIMIT_NOFILE, &limit)

		var noFiles = limit

		noFiles.rlim_cur = 0
		setrlimit(RLIMIT_NOFILE, &noFiles)

		let socket = WISocket(address: address, type: WISocketTCP)
		let result = Result { () throws(LinkError) in try Socket().connect(to: server.address) }

		setrlimit(RLIMIT_NOFILE, &limit)

		XCTAssertNil(socket)
		XCTAssertThrowsError(try result.get()) { error in
			guard case LinkError.notConnected(let reason) = error else { return XCTFail("\(error)") }

			XCTAssertFalse(reason.isEmpty)
		}
	}

	func testNothingListens() async throws {
		let server = try await TestServer(.silent)

		server.stop()

		do {
			_ = try await open(server)
			XCTFail("no error")
		} catch LinkError.notConnected(let reason) {
			XCTAssertFalse(reason.isEmpty)
		}
	}

	/// The task and the connection end at once, although the server never answers.
	func testCancel() async throws {
		let server = try await startServer(.silent)
		let task = Task { try await open(server) }

		try await Task.sleep(for: .milliseconds(200))

		let start = ContinuousClock.now

		task.cancel()

		let result = await task.result

		XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
		XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))

		let end = await server.nextLine()

		XCTAssertEqual(end, "closed")
	}

	/// What was sent before still arrives.
	func testClose() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server)

		for number in 0..<100 {
			link.send(.say(1, "\(number)"))
		}

		link.close()
		link.send(.hello)

		let received = try await receive(from: link)

		XCTAssertEqual(received, [])

		for number in 0..<100 {
			let command = await server.nextCommand()

			XCTAssertEqual(command, "SAY 1|\(number)")
		}
	}

	func testServerCloses() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server)

		link.send(.hello)
		_ = await server.nextCommand()

		try server.send("511 Banned")
		try server.closeConnection()

		var received: [ServerMessage] = []

		await assertThrows(.closedByServer) {
			for try await messages in link.messages {
				received += messages
			}
		}

		XCTAssertEqual(received, [.error(ServerError(code: .banned, text: "Banned"))])
	}

	// MARK: - Messages

	func testHostileMessages() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server)

		link.send(.hello)
		_ = await server.nextCommand()

		try server.send(Data("300 1\u{1C}7\u{1C}h".utf8))
		try server.send(Data("i\u{4}\u{4}garbage\u{4}999 x\u{4}301 1\u{4}300 1\u{1C}7\u{1C}caf".utf8) + [0xE9, 4])
		try server.send(Data("300 1\u{1C}7\u{1C}".utf8) + Data(repeating: 0x61, count: 3_000_000))
		try server.send(Data("a\u{4}300 1\u{1C}7\u{1C}end\u{4}".utf8))

		let received = try await receive(from: link) { $0.count == 3 }

		XCTAssertEqual(received, ["hi", "café", "end"].map { .chat(1, from: 7, text: $0) })
	}

	/// A server that sends faster than its messages are read has to wait, and can still be left.
	func testFlood() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server)
		let count = 20_000

		link.send(.hello)
		_ = await server.nextCommand()
		try server.send(Data((0..<count).map { "201 \($0)\u{4}" }.joined().utf8))
		try await Task.sleep(for: .milliseconds(300))

		let received = try await receive(from: link) { $0.count >= count / 2 }

		XCTAssertEqual(received, (0..<UserID(received.count)).map(ServerMessage.loggedIn))
		XCTAssertLessThan(received.count, count)
		link.close()

		let rest = try await receive(from: link)

		XCTAssertLessThan(received.count + rest.count, count)
	}

	/// A server that is gone without a word is noticed, but not one that only doesn't answer pings.
	func testSilentServer() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server, pingInterval: .milliseconds(200))
		let start = ContinuousClock.now

		// These come during more than three intervals.
		for number in 0..<12 {
			try server.send("201 \(number)")
			try await Task.sleep(for: .milliseconds(100))
		}

		var received: [ServerMessage] = []

		await assertThrows(.lost("The server did not answer in time.")) {
			for try await messages in link.messages {
				received += messages
			}
		}

		XCTAssertEqual(received.count, 12)
		XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(1700))
	}

	/// While nobody takes the messages, the server is the one that waits.
	func testSlowReader() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server, pingInterval: .milliseconds(100))
		let count = 20_000

		link.send(.hello)
		_ = await server.nextCommand()
		try server.send(Data((0..<count).map { "201 \($0)\u{4}" }.joined().utf8))
		try await Task.sleep(for: .seconds(1))

		let received = try await receive(from: link) { $0.count == count }

		XCTAssertEqual(received.count, count)
	}

	/// Only replies to pings of the user of the link are reported.
	func testPings() async throws {
		let server = try await startServer(.scripted)
		let link = try await open(server, pingInterval: .milliseconds(300))
		let first = await server.nextCommand()

		XCTAssertEqual(first, "PING")

		link.send(.say(1, "before"))
		link.send(.ping)
		link.send(.say(1, "after"))

		var keepAlives = 1
		var command = await server.nextCommand()

		while command == "PING" {
			keepAlives += 1
			command = await server.nextCommand()
		}

		XCTAssertEqual(command, "SAY 1|before")

		for _ in 0..<keepAlives {
			try server.send("202 Pong")
		}

		try server.send("300 1|7|between")
		try server.send("202 Pong")

		let received = try await receive(from: link) { $0.count == 2 }

		XCTAssertEqual(received, [.chat(1, from: 7, text: "between"), .pong])
	}
}
