import XCTest

@testable import WiredMacKit

/// What a server for Wired 1.2 does differently, and what it could do wrong.
final class AgreementTests: ServerTestCase {
	private static let agreement = "x1 draft=1 transfers=1"
	private static let parameters = "protocol=1.2 command=262144 text=65536"

	private let failure = ServerError(code: .commandFailed, text: "")

	private func next(_ command: String, from server: TestServer) async {
		while let next = await server.nextCommand(), next != command {}
	}

	/// Answers a login up to its end. An agreement of `nil` is that of a server for Wired 1.1.
	private func answerLogin(from server: TestServer, agreement: String?) async throws {
		await next("HELLO", from: server)
		try server.send("200 a|1.1|Scripted")
		await next("PING", from: server)

		if let agreement {
			try server.send("210 \(agreement)|\(Self.parameters)")
		}

		try server.send("201 7")
		try server.send("202 Pong")
	}

	/// A session with the user and two others, after the requests with the tags 1 to 3 that follow the login.
	private func logIn(to server: TestServer, agreement: String = AgreementTests.agreement, reconnects: Bool = false) async throws -> Session {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let credentials = Credentials(login: "guest", password: "")

		settings.reconnectsAutomatically = reconnects
		settings.checksResourceForks = false

		async let answer: Void = answerLogin(from: server, agreement: agreement)

		let login = try await Login(to: server.address, with: credentials, as: Profile(nick: "Alex", status: ""), certificates: certificates)
		let session = Session(login, address: server.address, credentials: credentials, settings: settings,
			certificates: certificates, alerts: alerts, reservedPaths: ReservedPaths(), reconnectDelay: 0.1...0.2)

		addTeardownBlock { @MainActor in
			session.close()
		}

		try await answer
		await next("@3 NEWS", from: server)

		for message in ["211 1|0", "310 1|7|0|0|0|Alex|guest||||", "310 1|8|0|0|0|Mira|mira||||", "310 1|9|0|0|0|Noor|guest||||", "311 1", "211 2|0", "321 ", "211 3|0"] {
			try server.send(message)
		}

		try await wait { !session.publicChat.isLoading && !session.news.isLoading }
		session.publicChat.clear()

		return session
	}

	/// Starts something that ends with an error or not.
	private func perform(_ command: Command, in session: Session) -> Task<ServerError?, Never> {
		Task {
			do {
				try await session.perform([command])

				return nil
			} catch {
				return error as? ServerError ?? ServerError(code: nil, text: "\(error)")
			}
		}
	}

	private func notes(of session: Session) -> [String] {
		session.publicChat.transcript.entries.map(\.plainText)
	}

	// MARK: - Login

	/// The client waits only for the greeting. It can't use tags before it knows the answer.
	func testLogin() async throws {
		let server = try await startServer(.scripted)
		let answers = Task {
			var commands: [String] = []

			while let command = await server.nextCommand() {
				commands.append(command)

				switch command {
				case "HELLO": try server.send("200 a|1.1|Scripted")
				case "PING": for message in ["210 \(Self.agreement)|\(Self.parameters)", "201 7", "202 Pong"] { try server.send(message) }
				case "@3 NEWS": return commands
				default: break
				}
			}

			return commands
		}

		let credentials = Credentials(login: "guest", password: "")
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let login = try await Login(to: server.address, with: credentials, as: Profile(nick: "Alex", status: "Hi"), certificates: certificates)

		XCTAssertEqual(login.agreement?.capabilities, [.transfers])

		let session = Session(login, address: server.address, credentials: credentials, settings: settings, certificates: certificates,
			alerts: alerts, reservedPaths: ReservedPaths())

		defer { session.close() }

		let commands = try await answers.value

		XCTAssertEqual(commands, ["HELLO", "NICK Alex", "STATUS Hi", "CLIENT \(Login.clientVersion)|\(Agreement.offer)", "USER guest", "PASS", "PING",
			"@1 PRIVILEGES", "@2 WHO 1", "@3 NEWS"])
		XCTAssertEqual(session.protocolVersion, "1.2")
	}

	/// The first version of Wired gets no offer.
	func testOldServerGetsNoOffer() async throws {
		let server = try await startServer(.scripted)
		let certificates = certificates

		async let login = Login(to: server.address, with: Credentials(login: "guest", password: ""), as: Profile(nick: "Alex", status: ""),
			certificates: certificates)

		await next("HELLO", from: server)
		try server.send("200 a|1.0|Scripted")
		await next("CLIENT \(Login.clientVersion)", from: server)
		try server.send("201 7")

		let agreement = try await login.agreement

		XCTAssertNil(agreement)
	}

	/// The server has a session that this client can't use.
	func testOtherDraft() async throws {
		let server = try await startServer(.scripted)
		let certificates = certificates

		for answer in ["x1 draft=2 transfers=1", "x1 transfers=1", "x2 draft=1"] {
			async let login = Login(to: server.address, with: Credentials(login: "guest", password: ""), as: Profile(nick: "Alex", status: ""),
				certificates: certificates)

			try await answerLogin(from: server, agreement: answer)

			do {
				_ = try await login
				XCTFail(answer)
			} catch {
				XCTAssertEqual(error as? LinkError, .otherDraft, answer)
			}
		}
	}

	func testLaterAgreement() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		// Only the parameters can change.
		try server.send("210 x1 draft=1|protocol=1.2.1 command=300000 text=200000")
		try await wait { session.protocolVersion == "1.2.1" }
		XCTAssertEqual(session.agreement?.capabilities, [.transfers])
		try server.send("300 1|8|\(String(repeating: "x", count: 190_000))")
		try await wait { self.notes(of: session).count == 1 }

		try server.send("210 x1 draft=2|")
		try await wait { !session.isConnected }
		XCTAssertEqual(session.status, .lost)
		XCTAssertTrue(session.lossReason.contains("different drafts"), session.lossReason)
	}

	/// Without an answer before the login, the server doesn't know what was offered.
	func testAgreementAfterLogin() async throws {
		let server = try await startServer(.scripted)
		let answers = server.answer()

		defer { answers.cancel() }

		let session = try await logIn("Alex", to: server)

		try server.send("210 \(Self.agreement)|\(Self.parameters)")
		try server.send("210 x7|")
		try server.send("300 1|9|end")
		try await wait { self.notes(of: session).last == "Alex: end" }
		XCTAssertTrue(session.isConnected)
		XCTAssertNil(session.agreement)
		XCTAssertEqual(session.protocolVersion, "1.1")
	}

	/// The server may have been replaced by another version, in either direction.
	func testReconnectToOtherVersion() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, reconnects: true)
		let lost = perform(.stat(path: "/a"), in: session)

		await next("@4 STAT /a", from: server)
		try server.closeConnection()

		let error = await lost.value

		XCTAssertNil(error?.code)

		// Now it is one for Wired 1.1.
		try await answerLogin(from: server, agreement: nil)
		await next("WHO 1", from: server)
		await next("NEWS", from: server)
		await next("PING", from: server)
		XCTAssertNil(session.agreement)

		// Those of the requests after the login. The end of an old command means nothing.
		for message in ["202 Pong", "310 1|7|0|0|0|Alex|guest||||", "311 1", "202 Pong", "202 Pong", "321 ", "202 Pong", "211 1|516"] {
			try server.send(message)
		}

		try await wait { !session.publicChat.isLoading && !session.news.isLoading }

		let result = perform(.stat(path: "/b"), in: session)

		await next("STAT /b", from: server)
		await next("PING", from: server)
		for message in ["202 Pong", "520 File Not Found", "202 Pong"] { try server.send(message) }

		let plainError = await result.value

		XCTAssertEqual(plainError?.code, .fileNotFound)
		try server.closeConnection()

		// The tags begin again.
		try await answerLogin(from: server, agreement: Self.agreement)
		await next("@2 WHO 1", from: server)
		XCTAssertNotNil(session.agreement)
		XCTAssertNil(alerts.current)
	}

	// MARK: - Requests

	/// Each error goes to the request that has caused it, whatever else happens.
	func testResults() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let deletion = perform(.delete(path: "/a"), in: session)

		await next("@4 DELETE /a", from: server)

		let comment = perform(.setComment("x", path: "/b"), in: session)

		await next("@5 COMMENT /b|x", from: server)

		let move = perform(.move(from: "/c", to: "/d"), in: session)

		await next("@6 MOVE /c|/d", from: server)

		// Tags that nobody uses, or that have ended.
		for message in ["211 3|500", "211 99|500", "211 4|0", "211 4|516", "300 1|8|Hello", "211 5|500", "211 5|0", "211 6|521"] {
			try server.send(message)
		}

		let errors = await [deletion.value, comment.value, move.value]

		XCTAssertEqual(errors, [nil, failure, ServerError(code: .fileExists, text: "")])
		XCTAssertEqual(notes(of: session), ["Mira: Hello"])
		XCTAssertNil(alerts.current)

		// A command without an answer of its own tells the user if it has failed.
		session.submit("/topic Mine", in: session.publicChat)
		await next("@7 TOPIC 1|Mine", from: server)
		try server.send("211 7|516")
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.title, "Scripted: Permission Denied")
	}

	/// Several commands end together, with the first error.
	func testSeveralCommands() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		var paths: [String] = []
		var isDone = false

		let work = Task {
			defer { isDone = true }

			try await session.perform([.stat(path: "/a"), .stat(path: "/b"), .stat(path: "/c"), .stat(path: "/d")], ignoring: .permissionDenied) { message in
				if case .fileInfo(let file, _, _) = message { paths.append(file.path) }
			}
		}

		await next("@7 STAT /d", from: server)
		for message in ["211 4|516", "211 5|520", "402 /c|0|1|||x|", "211 6|521"] { try server.send(message) }
		try await wait { paths == ["/c"] }
		try await Task.sleep(for: .milliseconds(50))
		XCTAssertFalse(isDone)
		try server.send("211 7|0")

		let result = await work.result

		XCTAssertThrowsError(try result.get()) { XCTAssertEqual(($0 as? ServerError)?.code, .fileNotFound) }

		// Nothing to do is done at once.
		try await session.perform([])
	}

	/// What comes for a request that was given up is not taken for the answer to the next one.
	func testCancelledRequest() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		var received: [ServerMessage] = []
		let first = Task { try await session.perform([.stat(path: "/a")]) { received.append($0) } }

		await next("@4 STAT /a", from: server)
		first.cancel()

		let result = await first.result

		XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }

		let second = Task { try await session.perform([.stat(path: "/b")]) { received.append($0) } }

		await next("@5 STAT /b", from: server)
		for message in ["402 /a|0|1|||x|", "211 4|516", "402 /b|0|1|||x|", "211 5|0"] { try server.send(message) }
		try await second.value
		XCTAssertEqual(received.count, 1)
	}

	/// The server ignores this for a chat that is over, but has to say so if the command has a tag.
	func testChatIsOver() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		try server.send("331 20|8")
		try server.send("331 21|8")
		try await wait { session.invitations.count == 2 }
		session.decline(session.invitations[1])
		await next("@4 DECLINE 21", from: server)
		session.accept(session.invitations[0])
		await next("@6 WHO 20", from: server)
		for message in ["211 4|540", "211 5|540", "211 6|540"] { try server.send(message) }
		try await wait { session.privateChats[0].hasEnded }
		XCTAssertNil(alerts.current)

		session.startPrivateChat(with: session.publicChat.people[1])
		await next("@7 PRIVCHAT", from: server)
		// Only the first of these is the answer.
		for message in ["330 30", "330 31", "211 7|0"] { try server.send(message) }
		await next("@9 INVITE 8|30", from: server)
		XCTAssertEqual(session.privateChats.last?.chatID, 30)
		for message in ["310 30|7|0|0|0|Alex|guest||||", "311 30", "211 8|0", "211 9|0"] { try server.send(message) }
		try await wait { session.privateChats.last?.isLoading == false }
		XCTAssertEqual(session.privateChats.count, 2)
	}

	func testPingCommand() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		session.submit("/ping", in: session.publicChat)
		await next("@4 PING", from: server)
		try server.send("202 Pong")
		try server.send("211 4|0")
		try await wait { self.notes(of: session).last?.hasPrefix("Received ping reply after ") == true }
		XCTAssertEqual(notes(of: session).count, 1)
	}

	/// What the server refuses, or doesn't answer any more, is not lost.
	func testRefusedTexts() async throws {
		let server = try await startServer(.scripted)
		var isRefusing = true, received: [String] = []
		let work = server.answer(agreement: Self.agreement) { command in
			let name = String(command.prefix { $0 != " " })

			guard ["POST", "MSG", "TOPIC", "BROADCAST"].contains(name) else { return [] }

			received.append(name)

			if !isRefusing {
				try? server.closeConnection()
			}

			return ["516"]
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		try server.send("302 1|8|0|0|0|Zoe|guest|127.0.0.1|||")
		try server.send("305 8|Hello")
		try await wait { session.messages.conversations.count == 1 }

		let conversation = session.messages.conversations[0]

		for refuses in [true, false] {
			isRefusing = refuses

			func expect(_ name: String, _ isRestored: @escaping () -> Bool) async throws {
				try await wait { received.last == name && isRestored() && session.isConnected == refuses }
				XCTAssertEqual(alerts.failure != nil, refuses)
				alerts.dismiss()

				if !refuses {
					session.reconnect()
					try await wait { session.isConnected && !session.publicChat.isLoading }
				}
			}

			session.news.draft = "News"
			session.postNews()
			XCTAssertEqual(session.news.draft, "")
			try await expect("POST") { session.news.draft == "News" }

			session.broadcastDraft = "All"
			session.broadcast()
			try await expect("BROADCAST") { session.broadcastDraft == "All" }

			session.setTopic("Topic", of: session.publicChat)
			try await expect("TOPIC") { session.publicChat.topicDraft == "Topic" }

			if !refuses {
				try server.send("302 1|8|0|0|0|Zoe|guest|127.0.0.1|||")
				try await wait { session.recipient(of: conversation) != nil }
			}

			// What was typed meanwhile comes after it.
			session.reply("How are you?", to: conversation)
			XCTAssertEqual(conversation.messages.count, 2)
			conversation.draft = "And"
			try await expect("MSG") { conversation.draft == "How are you?\nAnd" }
			XCTAssertEqual(conversation.messages.map(\.text.string), ["Hello"])
		}

		XCTAssertEqual(received.count, 8)
	}

	/// The server would close the connection.
	func testTooLongCommand() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let text = String(repeating: "x", count: 262_144)
		let error = await perform(.postNews(text), in: session).value

		XCTAssertEqual(error, ServerError(code: .contentRefused, text: ""))
		session.news.draft = text
		session.postNews()
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(session.news.draft, text)
		XCTAssertEqual(alerts.failure?.title, "Scripted: Content Refused")

		try server.send("210 \(Self.agreement)|protocol=1.2.1 command=300000 text=65536")
		try await wait { session.protocolVersion == "1.2.1" }

		let post = perform(.postNews(text), in: session)
		let command = await server.nextCommand()

		XCTAssertEqual(command?.utf8.count, 262_144 + "@6 POST ".utf8.count)
		try server.send("211 6|0")

		let secondError = await post.value

		XCTAssertNil(secondError)
	}

	/// After the last tag come those again that are free.
	func testTagsRunOut() async throws {
		let server = try await startServer(.scripted)
		let link = try await Link.open(server.address, certificates: certificates)
		let agreement = try XCTUnwrap(Agreement(Self.agreement, parameters: Self.parameters))
		let requests = TaggedRequests(link, agreement: agreement, tags: 1...4)

		defer { link.close() }

		requests.send(.get(path: "/a", offset: 0))
		requests.send(.users)
		requests.send(.get(path: "/b", offset: 0))
		await next("@1 GET /a|0", from: server)
		await next("@2 USERS", from: server)
		await next("@3 GET /b|0", from: server)

		// A transfer keeps its tag until its own end, unless it was refused. The second command still runs.
		requests.receive(.commandEnded(1, nil))
		requests.receive(.commandEnded(3, failure))
		XCTAssertEqual(requests.unfinished.count, 1)

		for tag in [4, 3] {
			requests.send(.groups)
			await next("@\(tag) GROUPS", from: server)
			requests.receive(.commandEnded(Tag(tag), nil))
		}

		requests.receive(.transferEnded(1, nil))

		for tag in [4, 1] {
			requests.send(.groups)
			await next("@\(tag) GROUPS", from: server)
			requests.receive(.commandEnded(Tag(tag), nil))
		}

		requests.removeAll()
		XCTAssertNil(requests.current)
	}

	// MARK: - Transfers

	private func upload(_ name: String, in session: Session) throws -> Transfer {
		let source = try makeFolder("Source").appending(path: name)

		try Data("content".utf8).write(to: source)
		session.transfers.upload(source, to: "/")

		return try XCTUnwrap(session.transfers.transfers.last)
	}

	/// The server names each transfer, so that nothing is mixed up.
	func testQueue() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let checksum = "040f06fd774092478d450774f5ba30c5da78acc8"
		let first = try upload("file", in: session)

		await next("@4 PUT /file|7|\(checksum)", from: server)
		try server.send("401 /file|2|tag=4")
		try server.send("211 4|0")
		try await wait { first.state == .queuedByServer(position: 2) }
		session.transfers.remove(first)

		// The same path again. What still comes for the first one is not about this.
		let second = try upload("file", in: session)

		await next("@5 PUT /file|7|\(checksum)", from: server)
		for message in ["401 /file|3|tag=5", "211 5|0", "401 /file|1|tag=4", "400 /file|0|old|tag=4", "401 /file|9", "405 /file|1|500|tag=4"] {
			try server.send(message)
		}

		// An error without a tag is about nothing that the client knows.
		try server.send("500 Command Failed")
		try server.send("516 Permission Denied")
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.title, "Scripted: Permission Denied")
		alerts.dismiss()
		XCTAssertNil(alerts.current)
		XCTAssertEqual(second.state, .queuedByServer(position: 3))

		// It is asked once more why this has failed.
		try server.send("405 /file|1|500|tag=5")
		await next("@6 PUT /file|7|\(checksum)", from: server)
		try server.send("401 /file|7|tag=6")
		try server.send("211 6|0")
		try await wait { second.state == .queuedByServer(position: 7) }
		try server.send("405 /file|1|521|tag=6")
		try await wait { second.state == .stopped }
		XCTAssertEqual(alerts.failure?.title, "file: File or Folder Exists")
		alerts.dismiss()

		// The end of a command that the server had accepted at first.
		let third = try upload("other", in: session)

		await next("@7 PUT /other|7|\(checksum)", from: server)
		try server.send("401 /other|1|tag=7")
		try server.send("211 7|500")
		try await wait { third.state == .stopped }
	}

	/// The server tells how an upload has ended after everything was sent, so nobody has to look for the file.
	func testEndOfUpload() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)
		let checksum = "040f06fd774092478d450774f5ba30c5da78acc8"
		let put = { (tag: Int) in "@\(tag) PUT /file|7|\(checksum)" }
		let answer = { (tag: Int, offset: Int, code: Int) in
			await self.next(put(tag), from: server)
			for message in ["400 /file|\(offset)|hash|tag=\(tag)", "211 \(tag)|0"] { try server.send(message) }
			// The client says nothing until it knows the end.
			try await self.wait { session.transfers.transfers.last?.hasSentItem == true }
			try server.send("405 /file|1|\(code)|tag=\(tag)")
		}

		// Another file has got the name.
		let first = try upload("file", in: session)

		try await answer(4, 0, 521)
		try await wait { first.state == .stopped }
		XCTAssertTrue(first.failure?.contains("another file") == true)
		alerts.dismiss()
		session.transfers.remove(first)

		// The rest is sent once more.
		let second = try upload("file", in: session)

		try await answer(5, 0, 500)
		try await answer(6, 3, 0)
		try await wait { second.state == .finished }
		XCTAssertEqual(second.unconfirmedFileCount, 0)
		session.transfers.remove(second)
		await next("@7 LIST /", from: server)

		// But not everything.
		let third = try upload("file", in: session)

		try await answer(8, 0, 500)
		await next(put(9), from: server)
		for message in ["400 /file|0|hash|tag=9", "211 9|0"] { try server.send(message) }
		try await wait { third.state == .stopped }
		XCTAssertEqual(alerts.failure?.title, "file: Server Error")
	}

	/// Without the capability, an error without a tag is about an upload in the queue of the server.
	func testQueueWithoutCapability() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server, agreement: "x1 draft=1")

		session.settings.queuesTransfers = false
		// There is none, so this means nothing.
		try server.send("500 Command Failed")

		let first = try upload("one", in: session)

		while let command = await server.nextCommand(), !command.hasPrefix("@4 PUT /one|") {}
		// It is in the queue before its command has ended, and other commands keep waiting.
		try server.send("401 /one|1")

		let deletion = perform(.delete(path: "/a"), in: session)

		await next("@5 DELETE /a", from: server)
		try server.send("211 4|0")
		try server.send("500 Command Failed")
		while let command = await server.nextCommand(), !command.hasPrefix("@6 PUT /one|") {}
		try server.send("211 5|520")

		let error = await deletion.value

		XCTAssertEqual(error?.code, .fileNotFound)
		try server.send("401 /one|4")
		try server.send("211 6|0")
		try await wait { first.state == .queuedByServer(position: 4) }
		XCTAssertNil(alerts.current)

		let second = try upload("two", in: session)

		while let command = await server.nextCommand(), !command.hasPrefix("@7 PUT /two|") {}
		try server.send("401 /two|5")
		try server.send("211 7|0")
		try await wait { second.state == .queuedByServer(position: 5) }
		try server.send("500 Command Failed")
		try await wait { self.alerts.failure != nil }
		XCTAssertTrue(alerts.failure?.message.contains("does not say which one") == true)
		XCTAssertEqual(first.state, .queuedByServer(position: 4))
		XCTAssertEqual(second.state, .queuedByServer(position: 5))
	}

	// MARK: - Users

	/// Servers for Wired 1.2 can hide addresses. Then anybody could be the guest who has left.
	func testUsersWithoutAddress() async throws {
		let server = try await startServer(.scripted)
		let session = try await logIn(to: server)

		for message in ["303 1|8", "303 1|9", "302 1|8|0|0|0|Mira|mira|||||member=1|extended=1", "302 1|9|0|0|0|Noor|guest|||||member=0|extended=0", "300 1|9|here"] {
			try server.send(message)
		}

		try await wait { self.notes(of: session).last == "Noor: here" }

		let (mira, noor) = (session.publicChat.people[1], session.publicChat.people[2])

		XCTAssertEqual([mira.isMember, mira.isExtended, noor.isMember, noor.isExtended], [true, true, false, false])
		XCTAssertNil(session.publicChat.people[0].isMember)

		let conversations = [session.conversation(with: mira), session.conversation(with: noor)]

		for message in ["303 1|8", "303 1|9", "302 1|10|0|0|0|Mira|mira|||||member=1", "302 1|11|0|0|0|Noor|guest|||||member=0", "300 1|11|again"] {
			try server.send(message)
		}

		try await wait { self.notes(of: session).last == "Noor: again" }
		XCTAssertEqual(session.recipient(of: conversations[0])?.id, 10)
		XCTAssertNil(session.recipient(of: conversations[1]))
	}
}
