import SwiftUI
import XCTest

@testable import WiredMacKit

/// What the view of a chat has drawn last beside a line.
private final class Drawn {
	var icon: Icon?
	var count = 0
}

private struct DrawnTranscript: View {
	let session: Session
	let drawn: Drawn

	var body: some View {
		TranscriptView(transcript: session.publicChat.transcript, look: ChatLook(), icon: { person in
			drawn.icon = session.icon(of: person)
			drawn.count += 1

			return drawn.icon
		}, iconRevision: session.iconRevision, controller: session.publicChat.transcriptController)
	}
}

/// The pictures of those who have written something, also while they are not online.
final class AuthorPictureTests: ViewTestCase {
	/// What the scripted server knows, and what it was asked for.
	private var people: [String] = []
	private var entries: [String] = []
	private var store = "A"
	private var commands: [String] = []

	/// Small pictures of one color.
	private enum Color: UInt32, CaseIterable {
		case red = 0xFF0000, green = 0x00FF00, blue = 0x0000FF
	}

	private func image(_ color: Color, side: Int = 16) -> Data {
		let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

		context.setFillColor(red: color == .red ? 1 : 0, green: color == .green ? 1 : 0, blue: color == .blue ? 1 : 0, alpha: 1)
		context.fill([CGRect(x: 0, y: 0, width: side, height: side)])

		return context.makeImage()!.file(as: .png)!
	}

	private func icon(_ color: Color) -> Icon {
		Icon(image(color))!
	}

	private func color(_ icon: Icon?) -> Color? {
		icon.flatMap { colors(in: NSBitmapImageRep(cgImage: $0.image)).first }
	}

	private func colors(in bitmap: NSBitmapImageRep) -> Set<Color> {
		var result: Set<Color> = []

		for x in 0..<bitmap.pixelsWide {
			for y in 0..<bitmap.pixelsHigh {
				guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.9 else { continue }

				let parts = [color.redComponent, color.greenComponent, color.blueComponent]

				if let index = parts.firstIndex(where: { $0 > 0.8 }), parts.filter({ $0 < 0.35 }).count == 2 {
					result.insert(Color.allCases[index])
				}
			}
		}

		return result
	}

	private func user(_ id: Int, _ nick: String, _ login: String, _ color: Color? = nil, isMember: Bool? = true) -> String {
		"\(id)|0|0|0|\(nick)|\(login)||||\(color.map { image($0).base64EncodedString() } ?? "")" + (isMember.map { "|member=\($0 ? 1 : 0)" } ?? "")
	}

	private func entry(_ id: Int, _ text: String, by nick: String, _ login: String, isMember: Bool = true) -> String {
		"\(id)|say|2026-12-28T10:00:0\(id % 10)+00:00|\(nick)|\(login)|\(text)|member=\(isMember ? 1 : 0)"
	}

	private func startServer(agreement: String? = "x1 draft=1 rights=1 transfers=1 entries=1 change=1") async throws -> TestServer {
		let server = try await startServer(.scripted)
		let answers = server.answer(agreement: agreement, parameters: "protocol=1.2 command=262144 text=65536 store=\(self.store) history=604800 latest=25 edit=900",
			people: self.people) { [unowned self] command in
			commands.append(command)

			return command.hasPrefix("ENTRIES c1") ? entries.map { "350 c1|\($0)" } + ["211 0|more=0"] : command == "NEWS" ? ["321 "] : []
		}

		addTeardownBlock { answers.cancel() }

		return server
	}

	/// The color of the picture beside a line.
	private func color(of text: String, in session: Session) throws -> Color? {
		let line = try XCTUnwrap(session.publicChat.transcript.entries.first { $0.content.text.string == text }, text)

		return color(session.icon(of: try XCTUnwrap(line.person)))
	}

	private func waitForLines(_ session: Session) async throws {
		try await wait { session.publicChat.transcript.entries.count { $0.number != nil } == self.entries.count }
	}

	private func files(_ folder: URL) -> [URL] {
		CachedFile.all(in: folder).map(\.url)
	}

	/// After the first login, with another connection of the same user.
	func testFirstLogin() async throws {
		people = [user(8, "Alex", "alex", .blue), user(9, "Alex", "alex", .red), user(10, "Ally", "alex", .green), user(11, "Al", "alex")]
		entries = [entry(1, "same", by: "Alex", "alex"), entry(2, "second", by: "Ally", "alex"), entry(3, "older", by: "Alexander", "alex"), entry(4, "bare", by: "Al", "alex")]

		let session = try await logIn("Alex", to: startServer(), login: "alex")

		try await waitForLines(session)
		XCTAssertEqual(try ["same", "second", "older", "bare"].map { try color(of: $0, in: session) }, [.red, .green, .green, .green])
		XCTAssertEqual(session.publicChat.transcript.entries.compactMap(\.content.nick), ["Alex", "Ally", "Alexander", "Al"])

		// The same for boards and the last connects.
		XCTAssertEqual(color(session.icon(ofAuthor: "Alex", login: "alex", isMember: true)), .red)
		XCTAssertNil(session.icon(ofAuthor: "Alex", login: "alex", isMember: false))
	}

	/// The real server lists the own picture before the stored lines, also after it was started again.
	func testOwnLines() async throws {
		let server = try await startServer(.wired, version: .extended)
		let first = try await logIn("Alex", to: server, login: "admin", image: image(.red))

		first.submit("Good evening", in: first.publicChat)
		try await wait { first.publicChat.transcript.entries.contains { $0.content.text.string == "Good evening" && $0.number != nil } }
		first.close()
		try await server.order("restart")

		for nick in ["Alex", "Alexander"] {
			let session = try await logIn(nick, to: server, login: "admin", image: image(.red))

			try await wait { session.publicChat.transcript.entries.contains { $0.content.text.string == "Good evening" } }
			XCTAssertEqual(try color(of: "Good evening", in: session), .red, nick)
			session.close()
		}
	}

	/// Lines on the screen get a picture later, and lose it again, without another request and without moving.
	func testLaterPictures() async throws {
		people = [user(9, "Alex", "alex")]
		entries = (1...40).map { entry($0, "Line \($0)", by: "Mira", "mira") }

		let server = try await startServer()
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "alex", password: "secret")

		_ = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)
		model.connect()
		try await wait { model.sessions.last?.publicChat.isLoading == false }

		let session = try XCTUnwrap(model.sessions.last), chat = session.publicChat, textView = chat.transcriptController.textView

		try await waitForLines(session)
		try await wait { textView.string.contains("Line 40") && textView.visibleRect.height > 100 }
		// The name of the author is at the beginning.
		textView.scrollToBeginningOfDocument(nil)

		func drawnColors() throws -> Set<Color> {
			let bitmap = try XCTUnwrap(textView.bitmapImageRepForCachingDisplay(in: textView.visibleRect))

			textView.cacheDisplay(in: textView.visibleRect, to: bitmap)

			return colors(in: bitmap)
		}

		func change(_ messages: String..., to color: Color?, line: UInt = #line) async throws {
			let (position, revision) = (textView.visibleRect, chat.transcript.revision)

			try messages.forEach(server.send)
			try await wait(line: line) { (try? drawnColors()) == (color.map { [$0] } ?? []) }
			XCTAssertEqual(textView.visibleRect, position, line: line)
			XCTAssertEqual(chat.transcript.revision, revision, line: line)
		}

		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(try drawnColors(), [])

		let count = commands.count

		try await change("302 1|\(user(20, "Mimi", "mira", .red))", to: .red)
		try await change("340 20|\(image(.blue).base64EncodedString())", to: .blue)

		// Another connection without a picture says nothing about it, and nor does it when somebody leaves.
		try await change("302 1|\(user(21, "Mira", "mira"))", to: .blue)
		try await wait { chat.people.count == 3 }
		XCTAssertEqual(try drawnColors(), [.blue])
		try await change("303 1|21", "303 1|20", to: .blue)
		try await wait { chat.people.count == 1 }
		XCTAssertEqual(try drawnColors(), [.blue])
		try await change("302 1|\(user(22, "Mira", "mira", .green))", to: .green)
		try await change("340 22|", to: nil)
		try await change("303 1|22", to: nil)
		try await wait { chat.people.count == 1 }
		XCTAssertEqual(try drawnColors(), [])
		XCTAssertEqual(commands.count, count)
	}

	/// The view draws again by itself.
	func testDrawing() async throws {
		people = [user(9, "Alex", "alex")]
		entries = [entry(1, "one", by: "Mira", "mira")]

		let server = try await startServer()
		let session = try await logIn("Alex", to: server, login: "alex")
		let drawn = Drawn()

		try await waitForLines(session)
		_ = openWindow(NSHostingView(rootView: DrawnTranscript(session: session, drawn: drawn)), width: 500, height: 300)
		try await wait { drawn.count > 0 }
		XCTAssertNil(drawn.icon)
		try server.send("302 1|\(user(20, "Mira", "mira", .red))")
		try await wait { self.color(drawn.icon) == .red }
		try server.send("340 20|\(image(.blue).base64EncodedString())")
		try await wait { self.color(drawn.icon) == .blue }
		try server.send("340 20|")
		try await wait { drawn.icon == nil }
	}

	/// Messages from before a reconnect have the picture that the author has afterwards.
	func testReconnection() async throws {
		people = [user(9, "Alex", "alex", .red), user(12, "Mira", "mira", .green)]
		entries = [entry(1, "one", by: "Alex", "alex"), entry(2, "two", by: "Mira", "mira")]

		let server = try await startServer()
		let session = try await logIn("Alex", to: server, login: "alex")

		session.settings.reconnectsAutomatically = true
		try await waitForLines(session)
		XCTAssertEqual(try color(of: "two", in: session), .green)
		people = [user(9, "Alex", "alex", .blue)]
		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertEqual(try ["one", "two"].map { try color(of: $0, in: session) }, [.red, .green])
		try await wait { session.isConnected && !session.publicChat.isLoading }
		XCTAssertEqual(try ["one", "two"].map { try color(of: $0, in: session) }, [.blue, .green])
	}

	/// The pictures are still there when the application is started again, until they are removed or the server has other data.
	func testRestart() async throws {
		let folder = try makeFolder("Members")

		func logIn() async throws -> (Session, TestServer) {
			let server = try await startServer()
			let session = try await self.logIn("Alex", to: server, login: "alex", memberIconCache: MemberIconCache(folder: folder))

			try await waitForLines(session)

			return (session, server)
		}

		// Another port is another server.
		func restart(_ session: Session, _ server: TestServer) async throws -> Session {
			session.close()

			let credentials = Credentials(login: "alex", password: "secret")
			let login = try await Login(to: server.address, with: credentials, as: Profile(nick: "Alex", status: ""), certificates: certificates)
			let next = Session(login, address: server.address, credentials: credentials, settings: session.settings, certificates: certificates, alerts: alerts,
				reservedPaths: ReservedPaths(), memberIconCache: MemberIconCache(folder: folder))

			addTeardownBlock { @MainActor in next.close() }
			try await waitForLines(next)

			return next
		}

		people = [user(9, "Alex", "alex"), user(12, "Mira", "mira", .green), user(13, "Zoe", "zoe", .blue), user(14, "Noor", "guest", .red, isMember: false)]
		entries = [entry(1, "one", by: "Mira", "mira"), entry(2, "two", by: "Zoe", "zoe"), entry(3, "three", by: "Noor", "guest", isMember: false)]

		let (first, server) = try await logIn()

		try await wait { self.files(folder).count == 2 }
		people = [user(9, "Alex", "alex")]

		let second = try await restart(first, server)

		try await wait { (try? self.color(of: "one", in: second)) == .green }
		XCTAssertEqual(try ["two", "three"].map { try color(of: $0, in: second) }, [.blue, nil])

		// Zoe removes hers while somebody sees it, and Mira while nobody does.
		try server.send("302 1|\(user(15, "Zoe", "zoe", .blue))")
		try server.send("340 15|")
		try await wait { self.files(folder).count == 1 }
		people = [user(9, "Alex", "alex"), user(16, "Mira", "mira")]

		let third = try await restart(second, server)

		try await wait { self.files(folder).isEmpty }
		XCTAssertEqual(try ["one", "two"].map { try color(of: $0, in: third) }, [nil, nil])

		// Other data of the server.
		try server.send("340 16|\(image(.red).base64EncodedString())")
		try await wait { self.files(folder).count == 1 }
		(people, store) = ([user(9, "Alex", "alex")], "B")

		let fourth = try await restart(third, server)

		try await wait { self.files(folder).isEmpty }
		XCTAssertNil(try color(of: "one", in: fourth))
	}

	/// Anybody can be a guest with the nick of another one, or have any nick on a server that tells nothing about members.
	func testGuests() async throws {
		people = [user(9, "Alex", "alex"), user(12, "Noor", "guest", .green, isMember: false), user(13, "Mira", "mira", .red)]
		entries = [entry(1, "one", by: "Noor", "guest", isMember: false), entry(2, "two", by: "Mira", "guest", isMember: false)]

		let server = try await startServer()
		let session = try await logIn("Alex", to: server, login: "alex")

		try await waitForLines(session)
		XCTAssertEqual(try ["one", "two"].map { try color(of: $0, in: session) }, [nil, nil])

		// What a guest says now has the picture, also when the guest has left.
		try server.send("300 1|12|three|id=3|time=2026-12-28T11:00:00+00:00")
		try server.send("303 1|12")
		try await wait { session.publicChat.people.count == 2 }
		XCTAssertEqual(try color(of: "three", in: session), .green)
	}

	func testOldServer() async throws {
		people = [user(9, "Alex", "alex", isMember: nil), user(12, "Mira", "mira", .red, isMember: nil)]

		let server = try await startServer(agreement: nil)
		let session = try await logIn("Alex", to: server, login: "alex")

		XCTAssertEqual(color(session.icon(ofLogin: "mira")), .red)
		try server.send("300 1|12|one")
		try server.send("302 1|\(user(13, "Mira", "mira", .blue, isMember: nil))")
		try await wait { session.publicChat.people.count == 3 }
		XCTAssertEqual(try color(of: "one", in: session), .red)
		XCTAssertNil(session.icon(ofLogin: "mira"))
		try server.send("303 1|12")
		try server.send("303 1|13")
		try await wait { session.publicChat.people.count == 1 }
		XCTAssertEqual(try color(of: "one", in: session), .red)
		XCTAssertNil(session.icon(ofLogin: "mira"))
	}

	/// Only pictures count for the limit, and what happens while the disk is read is newer than that.
	func testManyMembers() async throws {
		let address = ServerAddress(host: "harbor.example.com"), cache = MemberIconCache(folder: try makeFolder("Members"))
		let nobody = Dictionary(uniqueKeysWithValues: (1...600).map { ("bare \($0)", Icon?.none) })

		await cache.save(["mira": icon(.red), "zoe": icon(.green), "noor": icon(.red)], of: CacheSection(server: address, store: "A"))

		let icons = MemberIcons(server: address, cache: cache)
		var isLoaded = false

		icons.didLoad = { isLoaded = true }
		icons.connectionBegan(store: "A")
		icons.update(["zoe": nil, "noor": icon(.blue)])
		icons.update(nobody)
		try await wait { isLoaded }
		icons.update(nobody)
		XCTAssertEqual(["mira", "zoe", "noor"].map { color(icons[$0]) }, [.red, nil, .blue])

		// The one that was seen first goes.
		for number in 1..<MemberIconCache.usualCount {
			icons.update(["member \(number)": icon(.green)])
		}

		XCTAssertEqual(["mira", "noor", "member 1"].map { color(icons[$0]) }, [nil, .blue, .green])
	}

	// MARK: - Files

	func testFiles() async throws {
		let folder = try makeFolder("Members"), cache = MemberIconCache(folder: folder, maximumCount: 3)
		let harbor = CacheSection(server: ServerAddress(host: "harbor.example.com"), store: "one"), other = CacheSection(server: ServerAddress(host: "other.example.com"), store: "one")

		func logins(_ section: CacheSection) async -> [String] {
			await cache.members(of: section).map(\.login)
		}

		for login in ["mira", "../zoe", "alex"] {
			await cache.save([login: icon(.red)], of: harbor)
			try await Task.sleep(for: .milliseconds(5))
		}

		var known = await logins(harbor)

		XCTAssertEqual(known, ["alex", "../zoe", "mira"])

		for url in files(folder) {
			XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
			XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)
		}

		// The one that was not seen for the longest time goes, whichever server it is from.
		await cache.save(["mira": icon(.red)], of: harbor)
		try await Task.sleep(for: .milliseconds(5))
		await cache.save(["noor": icon(.blue)], of: other)
		known = await logins(harbor)
		XCTAssertEqual(known, ["mira", "alex"])
		known = await logins(other)
		XCTAssertEqual(known, ["noor"])

		// What is no picture is not shown.
		try Data("x".utf8).write(to: try XCTUnwrap(files(harbor.folder(in: folder)).first))
		known = await logins(harbor)
		XCTAssertEqual(known, ["mira"])

		let small = MemberIconCache(folder: folder, maximumSize: 1)

		await small.save(["alex": icon(.red)], of: harbor)
		XCTAssertEqual(files(folder), [])
	}
}
