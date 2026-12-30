import SwiftUI
import XCTest

@testable import WiredMacKit

/// Pictures as they are sent and loaded, mostly with a real server for Wired 1.2.
final class PictureTests: ViewTestCase {
	override class var serverVersion: TestServer.Version { .extended }

	private static let agreement = "x1 draft=1 entries=1 pictures=1 rights=1"
	private static let parameters = "protocol=1.2 command=262144 text=65536 store=a history=600 latest=25 edit=900 pictures=2 picture-size=5000"

	private func fileCount(_ folder: URL) -> Int {
		(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).count { !$0.hasDirectoryPath }
	}

	/// Chooses pictures and waits until they can be sent.
	private func add(_ pictures: [Data], to draft: PictureDraft, of session: Session, name: String = "Harbor.png") async throws {
		draft.add(pictures.map { .data($0, name: name) }, maximumCount: session.maximumPictureCount)
		try await wait { draft.readingCount == 0 }
	}

	/// The last line of the public chat that has pictures.
	private func line(_ session: Session) -> Transcript.Entry? {
		session.publicChat.transcript.entries.last { !$0.pictures.isEmpty }
	}

	private func picture(_ session: Session, _ index: Int = 0) throws -> RemotePicture {
		let line = try XCTUnwrap(line(session))

		return session.pictures.picture(line.pictures[index], of: line.number)
	}

	private func problem(_ picture: RemotePicture) -> PictureError? {
		if case .failed(let error) = picture.state { error } else { nil }
	}

	private func isWaiting(_ picture: RemotePicture) -> Bool {
		if case .waiting = picture.state { true } else { false }
	}

	/// A scripted server that takes and has any pictures. What `answers` returns for a command comes instead of the usual answer.
	private func startScript(with capabilities: String = "", _ answers: @escaping (String) -> [String]? = { _ in nil }) async throws -> (server: TestServer, session: Session) {
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: Self.agreement + capabilities, parameters: Self.parameters) { command in
			if let answer = answers(command) { return answer }

			return switch command.prefix(while: { $0 != " " }) {
			case "ATTACH": ["403 31|nothing", "404 31|0"]
			case "PICTURE": ["403 \(command.dropFirst(8))|nothing"]
			default: []
			}
		}

		addTeardownBlock { work.cancel() }

		return (server, try await logIn("Alex", to: server, login: "admin"))
	}

	// MARK: - Chat

	func testChat() async throws {
		let server = try await startServer(.wired), folder = try makeFolder("Pictures")

		// Pictures of the public chat are also among the files.
		try await server.order("attachments")

		let admin = try await logIn("Alex", to: server, login: "admin"), guest = try await logIn("Mira", to: server, pictureCache: PictureCache(folder: folder))
		let content = try TestPicture.photo(.png), animation = TestPicture.animation()
		let draft = admin.publicChat.pictures

		XCTAssertTrue(admin.canSendPictures)
		XCTAssertFalse(guest.canSendPictures)
		try await add([content, animation], to: draft, of: admin)
		admin.publicChat.draft = "The harbor"
		admin.submit(admin.publicChat.draft, in: admin.publicChat)
		await Task.yield()
		XCTAssertTrue(draft.isSending)
		// Nothing is lost before the server has it.
		XCTAssertEqual(admin.publicChat.draft, "The harbor")
		try await wait { self.line(admin) != nil && self.line(guest) != nil && !draft.isSending }
		XCTAssertNil(draft.problem)
		XCTAssertTrue(draft.isEmpty)
		XCTAssertTrue(admin.publicChat.draft.isEmpty)

		let line = try XCTUnwrap(line(guest))

		XCTAssertEqual(line.content.text.string, "The harbor")
		XCTAssertEqual(line.pictures.map(\.kind), [.png, .gif])
		XCTAssertEqual(line.pictures.map(\.dimensions), [PictureDimensions(width: 80, height: 60), PictureDimensions(width: 60, height: 40)])
		XCTAssertEqual(line.pictures.map(\.name), ["Picture.png", "Picture.gif"])
		XCTAssertTrue(line.pictures[0].isPublic)

		// The user sees the own ones at once, and the others when they appear.
		XCTAssertNotNil(try picture(admin).shown)

		let first = try picture(guest), second = try picture(guest, 1)

		XCTAssertTrue(isWaiting(first))
		guest.pictures.appear(first)
		guest.pictures.appear(second)
		try await wait { first.shown != nil && second.shown != nil }
		XCTAssertEqual(first.shown?.image.width, 80)
		XCTAssertEqual(first.shown?.isAnimated, false)
		XCTAssertEqual(second.shown?.file.frameCount, 3)
		XCTAssertEqual(second.shown?.file.data, animation)
		XCTAssertNil(first.shown?.file.data.range(of: Data("Secret".utf8)))
		XCTAssertEqual(fileCount(folder), 2)

		// It is not loaded twice, also after the connection was lost.
		admin.settings.reconnectsAutomatically = true
		guest.settings.reconnectsAutomatically = true
		try await server.order("restart")
		try await wait { [admin, guest].allSatisfy { $0.isConnected && $0.connectionCount == 2 && self.line($0) != nil && !$0.publicChat.isLoading } }
		XCTAssertTrue(try picture(guest) === first)
		XCTAssertNotNil(first.shown)

		// The entry goes, and with it everything that was kept.
		admin.delete(try XCTUnwrap(self.line(admin)))
		try await wait { self.line(guest) == nil && self.fileCount(folder) == 0 }
		XCTAssertEqual(problem(first), .gone)
	}

	/// A picture without words, and a text that is taken away later.
	/// The names of files can tell a place or a time, so they only go with the other details. They aren't translated.
	func testNames() async throws {
		var names: [String] = []
		let (_, session) = try await startScript { command in
			if command.hasPrefix("ATTACH ") {
				names.append(String(command.dropFirst(7).prefix { $0 != "\u{1C}" && $0 != "|" }))
			}

			return nil
		}
		let draft = session.publicChat.pictures, photo = try TestPicture.photo()

		try await wait { session.canSendPictures }
		try await add([photo], to: draft, of: session, name: "Berlin 2026-12-27.jpeg")

		for removesDetails in [true, false] {
			session.settings.pictureOptions.removesDetails = removesDetails

			// The message fails, and the picture is not sent again as long as it is the same with this name.
			for _ in 1...2 {
				_ = await draft.send(with: session) { _ in throw ServerError(code: .contentRefused, text: "") }
			}
		}

		XCTAssertEqual(names, ["Picture.jpg", "Berlin 2026-12-27.jpg"])
	}

	func testTextIsNotNecessary() async throws {
		let server = try await startServer(.wired)
		let admin = try await logIn("Alex", to: server, login: "admin"), chat = admin.publicChat

		try await add([TestPicture.photo(.png)], to: chat.pictures, of: admin)
		admin.submit(chat.draft, in: chat)
		// The line can come before the server has confirmed it.
		try await wait { self.line(admin) != nil && !chat.pictures.isSending }
		XCTAssertEqual(line(admin)?.content.text.string, "")

		try await add([TestPicture.photo(.png)], to: chat.pictures, of: admin)
		chat.draft = "Words"
		admin.submit(chat.draft, in: chat)
		try await wait { self.line(admin)?.content.text.string == "Words" }
		chat.edit(try XCTUnwrap(line(admin)))
		XCTAssertNotNil(chat.editing)
		admin.submit("", in: chat)
		try await wait { chat.editing == nil }
		try await wait { self.line(admin)?.content.text.string == "" }
		XCTAssertEqual(line(admin)?.pictures.count, 1)
		// Nothing else can be empty.
		admin.submit("", in: chat)
		XCTAssertEqual(chat.transcript.entries.count { !$0.pictures.isEmpty }, 2)
	}

	/// The server deletes these soon, so they never get to the disk.
	func testPrivateMessages() async throws {
		let server = try await startServer(.wired), folder = try makeFolder("Pictures")
		let admin = try await logIn("Alex", to: server, login: "admin"), guest = try await logIn("Mira", to: server, pictureCache: PictureCache(folder: folder))

		try await wait { admin.publicChat.people.count == 2 }

		let mira = try XCTUnwrap(admin.publicChat.people.first { $0.nick == "Mira" })
		let conversation = admin.conversation(with: mira)

		XCTAssertEqual(mira.isExtended, true)
		try await add([TestPicture.photo(.png)], to: conversation.pictures, of: admin)
		conversation.draft = "psst"
		admin.reply(conversation.draft, to: conversation)
		try await wait { guest.messages.conversations.first?.messages.count == 1 && conversation.messages.count == 1 }
		XCTAssertTrue(conversation.draft.isEmpty)
		XCTAssertTrue(conversation.pictures.isEmpty)

		let message = try XCTUnwrap(guest.messages.conversations.first?.messages.first)
		let picture = guest.pictures.picture(try XCTUnwrap(message.pictures.first), of: nil)

		XCTAssertEqual(message.text.string, "psst")
		XCTAssertEqual(picture.picture.name, "Picture.png")
		XCTAssertFalse(picture.picture.isPublic)
		guest.pictures.appear(picture)
		try await wait { picture.shown != nil }
		XCTAssertEqual(fileCount(folder), 0)
		XCTAssertNotNil(admin.pictures.picture(try XCTUnwrap(conversation.messages[0].pictures.first), of: nil).shown)
	}

	/// The numbers of a new store mean something else.
	func testNewStore() async throws {
		let server = try await startServer(.wired), folder = try makeFolder("Pictures")
		let admin = try await logIn("Alex", to: server, login: "admin", pictureCache: PictureCache(folder: folder))

		try await add([TestPicture.photo(.png)], to: admin.publicChat.pictures, of: admin)
		admin.submit("", in: admin.publicChat)
		try await wait { self.line(admin) != nil }

		let id = try picture(admin).id
		// Another application of the same user has nothing yet.
		let other = try await logIn("Zoe", to: server, login: "admin", pictureCache: PictureCache(folder: folder))

		try await wait { self.line(other) != nil }

		let remote = try picture(other)

		other.pictures.appear(remote)
		try await wait { remote.shown != nil }
		XCTAssertEqual(fileCount(folder), 1)
		other.close()
		admin.settings.reconnectsAutomatically = true
		try await server.order("reset")
		try await wait { admin.isConnected && self.fileCount(folder) == 0 }
		XCTAssertNil(admin.pictures.picture(Picture(id: id, kind: .png, size: 1, name: "", dimensions: PictureDimensions(width: 1, height: 1)), of: nil).shown)
	}

	/// The pictures come back with a backup, also for somebody who was connected all the time.
	func testRestore() async throws {
		for resetsBefore in [true, false] {
			let server = try await startServer(.wired)
			let admin = try await logIn("Alex", to: server, login: "admin"), other = try await logIn("Zoe", to: server, login: "admin")

			try await add([TestPicture.photo(.png)], to: admin.publicChat.pictures, of: admin)
			admin.submit("", in: admin.publicChat)
			try await wait { self.line(admin) != nil && self.line(other) != nil }

			let sessions = [admin, other], old = try sessions.map { try picture($0) }

			sessions.forEach { $0.settings.reconnectsAutomatically = true }

			for (index, order) in (resetsBefore ? ["backup", "reset", "restore"] : ["backup", "restore"]).enumerated() {
				try await server.order(order)
				try await wait { sessions.allSatisfy { $0.isConnected && $0.connectionCount == index + 2 && !$0.publicChat.isLoading && (self.line($0) == nil) == (order == "reset") } }
			}

			for (session, old) in zip(sessions, old) {
				let picture = try picture(session)

				XCTAssertEqual(problem(old), .gone)
				XCTAssertTrue(isWaiting(picture))
				session.pictures.appear(picture)
				try await wait { picture.shown != nil }
			}
		}
	}

	/// The same on the screen, where the views of the old lines are still there for a moment.
	func testRestoreOnScreen() async throws {
		let server = try await startServer(.wired)
		let session = try await logIn("Alex", to: server, login: "admin"), chat = session.publicChat
		let window = openWindow(NSHostingView(rootView: ChatView(model: try makeModel(bookmarks: []), session: session, chat: chat)), width: 900, height: 700)

		func isSeen() -> Bool {
			guard let line = line(session) else { return false }

			let picture = session.pictures.picture(line.pictures[0], of: line.number)

			return picture.shown != nil && picture.viewCount == 1
		}

		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		session.submit("", in: chat)
		try await wait { isSeen() }

		let old = try picture(session)

		session.settings.reconnectsAutomatically = true
		try await server.order("backup")
		try await wait { session.isConnected && session.connectionCount == 2 && isSeen() }
		try await server.order("reset")
		try await wait { session.isConnected && session.connectionCount == 3 && !chat.isLoading && self.line(session) == nil && session.canSendPictures }
		try await wait { old.viewCount == 0 }

		// The new one has the same number.
		let animation = TestPicture.animation()

		try await add([animation], to: chat.pictures, of: session)
		session.submit("", in: chat)
		try await wait { isSeen() }
		XCTAssertEqual(try picture(session).id, old.id)
		XCTAssertEqual(try picture(session).picture.size, animation.count)

		try await server.order("restore")
		try await wait { session.isConnected && session.connectionCount == 4 && isSeen() }
		XCTAssertEqual(try picture(session).picture, old.picture)
		XCTAssertFalse(try picture(session) === old)
		XCTAssertEqual(old.viewCount, 0)
		window.contentView = NSView()
	}

	/// Somebody sends the same file again, which has the same number as before.
	func testSamePictureAfterReset() async throws {
		let server = try await startServer(.wired), photo = try TestPicture.photo(.png)
		let admin = try await logIn("Alex", to: server, login: "admin"), other = try await logIn("Zoe", to: server, login: "admin"), sessions = [admin, other]

		try await add([photo], to: admin.publicChat.pictures, of: admin)
		admin.submit("", in: admin.publicChat)
		try await wait { self.line(admin) != nil && self.line(other) != nil }

		let old = try picture(admin).picture

		for session in sessions {
			session.settings.reconnectsAutomatically = true
			session.boards.delay = .milliseconds(50)
			session.shownPage = .boards
		}

		try await server.order("reset")
		try await wait { sessions.allSatisfy { $0.isConnected && $0.connectionCount == 2 && $0.boards.isLoaded && $0.canSendPictures } }
		try await admin.boards.save(BoardChanges(name: "Boats"), of: nil)

		let board = try XCTUnwrap(admin.boards.boards.first { $0.board.name == "Boats" })

		try await wait { board.start != nil && other.boards.boards.contains { $0.board.name == "Boats" } }

		let otherBoard = try XCTUnwrap(other.boards.boards.first { $0.board.name == "Boats" })

		other.boards.select(otherBoard.id)
		try await add([photo], to: admin.boards.pictures(for: board), of: admin)
		admin.boards.setDraft(Boards.Draft(title: "", text: ""), for: board)

		let isPosted = try await admin.boards.post(in: board)

		XCTAssertTrue(isPosted)
		try await wait { otherBoard.topics.count == 1 }

		let entry = otherBoard.topics[0].first, own = admin.pictures.picture(entry.pictures[0], of: entry.id), new = other.pictures.picture(entry.pictures[0], of: entry.id)

		XCTAssertEqual(entry.pictures[0], old)
		XCTAssertNotNil(own.shown)
		XCTAssertTrue(isWaiting(new))
		other.pictures.appear(new)
		try await wait { new.shown != nil }

		// It is kept for this data, and not beside it.
		try await server.order("reset")
		try await wait { self.problem(own) == .gone && self.problem(new) == .gone }
	}

	/// Messages stay when the server has other data, but not what their numbers mean.
	func testNewStoreWithMessages() async throws {
		var store = "a"
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: Self.agreement, parameters: Self.parameters.replacing("store=a", with: "store=\(store)")) { _ in [] }

		defer { work.cancel() }

		let session = try await logIn("Mira", to: server)

		session.settings.pictureOptions.loading = .onClick
		try server.send("302 1|8|0|0|0|Zoe|guest|127.0.0.1|||")
		try server.send("305 8|Look|pictures=31\u{1E}png\u{1E}900\u{1E}Harbor\u{1E}\u{1E}10\u{1E}10")
		try await wait { session.messages.conversations.first?.messages.count == 1 }

		let picture = try XCTUnwrap(session.messages.conversations[0].messages[0].pictures.first)
		let remote = session.pictures.picture(picture, of: nil)

		XCTAssertTrue(isWaiting(remote))
		store = "b"
		try server.closeConnection()
		try await wait { !session.isConnected }
		session.reconnect()
		try await wait { session.isConnected }
		XCTAssertEqual(problem(remote), .gone)
		XCTAssertEqual(problem(session.pictures.picture(picture, of: nil)), .gone)

		// The new one with this number.
		let new = Picture(id: 31, kind: .png, size: 800, name: "Boat", dimensions: picture.dimensions)

		XCTAssertTrue(isWaiting(session.pictures.picture(new, of: nil)))
	}

	// MARK: - Boards

	func testBoards() async throws {
		let server = try await startJoiningServer(version: .extended, with: "boards")
		let folder = try makeFolder("Pictures")
		let admin = try await logIn("Alex", to: server, login: "admin"), guest = try await logIn("Mira", to: server, pictureCache: PictureCache(folder: folder))

		for session in [admin, guest] {
			session.boards.delay = .milliseconds(50)
			session.shownPage = .boards
		}

		try await wait { admin.boards.isLoaded && guest.boards.isLoaded }
		try await admin.boards.save(BoardChanges(name: "Boats"), of: nil)

		let board = try XCTUnwrap(admin.boards.boards.first { $0.board.name == "Boats" })

		try await wait { board.start != nil }
		try await add([TestPicture.photo(.png)], to: admin.boards.pictures(for: board), of: admin)
		admin.boards.setDraft(Boards.Draft(title: "", text: ""), for: board)

		let isPosted = try await admin.boards.post(in: board)
		let topic = try XCTUnwrap(board.selectedTopic)

		XCTAssertTrue(isPosted)
		XCTAssertTrue(admin.boards.pictures(for: board).isEmpty)
		XCTAssertEqual(topic.first.pictures.count, 1)
		// The list has something to show.
		XCTAssertEqual(topic.title, "[Picture]")

		try await add([TestPicture.animation()], to: admin.boards.pictures(for: topic), of: admin)
		admin.boards.setDraft("And this", for: topic)
		admin.boards.reply(to: topic)
		try await wait { !admin.boards.isReplying && topic.replies.last?.pictures.count == 1 }
		XCTAssertTrue(admin.boards.pictures(for: topic).isEmpty)

		// Another user reads it.
		try await wait { guest.boards.boards.contains { $0.board.name == "Boats" } }

		let guestBoard = try XCTUnwrap(guest.boards.boards.first { $0.board.name == "Boats" })

		guest.boards.select(guestBoard.id)
		try await wait { guestBoard.topics.count == 1 }

		let guestTopic = guestBoard.topics[0]

		guest.boards.open(guestTopic)
		try await wait { guestTopic.replies.count == 1 }

		let reply = guestTopic.replies[0], picture = guest.pictures.picture(reply.pictures[0], of: reply.id)

		guest.pictures.appear(picture)
		try await wait { picture.shown?.isAnimated == true }

		// The words of the reply go, and the picture stays.
		try await admin.boards.save(Boards.Draft(title: "", text: ""), of: try XCTUnwrap(topic.replies.last))
		try await wait { guestTopic.replies.last?.text.isEmpty == true }
		XCTAssertEqual(guestTopic.replies.last?.pictures.count, 1)
		XCTAssertEqual(fileCount(folder), 1)

		// The server says nothing about each entry of a board that is deleted.
		admin.boards.delete(board)
		try await wait { self.problem(picture) == .gone && self.fileCount(folder) == 0 }
	}

	// MARK: - Limits

	/// Without the extension, and without the right, nothing is different.
	func testOtherServers() async throws {
		let server = try await startServer(.wired, version: .plain)
		let admin = try await logIn("Alex", to: server, login: "admin")

		XCTAssertFalse(admin.canSendPictures)
		XCTAssertEqual(admin.maximumPictureCount, 0)
		admin.publicChat.draft = "Hello"
		admin.submit("Hello", in: admin.publicChat)
		try await wait { admin.publicChat.transcript.entries.last?.content.text.string == "Hello" }
		XCTAssertTrue(admin.publicChat.draft.isEmpty)
	}

	func testChoosing() async throws {
		let (_, session) = try await startScript(), draft = session.publicChat.pictures, photo = try TestPicture.photo(.png)

		try await wait { session.canSendPictures }
		XCTAssertEqual(session.maximumPictureCount, 2)
		try await add([Data("no picture".utf8)], to: draft, of: session)
		XCTAssertTrue(draft.items.isEmpty)
		XCTAssertTrue(draft.problem?.hasPrefix("Harbor.png: ") == true)
		try await add([photo, photo, photo], to: draft, of: session)
		XCTAssertEqual(draft.items.count, 2)
		XCTAssertNotNil(draft.problem)
		draft.remove(draft.items[0].id)
		XCTAssertEqual(draft.items.count, 1)
		XCTAssertNil(draft.problem)

		// The names of folders and others are no pictures.
		let folder = try makeFolder("Empty")

		draft.add([.file(folder)], maximumCount: 2)
		try await wait { draft.readingCount == 0 }
		XCTAssertEqual(draft.items.count, 1)
		XCTAssertNotNil(draft.problem)

		let url = folder.appending(path: "Photo.txt")

		try photo.write(to: url)
		draft.add([.file(url)], maximumCount: 2)
		try await wait { draft.readingCount == 0 }
		XCTAssertEqual(draft.items.last?.name, "Photo.txt")
		draft.removeAll()
		XCTAssertTrue(draft.isEmpty)

		// Nothing is sent that is too large, and it can be made smaller.
		try await add([TestPicture.photo(.png, width: 200, height: 200, isNoise: true)], to: draft, of: session)
		XCTAssertTrue(draft.hasChanges(maximumBytes: 5000))
		draft.keepsOriginals = true

		let outcome = await draft.send(with: session) { _ in XCTFail("this must not be sent") }

		XCTAssertEqual(outcome, .failed)
		XCTAssertEqual(draft.items.count, 1)
		XCTAssertNotNil(draft.problem)
	}

	// MARK: - Failures

	/// The text and the pictures stay whenever something fails.
	func testRefusals() async throws {
		var attachAnswers = [["516"], ["403 31|nothing", "404 31|542"], ["541|retry=1"]], sayAnswers = [["516"], []]
		var commands: [String] = []
		let (_, session) = try await startScript { command in
			commands.append(command)

			if command.hasPrefix("ATTACH"), !attachAnswers.isEmpty { return attachAnswers.removeFirst() }
			if command.hasPrefix("SAY") { return sayAnswers.removeFirst() }

			return nil
		}
		let chat = session.publicChat

		try await wait { session.canSendPictures }
		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		chat.draft = "Look"

		for _ in 0..<3 {
			session.submit(chat.draft, in: chat)
			await Task.yield()
			try await wait { !chat.pictures.isSending }
			XCTAssertEqual(chat.draft, "Look")
			XCTAssertEqual(chat.pictures.items.count, 1)
			XCTAssertNotNil(chat.pictures.problem)
		}

		XCTAssertFalse(commands.contains { $0.hasPrefix("SAY") })

		// The server takes the picture, but not the message. The picture need not be sent again.
		session.submit(chat.draft, in: chat)
		await Task.yield()
		try await wait { !chat.pictures.isSending }
		XCTAssertNotNil(chat.pictures.problem)
		XCTAssertEqual(chat.draft, "Look")
		session.submit(chat.draft, in: chat)
		await Task.yield()
		try await wait { !chat.pictures.isSending }
		XCTAssertTrue(chat.pictures.isEmpty)
		XCTAssertTrue(chat.draft.isEmpty)
		XCTAssertEqual(commands.count { $0.hasPrefix("ATTACH") }, 4)
		XCTAssertEqual(commands.filter { $0.hasPrefix("SAY") }, Array(repeating: "SAY 1|Look|pictures=31", count: 2))
	}

	/// The server has forgotten the picture meanwhile, so it is sent again.
	func testExpiredUpload() async throws {
		var number = 30, sayAnswers = [["516"], ["540"], []], says: [String] = []
		let (_, session) = try await startScript { command in
			if command.hasPrefix("ATTACH") {
				number += 1

				return ["403 \(number)|nothing", "404 \(number)|0"]
			}

			guard command.hasPrefix("SAY") else { return nil }

			says.append(command)

			return sayAnswers.removeFirst()
		}

		try await wait { session.canSendPictures }
		try await add([TestPicture.photo(.png)], to: session.publicChat.pictures, of: session)

		for _ in 0..<2 {
			session.submit("Look", in: session.publicChat)
			await Task.yield()
			try await wait { !session.publicChat.pictures.isSending }
		}

		XCTAssertTrue(session.publicChat.pictures.isEmpty)
		XCTAssertEqual(says, ["SAY 1|Look|pictures=31", "SAY 1|Look|pictures=31", "SAY 1|Look|pictures=32"])
	}

	/// What the user answers is gone. The pictures are not to blame, and all of it can be sent without that.
	func testGoneAnswer() async throws {
		var uploads = 0, says: [String] = [], answers = [["540"], [], ["516"], ["540"], ["540"], []]
		let (server, session) = try await startScript(with: " change=2") { command in
			if command.hasPrefix("ATTACH") {
				uploads += 1
			}

			guard command.hasPrefix("SAY") else { return nil }

			says.append(command)

			return answers.removeFirst()
		}
		let chat = session.publicChat

		func send() async throws {
			session.submit(chat.draft, in: chat)
			await Task.yield()
			try await wait { !chat.pictures.isSending }
			await Task.yield()
		}

		func answer() throws {
			chat.answer(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
		}

		try await wait { session.canSendPictures }
		try server.send("300 1|9|Old|id=7|time=2026-12-24T12:00:00+01:00")
		try await wait { chat.transcript.entries.last?.number == 7 }
		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		chat.draft = "Look"
		try answer()
		try await send()
		XCTAssertEqual(chat.pictures.problem, Chat.AnsweredIsGone().explanation)
		XCTAssertNil(chat.answered)
		XCTAssertEqual(chat.draft, "Look")
		XCTAssertEqual(chat.pictures.items.count, 1)
		try await send()
		XCTAssertTrue(chat.pictures.isEmpty)
		XCTAssertTrue(chat.draft.isEmpty)
		XCTAssertEqual(says, ["SAY 1|Look|reply=7|pictures=31", "SAY 1|Look|pictures=31"])
		XCTAssertEqual(uploads, 1)

		// What the server says about the message is not about the pictures.
		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		chat.draft = "Again"
		try answer()
		try await send()
		XCTAssertEqual(chat.pictures.problem, ServerError(code: .permissionDenied, text: "").failureReason)
		XCTAssertNotNil(chat.answered)
		XCTAssertEqual(uploads, 2)

		// After a long time, both can be the reason. So the pictures are sent again, but only once.
		chat.pictures.uploadLifetime = .zero
		try await send()
		XCTAssertEqual(uploads, 3)
		XCTAssertEqual(chat.pictures.problem, Chat.AnsweredIsGone().explanation)
		XCTAssertNil(chat.answered)
		chat.pictures.uploadLifetime = .seconds(60)
		try await send()
		XCTAssertTrue(chat.pictures.isEmpty)
		XCTAssertEqual(uploads, 3)
	}

	/// The same without pictures. The text comes back, before what was typed meanwhile.
	func testGoneAnswerToText() async throws {
		var commands: [String] = [], refused: Set<String> = [], isGone = true, otherAnswer = "540"
		let (server, session) = try await startScript(with: " change=2") { command in
			guard command.hasPrefix("SAY") || command.hasPrefix("ME ") else { return nil }

			commands.append(command)

			return refused.contains(command) ? [otherAnswer] : isGone && command.contains("|reply=") ? ["540"] : []
		}
		let chat = session.publicChat

		try server.send("300 1|9|Old|id=7|time=2026-12-24T12:00:00+01:00")
		try await wait { chat.transcript.entries.last?.number == 7 }

		for (text, command) in [("Here", "SAY 1|Here"), ("/me waves", "ME 1|waves")] as [(FormattedText, String)] {
			(commands, isGone) = ([], true)
			chat.answer(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
			chat.draft = text
			session.submit(chat.draft, in: chat)
			XCTAssertTrue(chat.draft.isEmpty)
			chat.draft = "More"
			try await wait { chat.refusal != nil }
			XCTAssertEqual(chat.draft, text + "\nMore")
			XCTAssertEqual(chat.refusal, Chat.AnsweredIsGone().explanation)
			XCTAssertNil(chat.answered)
			isGone = false
			chat.draft = text
			XCTAssertNil(chat.refusal)
			session.submit(chat.draft, in: chat)
			try await wait { commands.count == 2 }
			XCTAssertEqual(commands, [command + "|reply=7", command])
		}

		XCTAssertNil(alerts.current)

		// Of a text that has to be divided, only the beginning was refused. The rest follows at once, and nothing gets between.
		(commands, isGone) = ([], true)
		chat.answer(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
		session.submit("one\ntwo", in: chat)
		await Task.yield()
		session.submit("Next", in: chat)
		try await wait { chat.refusal != nil && commands.count == 3 }
		XCTAssertEqual(commands, ["SAY 1|one|reply=7", "SAY 1|two", "SAY 1|Next"])
		XCTAssertEqual(chat.draft, "one")
		chat.draft = ""

		// All that was refused comes back, and as it was typed if that is everything. What is left of an action stays one.
		for (typed, others, isReplyGone, draft) in [("one\n\ntwo\nthree", ["SAY 1|two", "SAY 1|three"], true, "one\n\ntwo\nthree"),
			("one\ntwo\nthree", ["SAY 1|three"], true, "one\nthree"), ("one\ntwo\nthree", ["SAY 1|two", "SAY 1|three"], false, "two\nthree"),
			("one\n/two\nthree", ["SAY 1|/two"], false, "//two"), ("/me one\ntwo\nthree", ["ME 1|two"], false, "/me two")] as [(FormattedText, Set<String>, Bool, FormattedText)] {
			(commands, refused, isGone) = ([], others, isReplyGone)
			chat.answer(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
			session.submit(typed, in: chat)
			try await wait { chat.refusal != nil }
			XCTAssertEqual(commands.count, 3)
			XCTAssertEqual(commands.map { $0.hasSuffix("|reply=7") }, [true, false, false])
			XCTAssertEqual(chat.draft, draft)
			chat.draft = ""
		}

		// Another reason is told as well.
		(commands, refused, isGone, otherAnswer) = ([], ["SAY 1|two"], true, "516")
		chat.answer(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
		session.submit("one\ntwo", in: chat)
		try await wait { chat.refusal != nil && self.alerts.current != nil }
		XCTAssertEqual(chat.draft, "one\ntwo")
		chat.draft = ""
		alerts.dismiss()
		refused = []

		// A message with pictures that is on its way doesn't stay in the field because of it.
		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		isGone = false
		chat.draft = "With picture"
		session.submit(chat.draft, in: chat)
		await Task.yield()
		XCTAssertTrue(chat.pictures.isSending)
		chat.takeBack("Here", because: "")
		try await wait { !chat.pictures.isSending }
		await Task.yield()
		XCTAssertEqual(chat.draft, "Here")
		chat.draft = ""

		// The text goes back to where the user has typed it, also if there is an old line in the field.
		isGone = true
		chat.answer(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
		session.submit("Here", in: chat)
		chat.edit(try XCTUnwrap(chat.transcript.entries.last { $0.number == 7 }))
		try await wait { chat.refusal != nil }
		XCTAssertEqual(chat.draft, "Old")
		chat.endEditing()
		XCTAssertEqual(chat.draft, "Here")
	}

	/// An entry on a board that was answered is gone, or the topic.
	func testGoneAnswerOnBoard() async throws {
		var writes: [String] = [], uploads = 0, isGone = true
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: Self.agreement + " boards=1", parameters: Self.parameters) { command in
			switch command {
			case "BOARDS": return ["360 2|Boats|position=1|topics=1|unread=0|last=5|write=1|answer=1"]
			case _ where command.hasPrefix("ENTRIES b2"): return ["350 b2|5|post|2026-12-24T12:00:00+00:00|Mira|mira|Sails|title=Sails|replies=0|last=5"]
			case _ where command.hasPrefix("ATTACH"):
				uploads += 1

				return ["403 31|nothing", "404 31|0"]
			case _ where command.hasPrefix("WRITE"):
				writes.append(command)

				return isGone ? ["540"] : []
			default: return []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server, login: "admin"), boards = session.boards

		boards.delay = .milliseconds(50)
		session.shownPage = .boards
		try await wait { boards.isLoaded && session.canSendPictures }
		boards.select(2)
		try await wait { boards.board(2)?.topics.count == 1 }

		let topic = try XCTUnwrap(boards.board(2)?.topic(5)), pictures = boards.pictures(for: topic)

		func reply() async throws {
			let count = writes.count

			boards.reply(to: topic)
			try await wait { writes.count > count && !boards.isReplying }
		}

		boards.setDraft("Wood", for: topic)
		topic.answered = topic.first
		try await reply()
		XCTAssertEqual(alerts.failure?.title.hasSuffix(": What you want to answer doesn't exist any more."), true)
		alerts.dismiss()
		XCTAssertNil(topic.answered)
		XCTAssertEqual(boards.replyDrafts[topic.id], "Wood")

		try await add([TestPicture.photo(.png)], to: pictures, of: session)
		topic.answered = topic.first
		try await reply()
		XCTAssertEqual(pictures.problem, Chat.AnsweredIsGone().explanation)
		XCTAssertNil(topic.answered)

		// Now it can only be the topic, and not the pictures.
		try await reply()
		XCTAssertEqual(pictures.problem, ServerError(code: .notFound, text: "").failureReason)
		XCTAssertEqual(boards.replyDrafts[topic.id], "Wood")
		XCTAssertEqual(pictures.items.count, 1)
		isGone = false
		try await reply()
		XCTAssertTrue(pictures.isEmpty)
		XCTAssertNil(boards.replyDrafts[topic.id])
		XCTAssertEqual(uploads, 1)
		XCTAssertEqual(writes.map { $0.contains("reply=5") }, [true, true, false, false])
		XCTAssertNil(alerts.current)
	}

	/// Only what was typed while the pictures were sent stays in the field.
	func testTypingWhileSending() async throws {
		var type: () -> Void = {}
		let (server, session) = try await startScript { command in
			if command.hasPrefix("SAY") || command.hasPrefix("MSG") {
				type()
			}

			return nil
		}
		let chat = session.publicChat

		try await wait { session.canSendPictures }

		for (typed, rest) in [("Look\nMore", "More"), ("Look", ""), ("A look", "A look"), ("", "")] as [(FormattedText, FormattedText)] {
			type = { chat.draft = typed }
			try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
			chat.draft = "Look"
			session.submit(chat.draft, in: chat)
			try await wait { chat.pictures.isEmpty }
			await Task.yield()
			XCTAssertEqual(chat.draft, rest)
		}

		try server.send("302 1|8|0|0|0|Zoe|guest|127.0.0.1|||")
		try await wait { chat.people.count == 2 }

		let conversation = session.conversation(with: try XCTUnwrap(chat.people.first { $0.nick == "Zoe" }))

		type = { conversation.draft = "Look here, and there" }
		try await add([TestPicture.photo(.png)], to: conversation.pictures, of: session)
		conversation.draft = "Look here"
		session.reply(conversation.draft, to: conversation)
		try await wait { conversation.pictures.isEmpty && conversation.messages.count == 1 }
		XCTAssertEqual(conversation.draft, ", and there")
	}

	/// The user begins to edit a line before the server has taken the pictures.
	func testEditingWhileSending() async throws {
		var begin: () -> Void = {}, edits: [String] = []
		let (server, session) = try await startScript { command in
			if command.hasPrefix("SAY") {
				begin()
			} else if command.hasPrefix("EDIT ") {
				edits.append(command)
			}

			return nil
		}
		let chat = session.publicChat

		try await wait { session.canSendPictures }
		try server.send("300 1|9|Old|id=7|time=2026-12-24T12:00:00+01:00")
		try await wait { chat.transcript.entries.last?.number == 7 }

		let line = try XCTUnwrap(chat.transcript.entries.last)

		begin = { chat.edit(line) }
		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		chat.draft = "Look"
		session.submit(chat.draft, in: chat)
		try await wait { chat.editing != nil && !chat.pictures.isSending }
		await Task.yield()
		XCTAssertEqual(chat.draft, "Old")
		chat.draft = "New"
		session.submit(chat.draft, in: chat)
		try await wait { chat.editing == nil }
		XCTAssertEqual(edits.count, 1)
		// It was sent, and doesn't come back.
		XCTAssertTrue(chat.draft.isEmpty)
	}

	/// The user is faster than the files.
	func testSendingWhileReading() async throws {
		var says: [String] = []
		let (_, session) = try await startScript { command in
			if command.hasPrefix("SAY") {
				says.append(command)
			}

			return nil
		}
		let chat = session.publicChat, draft = chat.pictures, photo = try TestPicture.photo(.png)

		try await wait { session.canSendPictures }

		for (content, name) in [(photo, "Harbor.png"), (Data("no picture".utf8), "Text.png")] {
			draft.add([.data(content, name: name)], maximumCount: 2)
			XCTAssertEqual([draft.items.count, draft.readingCount], [0, 1])
			chat.draft = "Look"
			session.submit(chat.draft, in: chat)
			await Task.yield()
			try await wait { !draft.isSending && draft.readingCount == 0 }
		}

		// The words wait for the picture, and stay if it can't be read.
		XCTAssertEqual(says, ["SAY 1|Look|pictures=31"])
		XCTAssertTrue(draft.problem?.hasPrefix("Text.png: ") == true)
		XCTAssertEqual(chat.draft, "Look")

		// One can't be read, and the other one takes some time.
		let large = try TestPicture.photo(.png, width: 9000, height: 9000)

		draft.add([.data(Data("no picture".utf8), name: "Text.png"), .data(large, name: "Large.png")], maximumCount: 2)
		try await wait { draft.readingCount == 1 }
		session.submit(chat.draft, in: chat)
		await Task.yield()
		XCTAssertFalse(draft.isSending)
		XCTAssertNotNil(draft.problem)
		try await wait { draft.readingCount == 0 }
		draft.removeAll()

		// The user doesn't have to wait for it to cancel.
		draft.add([.data(large, name: "Large.png")], maximumCount: 2)
		session.submit(chat.draft, in: chat)
		await Task.yield()
		XCTAssertTrue(draft.isSending)
		draft.cancel()
		try await wait { !draft.isSending }
		XCTAssertEqual(draft.readingCount, 1)
		try await wait { draft.items.count == 1 }
		XCTAssertEqual(says.count, 1)
		XCTAssertEqual(chat.draft, "Look")
	}

	/// What was chosen for something that is gone while the user is somewhere else, or looks at it.
	func testLostDrafts() async throws {
		var store = "a", isOarsDeleted = false
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: Self.agreement + " boards=1", parameters: Self.parameters.replacing("store=a", with: "store=\(store)")) { command in
			switch command {
			case "BOARDS": ["360 2|Boats|position=1|topics=2|unread=0|last=6|write=1|answer=1", "360 3|Party|position=2|topics=0|unread=0|write=1|answer=1"]
			case _ where command.hasPrefix("ENTRIES b2"):
				["350 b2|5|post|2026-12-24T12:00:00+00:00|Mira|mira|Sails|title=Sails|replies=0|last=5", "350 b2|6|post|2026-12-24T12:00:00+00:00|Mira|mira|Oars|title=Oars|replies=0|last=6"].filter { !isOarsDeleted || !$0.contains("Oars") }
			default: []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server, login: "admin"), boards = session.boards, photo = try TestPicture.photo(.png)

		boards.delay = .milliseconds(50)
		session.shownPage = .boards
		try await wait { boards.isLoaded && boards.boards.count == 2 && session.canSendPictures }
		boards.select(2)
		try await wait { boards.board(2)?.topics.count == 2 }

		let boats = try XCTUnwrap(boards.board(2)), topics = try [XCTUnwrap(boats.topic(5)), XCTUnwrap(boats.topic(6))]

		func lost() -> [String] {
			boards.lostDrafts.map { "\($0.name): \($0.text), \($0.pictures.flatMap(\.originals).count)" }
		}

		XCTAssertFalse(session.hasDrafts)
		try await add([photo, photo], to: boards.pictures(for: topics[0]), of: session)
		try await add([photo], to: boards.pictures(for: topics[1]), of: session)
		boards.setDraft("Wood", for: topics[1])
		boards.setDraft("", for: topics[1])
		try await add([photo], to: boards.pictures(for: boats), of: session)
		XCTAssertTrue(session.hasDrafts)

		// A topic, whose pictures were chosen without any words.
		boards.select(3)
		try server.send("354 b2|5")
		try await wait { !lost().isEmpty }
		XCTAssertEqual(lost(), ["Sails: , 2"])

		// A board, which comes back.
		try server.send("362 2")
		try await wait { lost().count == 2 }
		XCTAssertEqual(lost(), ["Sails: , 2", "Boats: , 2"])
		try server.send("361 2|Boats|position=1|topics=1|unread=0|last=6|write=1|answer=1")
		try await wait { lost().count == 1 }

		let again = try XCTUnwrap(boards.board(2))

		XCTAssertEqual(boards.pictures(for: again).items.count, 1)
		boards.select(2)

		// The numbers mean something else now.
		store = "b"
		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertEqual(boards.pictures(for: again).items.count, 1)
		session.reconnect()
		try await wait { session.isConnected && boards.closedBoard != nil }
		XCTAssertEqual(boards.closedBoard?.pictures.flatMap(\.originals).count, 2)
		XCTAssertEqual(lost(), ["Sails: , 2"])
		boards.dismiss(boards.lostDrafts[0])
		XCTAssertTrue(session.hasDrafts)

		// To leave the page is not to give up what it has shown.
		boards.select(3)
		XCTAssertNil(boards.closedBoard)
		XCTAssertEqual(lost(), ["Boats: , 2"])
		boards.dismiss(boards.lostDrafts[0])
		XCTAssertFalse(session.hasDrafts)

		// The same for a topic that the user looks at.
		try await wait { boards.board(2) != nil }
		boards.select(2)
		try await wait { boards.board(2)?.topic(5) != nil }

		let topic = try XCTUnwrap(boards.board(2)?.topic(5))

		boards.open(topic)
		boards.setDraft("Wood", for: topic)
		try await add([photo], to: boards.pictures(for: topic), of: session)
		try server.send("354 b2|5")
		try await wait { boards.board(2)?.topic(5) == nil }
		XCTAssertEqual(lost(), [])
		boards.selectTopic(nil)
		XCTAssertEqual(lost(), ["Sails: Wood, 1"])
		boards.dismiss(boards.lostDrafts[0])

		// What was given up doesn't come back with the board.
		try await add([photo], to: boards.pictures(for: try XCTUnwrap(boards.board(2))), of: session)
		boards.select(3)
		try server.send("362 2")
		try await wait { lost() == ["Boats: , 1"] }
		boards.dismiss(boards.lostDrafts[0])
		XCTAssertFalse(session.hasDrafts)

		// First the topic and then its board. Only the board can come back.
		func openTopic(_ id: EntryID) async throws -> BoardTopic {
			boards.select(2)
			try await wait { boards.board(2)?.topic(id) != nil }

			let topic = try XCTUnwrap(boards.board(2)?.topic(id))

			boards.open(topic)
			boards.setDraft("Tar", for: topic)

			return topic
		}

		try server.send("361 2|Boats|position=1|topics=2|unread=0|last=6|write=1|answer=1")
		try await wait { boards.board(2) != nil }
		_ = try await openTopic(5)
		try server.send("354 b2|5")
		try server.send("362 2")
		try await wait { boards.board(2) == nil }
		XCTAssertEqual(lost(), ["Sails: Tar, 0"])
		XCTAssertEqual(boards.closedBoard?.draft, "")
		boards.dismiss(boards.lostDrafts[0])
		boards.select(3)
		XCTAssertFalse(session.hasDrafts)

		// A topic that was deleted while there was no connection.
		try server.send("361 2|Boats|position=1|topics=2|unread=0|last=6|write=1|answer=1")
		try await wait { boards.board(2) != nil }
		try await add([photo], to: boards.pictures(for: openTopic(6)), of: session)
		boards.selectTopic(nil)
		isOarsDeleted = true
		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertEqual(lost(), [])
		session.reconnect()
		try await wait { session.isConnected && !lost().isEmpty }
		XCTAssertEqual(lost(), ["Oars: Tar, 1"])
	}

	/// The user has chosen pictures, and may not send them any more.
	func testLostRight() async throws {
		let (server, session) = try await startScript(), chat = session.publicChat

		try await wait { session.canSendPictures }
		try await add([TestPicture.photo(.png)], to: chat.pictures, of: session)
		try server.send("602 \(Array(repeating: "1", count: 18).joined(separator: "|"))|0|0|0|0|1|effective=read-history")
		try await wait { !session.canSendPictures }
		chat.draft = "Look"
		session.submit(chat.draft, in: chat)
		try await wait { chat.pictures.problem != nil }
		XCTAssertEqual([chat.pictures.items.count, chat.draft.string.count], [1, 4])
	}

	func testCancelAndConnectionLoss() async throws {
		let server = try await startServer(.proxied)
		_ = await server.nextLine()
		let admin = try await logIn("Alex", to: server, login: "admin"), chat = admin.publicChat
		// More than fits into the buffers of the system, which would count as sent.
		let photo = try TestPicture.photo(.png, width: 1600, height: 1200, isNoise: true)

		try await add([photo], to: chat.pictures, of: admin)
		admin.settings.reconnectsAutomatically = true
		chat.pictures.keepsOriginals = true
		chat.draft = "Look"
		try await server.order("slow 200000")
		admin.submit(chat.draft, in: chat)
		try await wait { chat.pictures.progress > 0 }
		XCTAssertLessThan(chat.pictures.progress, 1)
		chat.pictures.cancel()
		try await wait { !chat.pictures.isSending }
		XCTAssertNil(chat.pictures.problem)
		XCTAssertEqual([chat.pictures.items.count, chat.draft.string.count], [1, 4])

		admin.submit(chat.draft, in: chat)
		try await wait { chat.pictures.progress > 0 }
		try await server.order("drop")
		try await wait { !chat.pictures.isSending }
		XCTAssertNotNil(chat.pictures.problem)
		XCTAssertEqual([chat.pictures.items.count, chat.draft.string.count], [1, 4])

		try await wait { admin.isConnected && admin.canSendPictures && !chat.isLoading }
		try await server.order("slow 100000000")
		admin.submit(chat.draft, in: chat)
		try await wait { self.line(admin) != nil && !chat.pictures.isSending }
		XCTAssertTrue(chat.pictures.isEmpty)
		XCTAssertTrue(chat.draft.isEmpty)
	}

	/// The answers to a request for a picture.
	func testLoading() async throws {
		var answers = [["541|retry=1"], ["541|retry=1"], ["540"]], count = 0
		let (server, session) = try await startScript { command in
			guard command.hasPrefix("PICTURE") else { return nil }

			count += 1

			return answers.isEmpty ? nil : answers.removeFirst()
		}
		let parts = { (id: Int, kind: String, size: Int, side: Int) in "\(id)\u{1E}\(kind)\u{1E}\(size)\u{1E}Harbor\u{1E}\u{1E}\(side)\u{1E}\(side)" }

		try server.send("300 1|9|Look|id=7|time=2026-12-24T12:00:00+01:00|pictures=" + [parts(31, "png", 100, 10), parts(32, "bmp", 100, 10), parts(33, "png", 100, 20_000)]
			.joined(separator: "\u{1D}"))
		try await wait { self.line(session)?.pictures.count == 3 }

		let picture = try picture(session)

		session.pictures.appear(picture)
		try await wait { self.problem(picture) == .gone }
		XCTAssertEqual(count, 3)

		// What can't be shown is not even asked for.
		for (index, error) in [(1, PictureError.unknownKind), (2, .tooManyPixels)] {
			let picture = try self.picture(session, index)

			XCTAssertEqual(problem(picture), error)
			session.pictures.appear(picture)
			session.pictures.load(picture)
		}

		XCTAssertEqual(count, 3)

		// Nothing listens there, which can be tried again.
		try server.send("300 1|9|More|id=8|time=2026-12-24T12:00:00+01:00|pictures=" + parts(34, "png", 100, 10))
		try await wait { self.line(session)?.number == 8 }

		let other = try self.picture(session)

		session.pictures.appear(other)
		try await wait { self.problem(other) != nil }
		XCTAssertEqual(problem(other)?.isTemporary, true)
		XCTAssertEqual(count, 4)
		session.pictures.load(other)
		try await wait { count == 5 && self.problem(other) != nil }

		// Nobody waits that long.
		answers = [["541|retry=3600"]]
		session.pictures.load(other)
		try await wait { count == 6 && self.problem(other) == .busy }

		// The next attempt also comes if the user goes away before.
		answers = [["541|retry=1"]]
		try server.send("300 1|9|Late|id=9|time=2026-12-24T12:00:00+01:00|pictures=" + parts(35, "png", 100, 10))
		try await wait { self.line(session)?.number == 9 }

		let late = try self.picture(session)

		session.pictures.appear(late)
		try await wait { count == 7 }
		try server.send("304 9|1|1|0|Alex|")
		try await wait { session.isIdle }
		XCTAssertEqual(count, 7)
		try await wait { count == 8 && self.problem(late) != nil }
		XCTAssertTrue(session.isIdle)
	}

	/// A server that says something else about a picture that is known, or something impossible.
	func testChangedNumbers() async throws {
		var count = 0
		let (server, session) = try await startScript { command in
			count += command.hasPrefix("PICTURE") ? 1 : 0

			return nil
		}

		func show(_ id: Int, size: Int, side: Int) async throws -> RemotePicture {
			try server.send("300 1|9|Look|id=\(id)|time=2026-12-24T12:00:00+01:00|pictures=31\u{1E}png\u{1E}\(size)\u{1E}Harbor \(id)\u{1E}\u{1E}\(side)\u{1E}\(side)")
			try await wait { self.line(session)?.number == EntryID(id) }

			return try picture(session)
		}

		let first = try await show(41, size: 2_000_001, side: 10)

		session.pictures.appear(first)
		XCTAssertTrue(isWaiting(first))

		let second = try await show(42, size: Int(UInt32.max), side: Int(UInt32.max))

		XCTAssertTrue(first === second)
		session.pictures.appear(second)
		XCTAssertTrue(isWaiting(second))
		XCTAssertEqual(second.picture.name, "Harbor 42")
		XCTAssertEqual([second.picture.size, second.picture.dimensions.width], [2_000_001, 10])
		XCTAssertEqual(count, 0)

		let huge = PictureDimensions(width: .max, height: .max)

		XCTAssertEqual(huge.pixelCount, .max)
		XCTAssertFalse(huge.isAllowed)
		XCTAssertFalse(PictureOptions.Loading.always.includes(Picture(id: 1, kind: .png, size: 1, name: "", dimensions: huge)))

		// What needs much memory waits for a click, however small the file is.
		for (side, isIncluded) in [(4000, true), (4100, false)] {
			let picture = Picture(id: 1, kind: .png, size: 1, name: "", dimensions: PictureDimensions(width: side, height: side))

			XCTAssertEqual(PictureOptions.Loading.small.includes(picture), isIncluded)
			XCTAssertEqual(PictureOptions.Loading.always.includes(picture), isIncluded)
		}
	}

	/// All pictures together have a limit, also those that can be seen.
	func testMemory() async throws {
		let (server, session) = try await startScript(), pictures = session.pictures
		let content = try await PictureDecoder.shared.decode(TestPicture.photo(.png) + Data(count: 100_000))

		func add(_ id: EntryID) -> RemotePicture {
			let picture = Picture(id: id, kind: .png, size: content.file.data.count, name: "", dimensions: content.file.dimensions)

			pictures.add(picture, content: content)

			return pictures.picture(picture, of: nil)
		}

		pictures.maximumCost = 300_000
		session.settings.pictureOptions.loading = .always

		let hidden = add(1), visible = add(2)

		pictures.appear(visible)

		// There is room for two of them. The first one to go is what nobody sees.
		let other = add(3)

		pictures.appear(other)
		XCTAssertTrue(isWaiting(hidden))
		XCTAssertNotNil(visible.shown)

		// One that is loaded by itself has to wait until there is room again.
		try server.send("300 1|9|Look|id=41|time=2026-12-24T12:00:00+01:00|pictures=31\u{1E}png\u{1E}150000\u{1E}Harbor\u{1E}\u{1E}10\u{1E}10")
		try await wait { self.line(session)?.number == 41 }

		let late = try picture(session)

		pictures.appear(late)
		XCTAssertTrue(isWaiting(late))
		pictures.disappear(visible)
		XCTAssertFalse(isWaiting(late))
		try await wait { self.problem(late) != nil }

		// One that nobody sees doesn't push out others.
		pictures.appear(visible)

		let unseen = add(4)

		XCTAssertTrue(isWaiting(unseen))
		XCTAssertEqual([visible, other].count { $0.shown != nil }, 2)

		// The user looks at more than there is room for.
		pictures.maximumCost = 1_000_000

		let last = add(5)

		pictures.maximumCost = 300_000
		pictures.appear(last)
		XCTAssertNotNil(last.shown)
		XCTAssertEqual([visible, other].count { $0.shown != nil }, 1)
	}

	/// Pictures wait for a click if the user wants that. To load them doesn't end the idle time, so they also come while the user is away.
	func testSettings() async throws {
		var count = 0
		let (server, session) = try await startScript { command in
			count += command.hasPrefix("PICTURE") ? 1 : 0

			return nil
		}

		func show(_ id: Int, size: Int) async throws -> RemotePicture {
			try server.send("300 1|9|Look|id=\(id)|time=2026-12-24T12:00:00+01:00|pictures=\(id)\u{1E}png\u{1E}\(size)\u{1E}Harbor\u{1E}\u{1E}10\u{1E}10")
			try await wait { self.line(session)?.number == EntryID(id) }

			let picture = try picture(session)

			session.pictures.appear(picture)

			return picture
		}

		let large = try await show(41, size: 2_000_001)

		XCTAssertTrue(isWaiting(large))
		session.settings.pictureOptions.loading = .always
		session.pictures.update()
		XCTAssertFalse(isWaiting(large))
		try await wait { self.problem(large) != nil }
		XCTAssertEqual(count, 1)
		session.settings.pictureOptions.loading = .onClick

		let small = try await show(42, size: 100)

		XCTAssertTrue(isWaiting(small))
		session.pictures.load(small)
		try await wait { self.problem(small) != nil }
		XCTAssertEqual(count, 2)

		session.settings.pictureOptions.loading = .always
		try server.send("304 9|1|1|0|Alex|")
		try await wait { session.isIdle }

		let late = try await show(43, size: 100)

		try await wait { self.problem(late) != nil }
		XCTAssertEqual(count, 3)
		XCTAssertTrue(session.isIdle)
	}

	/// The server only looks at the header, and so somebody can send anything behind it.
	func testLies() async throws {
		let server = try await startServer(.wired), folder = try makeFolder("Pictures")
		let admin = try await logIn("Alex", to: server, login: "admin"), guest = try await logIn("Mira", to: server, pictureCache: PictureCache(folder: folder))
		let damaged = try TestPicture.photo(.png).prefix(33) + Data(count: 5000)
		var ready: (id: EntryID, hash: String)?

		// This client would not even let the user choose it.
		try await admin.perform([.attach(name: "Harbor", size: damaged.count)]) { message in
			if case .pictureReady(let id, let hash) = message {
				ready = (id, hash)
			}
		}

		let (id, hash) = try XCTUnwrap(ready)

		try await admin.transferConnection.send(damaged, with: TransferTicket(offset: 0, hash: hash))
		try await admin.perform([.say(1, "", pictures: [id])])
		try await wait { self.line(guest) != nil }

		let picture = try picture(guest)

		guest.pictures.appear(picture)
		try await wait { self.problem(picture) != nil }
		XCTAssertEqual(problem(picture), .unreadable)
		XCTAssertEqual(fileCount(folder), 0)
	}
}
