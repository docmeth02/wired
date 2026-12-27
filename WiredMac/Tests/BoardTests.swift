import XCTest

@testable import WiredMacKit

/// Boards with a server for Wired 1.2.
final class BoardTests: ServerTestCase {
	private func user(_ name: String) -> AccountID {
		AccountID(kind: .user, name: name)
	}

	private func logInAdmin(to server: TestServer, nick: String = "Alex") async throws -> Session {
		let admin = try await logIn(nick, to: server, login: "admin")

		prepare(admin)
		try await wait { admin.boards.isLoaded && admin.boards.canManage }

		return admin
	}

	private func logInGuest(_ nick: String = "Mira", to server: TestServer) async throws -> Session {
		let guest = try await logIn(nick, to: server)

		prepare(guest)
		try await wait { guest.boards.isLoaded }

		return guest
	}

	private func logInMember(_ nick: String = "Zoe", to server: TestServer) async throws -> Session {
		let member = try await logIn(nick, to: server, login: "zoe", password: "lighthouse")

		prepare(member)
		try await wait { member.boards.isLoaded }

		return member
	}

	private func prepare(_ session: Session) {
		session.boards.delay = .milliseconds(50)
		session.shownPage = .boards
	}

	private func createMember(_ admin: Session) async throws {
		admin.accounts.go(to: .create)

		let editor = try XCTUnwrap(admin.accounts.editor)

		editor.id = user("zoe")
		editor.passwordChange = .new("lighthouse")
		admin.accounts.save()
		try await wait { admin.accounts.editor?.isNew == false }
	}

	/// Creates a board, which is then selected.
	@discardableResult
	private func createBoard(_ name: String, _ admin: Session, _ changes: BoardChanges = BoardChanges()) async throws -> BoardContents {
		var changes = changes

		changes.name = name
		try await admin.boards.save(changes, of: nil)

		return try XCTUnwrap(admin.boards.boards.first { $0.board.name == name })
	}

	@discardableResult
	private func post(_ title: String, _ text: FormattedText = "Hello", in board: BoardContents, _ session: Session) async throws -> BoardTopic {
		try await wait { board.start != nil }
		session.boards.setDraft(Boards.Draft(title: title, text: text), for: board)
		try await session.boards.post(in: board)

		return try XCTUnwrap(board.selectedTopic)
	}

	private func reply(_ text: FormattedText, to topic: BoardTopic, _ session: Session) async throws {
		session.boards.setDraft(text, for: topic)
		session.boards.reply(to: topic)
		try await wait { !session.boards.isReplying }
		XCTAssertNil(session.boards.replyDrafts[topic.id])
	}

	private func board(_ name: String, _ session: Session) async throws -> BoardContents {
		try await wait { session.boards.boards.contains { $0.board.name == name } }

		let board = try XCTUnwrap(session.boards.boards.first { $0.board.name == name })

		session.boards.select(board.id)
		try await wait { board.start != nil }

		return board
	}

	private func open(_ topic: BoardTopic, _ session: Session) async throws {
		session.boards.open(topic)
		try await wait { topic.start != nil && !topic.isOpening }
	}

	private func see(_ topic: BoardTopic, _ session: Session) {
		([topic.first] + topic.replies).forEach { session.boards.setVisible(true, $0.id, in: topic) }
	}

	// MARK: - Reading and writing

	func testTopicsAndReplies() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let boats = try await createBoard("Boats", admin)
		let guest = try await logInGuest(to: server)
		let guestBoats = try await board("Boats", guest)

		XCTAssertFalse(guestBoats.board.canStartTopics)
		XCTAssertNil(guestBoats.board.access)

		let topic = try await post("Sails", "Which **ones**?", in: boats, admin)

		XCTAssertEqual(boats.selection, topic.id)
		XCTAssertNil(admin.boards.topicDrafts[boats.id])
		try await wait { guestBoats.topics.count == 1 }

		let guestTopic = guestBoats.topics[0]

		XCTAssertEqual(guestTopic.title, "Sails")
		XCTAssertEqual(guestTopic.unreadCount, 1)
		XCTAssertEqual(guest.boards.unreadCount, 1)
		XCTAssertEqual(admin.boards.unreadCount, 0)
		try await open(guestTopic, guest)
		see(guestTopic, guest)
		XCTAssertEqual(guest.boards.unreadCount, 0)

		try await reply("The red ones", to: topic, admin)
		try await wait { guestTopic.replies.count == 1 }
		XCTAssertEqual(guestTopic.state.replyCount, 1)
		XCTAssertEqual(guestTopic.replies[0].answeredEntry, topic.id)
		XCTAssertEqual(guest.boards.unreadCount, 1)

		// An answer to a reply.
		topic.answered = topic.replies[0]
		try await reply("Or blue", to: topic, admin)
		XCTAssertNil(topic.answered)
		try await wait { guestTopic.replies.count == 2 }
		XCTAssertEqual(guestTopic.replies[1].answeredEntry, topic.replies[0].id)
		XCTAssertNil(alerts.failure)

		// The topic with the latest activity comes first.
		let other = try await post("", "Ropes\nand more", in: boats, admin)

		try await wait { guestBoats.topics.map(\.title) == ["Ropes", "Sails"] }
		try await reply("Green", to: topic, admin)
		try await wait { guestBoats.topics.map(\.title) == ["Sails", "Ropes"] }
		XCTAssertEqual(guestBoats.board.topicCount, 2)
		XCTAssertEqual(other.state.replyCount, 0)
	}

	func testEditingAndDeleting() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let member = try await logInMember(to: server)
		let memberBoats = try await board("Boats", member)
		let topic = try await post("Sails", in: memberBoats, member)

		try await wait { boats.topics.count == 1 }

		let adminTopic = boats.topics[0]

		try await open(adminTopic, admin)
		try await member.boards.save(Boards.Draft(title: "", text: "Changed"), of: topic.first)
		try await wait { adminTopic.first.isEdited }
		XCTAssertEqual(adminTopic.title, "Changed")

		try await reply("Mine", to: adminTopic, admin)
		try await wait { topic.replies.count == 1 }
		XCTAssertFalse(member.boards.canEdit(topic.replies[0]))
		XCTAssertFalse(member.boards.canDelete(topic.replies[0]))
		XCTAssertFalse(member.boards.canDeleteAll(topic))
		XCTAssertTrue(member.boards.canEdit(topic.first))
		XCTAssertFalse(admin.boards.canEdit(topic.first))
		XCTAssertTrue(admin.boards.canDelete(topic.first))

		// The reply keeps the place of the topic.
		XCTAssertEqual(memberBoats.unreadCount, 1)
		member.boards.delete(topic.first)
		try await wait { adminTopic.first.isDeleted && topic.first.isDeleted }
		XCTAssertEqual(adminTopic.title, "Deleted Topic")
		XCTAssertEqual(adminTopic.replies.count, 1)
		XCTAssertEqual(boats.unreadCount, 0)
		XCTAssertFalse(admin.boards.canDelete(adminTopic.first))
		XCTAssertTrue(admin.boards.canDeleteAll(adminTopic))

		member.boards.setDraft("Not sent", for: topic)
		admin.boards.delete(adminTopic.first, withReplies: true)
		try await wait { memberBoats.topics.isEmpty && boats.topics.isEmpty }
		XCTAssertEqual(memberBoats.selection, topic.id)
		XCTAssertEqual(member.boards.replyDrafts[topic.id], "Not sent")
		XCTAssertEqual([memberBoats.board.topicCount, memberBoats.unreadCount, boats.board.topicCount], [0, 0, 0])

		// The last reply takes the placeholder with it.
		let second = try await post("Ropes", in: boats, admin)

		try await reply("Yes", to: second, admin)
		admin.boards.delete(second.first)
		try await wait { second.first.isDeleted }
		XCTAssertEqual(second.state.replyCount, 1)
		admin.boards.delete(second.replies[0])
		try await wait { boats.topics.isEmpty && memberBoats.topics.isEmpty }
		XCTAssertNil(alerts.failure)
	}

	/// The server only knows the connection of a guest, and the first message about the new entry can't tell it.
	func testEntriesOfGuests() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let boats = try await createBoard("Boats", admin, BoardChanges(access: [user("guest"): Board.Access(canStartTopics: true, canReply: true)]))
		let (guest, other) = (try await logInGuest(to: server), try await logInGuest("Kim", to: server))
		let guestBoats = try await board("Boats", guest)
		let otherBoats = try await board("Boats", other)
		var reports: [String] = []

		guest.report = { kind, text, _ in reports.append("\(kind) \(text)") }
		XCTAssertTrue(guestBoats.board.canStartTopics)

		let topic = try await post("Sails", in: guestBoats, guest)

		XCTAssertEqual(guest.boards.unreadCount, 0)
		XCTAssertTrue(guest.boards.canEdit(topic.first))
		XCTAssertEqual(reports, [])
		try await wait { otherBoats.topics.count == 1 && boats.topics.count == 1 }
		XCTAssertEqual(other.boards.unreadCount, 1)
		XCTAssertFalse(other.boards.canEdit(otherBoats.topics[0].first))

		try await open(otherBoats.topics[0], other)
		try await reply("Hi", to: otherBoats.topics[0], other)
		try await wait { reports == ["news Kim: Hi"] }
		XCTAssertEqual(guest.boards.unreadCount, 1)
	}

	// MARK: - Markers

	func testMarkers() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let member = try await logInMember(to: server)
		let memberBoats = try await board("Boats", member)
		let topic = try await post("Sails", in: boats, admin)

		for number in 1...3 {
			try await reply(FormattedText("Reply \(number)"), to: topic, admin)
		}

		let numbers = topic.replies.map(\.id)

		try await post("Ropes", in: boats, admin)
		try await wait { member.boards.unreadCount == 5 }

		// Another client of the same user gets to know what was read.
		let second = try await logInMember("Zoe 2", to: server)
		let secondBoats = try await board("Boats", second)

		XCTAssertEqual(second.boards.unreadCount, 5)

		let memberTopic = try XCTUnwrap(memberBoats.topic(topic.id))
		let secondTopic = try XCTUnwrap(secondBoats.topic(topic.id))

		XCTAssertEqual(secondTopic.unreadCount, 4)
		try await open(memberTopic, member)
		XCTAssertEqual(memberTopic.firstUnreadID, topic.id)
		member.boards.setVisible(true, topic.id, in: memberTopic)
		member.boards.setVisible(true, memberTopic.replies[0].id, in: memberTopic)
		XCTAssertEqual(memberTopic.unreadCount, 2)
		XCTAssertEqual(member.boards.unreadCount, 3)
		try await wait { secondTopic.unreadCount == 2 && second.boards.unreadCount == 3 }

		// The line is where the user has stopped.
		try await open(secondTopic, second)
		XCTAssertEqual(secondTopic.firstUnreadID, numbers[1])

		// Nothing is read while the page is hidden.
		member.shownPage = .chat
		see(memberTopic, member)
		XCTAssertEqual(memberTopic.unreadCount, 2)
		member.shownPage = .boards
		XCTAssertEqual(memberTopic.unreadCount, 0)
		try await wait { second.boards.unreadCount == 1 }

		second.boards.markAsRead(secondBoats)
		XCTAssertEqual(second.boards.unreadCount, 0)
		try await wait { member.boards.unreadCount == 0 && memberBoats.topics.allSatisfy { $0.unreadCount == 0 } }

		// What is written while nobody looks begins with the line again.
		member.shownPage = nil
		try await open(topic, admin)
		try await reply("Reply 4", to: topic, admin)
		try await reply("Reply 5", to: topic, admin)
		try await wait { memberTopic.replies.count == 5 }
		XCTAssertEqual(memberTopic.firstUnreadID, memberTopic.replies[3].id)

		// An unread reply that is deleted doesn't count any more.
		XCTAssertEqual(member.boards.unreadCount, 2)
		admin.boards.delete(topic.replies[4])
		try await wait { memberTopic.replies.count == 4 }
		XCTAssertEqual(member.boards.unreadCount, 1)
		XCTAssertEqual(memberTopic.unreadCount, 1)
		XCTAssertNil(alerts.failure)
	}

	/// What ignored users write is not shown, but doesn't stay unread for ever.
	func testIgnoredUsers() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let everything = BoardChanges(access: [user("guest"): Board.Access(canStartTopics: true, canReply: true)])
		let boats = try await createBoard("Boats", admin, everything)
		let topic = try await post("Sails", in: boats, admin)
		let mira = try await logInGuest(to: server), noor = try await logInGuest("Noor", to: server)

		admin.shownPage = .chat
		admin.settings.ignoredUsers = [IgnoredUser(nick: "Mira", login: "guest", address: "")]

		for (guest, text) in [(mira, "One"), (noor, "Two"), (mira, "Three")] {
			let board = try await board("Boats", guest)

			try await wait { board.topic(topic.id) != nil }
			try await reply(FormattedText(text), to: XCTUnwrap(board.topic(topic.id)), guest)
		}

		try await wait { topic.replies.count == 3 }
		XCTAssertEqual(topic.unreadCount, 3)
		XCTAssertEqual(topic.firstUnreadID, topic.replies[0].id)
		XCTAssertEqual(admin.boards.firstUnreadID(in: topic), topic.replies[1].id)
		XCTAssertEqual(admin.boards.replies(to: topic).map(\.text.string), ["Two"])

		// The last one is not on the screen.
		admin.shownPage = .boards
		admin.boards.setVisible(true, topic.id, in: topic)
		XCTAssertEqual(topic.unreadCount, 3)
		admin.boards.setVisible(true, topic.replies[1].id, in: topic)
		XCTAssertEqual(topic.unreadCount, 0)
		XCTAssertEqual(boats.unreadCount, 0)

		// A topic of an ignored user is neither shown nor counted.
		try await post("Anchors", in: try await board("Boats", mira), mira)
		try await wait { boats.topics.count == 2 }
		XCTAssertEqual(admin.boards.topics(of: boats).map(\.id), [topic.id])
		XCTAssertEqual(admin.boards.unreadCount, 0)
	}

	/// Boards and entries have numbers of their own.
	func testEntryWithNumberOfBoard() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let guest = try await logInGuest(to: server)
		let boats = try await createBoard("Boats", admin, BoardChanges(access: [user("guest"): Board.Access(canStartTopics: true)]))

		admin.shownPage = .chat

		let guestBoats = try await board("Boats", guest)

		for number in 1...Int(boats.id) {
			try await post("Topic \(number)", in: guestBoats, guest)
		}

		XCTAssertNotNil(guestBoats.topic(boats.id))
		try await wait { boats.board.topicCount == Int(boats.id) }
		XCTAssertEqual(boats.unreadCount, Int(boats.id))
	}

	/// The markers are sent before the connection ends, also if the user has read something in the last seconds.
	func testMarkersAtTheEnd() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let topic = try await post("Sails", in: try await createBoard("Boats", admin), admin)
		let member = try await logInMember(to: server)

		member.boards.delay = .seconds(60)

		let memberBoats = try await board("Boats", member)
		let memberTopic = try XCTUnwrap(memberBoats.topic(topic.id))

		try await open(memberTopic, member)
		see(memberTopic, member)
		member.close()

		let again = try await logInMember("Zoe 2", to: server)

		XCTAssertEqual(again.boards.unreadCount, 0)
	}

	// MARK: - Bulletins

	func testBulletins() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let rules = try await createBoard("Rules", admin, BoardChanges(isBulletin: true))

		try await post("Be kind", in: rules, admin)

		let topic = try await post("Be brief", in: rules, admin)

		XCTAssertEqual(admin.boards.bulletins.count, 0)

		let member = try await logIn("Zoe", to: server, login: "zoe", password: "lighthouse")

		member.boards.delay = .milliseconds(50)
		try await wait { member.boards.bulletins.map(\.title) == ["Be brief", "Be kind"] }

		// A reply does not make an old one new.
		member.boards.dismiss(member.boards.bulletins)
		XCTAssertEqual(member.boards.bulletins.count, 0)
		XCTAssertEqual(member.boards.unreadCount, 0)
		try await reply("Yes", to: topic, admin)
		try await wait { member.boards.unreadCount == 1 }
		XCTAssertEqual(member.boards.bulletins.count, 0)

		let again = try await logIn("Zoe 2", to: server, login: "zoe", password: "lighthouse")

		try await wait { again.boards.boards.contains { $0.board.isBulletin && $0.start != nil } }
		XCTAssertEqual(again.boards.bulletins.count, 0)

		// Guests get the latest one, until they have seen it.
		let guest = try await logIn("Mira", to: server)

		try await wait { guest.boards.bulletins.map(\.title) == ["Be brief"] }
		guest.boards.dismiss(guest.boards.bulletins)
		XCTAssertEqual(guest.boards.bulletins.count, 0)
		guest.close()

		let guestAgain = try await logIn("Mira", to: server)

		try await wait { guestAgain.boards.boards.contains { $0.board.isBulletin && $0.start != nil } }
		XCTAssertEqual(guestAgain.boards.bulletins.count, 0)
		try await post("Be early", in: rules, admin)
		try await wait { guestAgain.boards.bulletins.map(\.title) == ["Be early"] }
	}

	// MARK: - News

	func testNewsBoard() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let news = try XCTUnwrap(admin.boards.newsBoard)

		XCTAssertFalse(admin.has(.news))
		XCTAssertTrue(admin.has(.boards))
		XCTAssertFalse(admin.boards.canMove(news, by: -1))
		admin.boards.select(news.id)

		let topic = try await post("Party", "Tonight", in: news, admin)

		XCTAssertEqual(topic.title, "Party")
		XCTAssertEqual(admin.news.items.count, 0)
		admin.boards.delete(news)
		try await wait { self.alerts.failure != nil }
		alerts.dismiss()

		// Without the link, the news are a page of their own again.
		var shown: [SessionPage] = []

		admin.show = { page, _ in shown.append(page) }
		try await admin.boards.save(BoardChanges(isNews: false), of: news)
		XCTAssertTrue(admin.has(.news))
		try await wait { admin.news.items.first?.post.text == "Party\nTonight" }
		XCTAssertEqual(shown, [])

		// Only one without topics can have them again.
		do {
			try await admin.boards.save(BoardChanges(isNews: true), of: news)
			XCTFail("linked")
		} catch let error as ServerError {
			XCTAssertEqual(error.code, .permissionDenied)
		}

		let count = admin.news.items.count

		admin.shownPage = .news

		let archive = try await createBoard("Archive", admin, BoardChanges(isNews: true))

		XCTAssertFalse(admin.has(.news))
		XCTAssertEqual(shown, [.boards])
		admin.shownPage = .boards
		try await wait { archive.start != nil }
		XCTAssertEqual(archive.topics.count, count)
		XCTAssertEqual(archive.unreadCount, 0)
	}

	// MARK: - Managing

	func testManaging() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let guest = try await logInGuest(to: server)

		XCTAssertFalse(guest.boards.canManage)

		let editor = BoardEditor(session: admin, contents: nil)

		XCTAssertFalse(editor.canSave)
		editor.name = "Bo\nats"
		editor.about = String(repeating: "x", count: 1001)
		XCTAssertFalse(editor.canSave)
		XCTAssertEqual(editor.problem, "The text is too long.")
		editor.about = "All about sails"
		editor.isClosed = true
		var isSaved = await editor.save()
		XCTAssertTrue(isSaved)

		let boats = try XCTUnwrap(admin.boards.selectedBoard)

		XCTAssertEqual([boats.board.name, boats.board.about], ["Bo ats", "All about sails"])
		XCTAssertTrue(boats.board.isClosed)
		XCTAssertEqual(guest.boards.boards.map(\.board.name), ["News"])

		// Naming the account lets it in.
		let second = BoardEditor(session: admin, contents: boats)

		await second.load()
		XCTAssertFalse(second.hasChanges)
		second.name = "Boats"
		second.add(user("guest"))
		XCTAssertEqual(second.accounts, [user("guest")])
		second.set(\.canRead, of: user("guest"), to: .given)
		second.set(\.canReply, of: user("guest"), to: .given)
		isSaved = await second.save()
		XCTAssertTrue(isSaved)
		try await wait { guest.boards.boards.map(\.board.name) == ["News", "Boats"] }
		XCTAssertTrue(guest.boards.boards[1].board.canReply)
		XCTAssertFalse(guest.boards.boards[1].board.canStartTopics)
		XCTAssertEqual(boats.board.access, [user("guest"): Board.Access(canRead: true, canReply: true)])

		// An unknown account is refused, and the text stays.
		let third = BoardEditor(session: admin, contents: boats)

		await third.load()
		third.add(user("nobody"))
		third.set(\.canRead, of: user("nobody"), to: .given)
		isSaved = await third.save()
		XCTAssertFalse(isSaved)
		XCTAssertNotNil(third.failure)

		// The order.
		let ropes = try await createBoard("Ropes", admin)

		XCTAssertEqual(admin.boards.boards.map(\.board.name), ["News", "Boats", "Ropes"])
		admin.boards.move(ropes, by: -1)
		try await wait { admin.boards.boards.map(\.board.name) == ["News", "Ropes", "Boats"] }
		admin.boards.move(from: [2], to: 0)
		try await wait { admin.boards.boards.map(\.board.name) == ["Boats", "News", "Ropes"] }
		try await wait { guest.boards.boards.map(\.board.name) == ["Boats", "News", "Ropes"] }

		admin.boards.delete(ropes)
		try await wait { admin.boards.boards.count == 2 && guest.boards.boards.count == 2 }
		XCTAssertEqual(admin.boards.closedBoard, Boards.ClosedBoard(name: "Ropes", draft: ""))
		XCTAssertNil(alerts.failure)
	}

	/// What the client says about somebody is what the server does.
	func testPermissions() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let member = try await logInMember(to: server)
		let values: [Bool?] = [nil, true, false]

		for isClosed in [false, true] {
			for (index, read) in values.enumerated() {
				let access = Board.Access(canRead: read, canStartTopics: values[(index + 1) % 3], canReply: values[(index + 2) % 3])
				let editor = BoardEditor(session: admin, contents: boats)

				await editor.load()
				editor.isClosed = isClosed
				editor.set(\.canRead, of: user("zoe"), to: RightSetting(access.canRead))
				editor.set(\.canStartTopics, of: user("zoe"), to: RightSetting(access.canStartTopics))
				editor.set(\.canReply, of: user("zoe"), to: RightSetting(access.canReply))
				editor.examined = "zoe"
				try await wait { editor.permissions != nil }

				let expected = try XCTUnwrap(editor.permissions)
				let isSaved = await editor.save()

				XCTAssertTrue(isSaved || !editor.hasChanges)
				try await wait {
					let board = member.boards.board(boats.id)?.board

					return (board != nil, board?.canStartTopics == true, board?.canReply == true) == (expected.canRead, expected.canStartTopics, expected.canReply)
				}
			}
		}
	}

	func testBoardsOfAccount() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let member = try await logInMember(to: server)

		admin.accounts.go(to: .select([]))
		admin.accounts.go(to: .select([user("zoe")]))
		try await wait { admin.accounts.editor?.boards?.count == 2 }

		let editor = try XCTUnwrap(admin.accounts.editor)
		let board = try XCTUnwrap(editor.boards?.first { $0.id == boats.id })

		XCTAssertEqual(editor.permissions(on: board, with: admin.power)?.canRead, true)
		XCTAssertFalse(editor.hasChanges)
		editor.set(Board.Access(canRead: false), on: board)
		XCTAssertEqual(editor.permissions(on: board, with: admin.power)?.canRead, false)
		XCTAssertTrue(admin.accounts.canSave)

		// The account itself stays as it is, so that nobody is disconnected.
		admin.accounts.save()
		try await wait { member.boards.boards.count == 1 }
		XCTAssertTrue(member.isConnected)
		XCTAssertEqual(boats.board.access, [user("zoe"): Board.Access(canRead: false)])
		try await wait { admin.accounts.editor.map { $0 !== editor && $0.boards != nil } == true }
		XCTAssertEqual(admin.accounts.editor?.access(to: boats.board), Board.Access(canRead: false))
		XCTAssertNil(alerts.failure)
	}

	/// The board that the user reads goes away, but what was typed stays.
	func testLostAccess() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let topic = try await post("Sails", in: boats, admin)
		let member = try await logInMember(to: server)
		let memberBoats = try await board("Boats", member)
		let memberTopic = try XCTUnwrap(memberBoats.topic(topic.id))

		try await open(memberTopic, member)
		member.boards.setDraft("My answer", for: memberTopic)
		member.boards.setDraft(Boards.Draft(title: "Oars", text: "Wood?"), for: memberBoats)
		try await admin.boards.save(BoardChanges(isClosed: true), of: boats)
		try await wait { member.boards.closedBoard != nil }
		XCTAssertEqual(member.boards.closedBoard, Boards.ClosedBoard(name: "Boats", draft: "Oars\n\nWood?\n\nMy answer"))
		XCTAssertNil(member.boards.selectedBoard)

		try await admin.boards.save(BoardChanges(isClosed: false), of: boats)

		let again = try await board("Boats", member)

		XCTAssertNil(member.boards.closedBoard)
		XCTAssertEqual(member.boards.topicDrafts[again.id]?.title, "Oars")
		XCTAssertEqual(member.boards.replyDrafts[topic.id], "My answer")
		XCTAssertNil(alerts.failure)
	}

	/// All entries of an account go at once.
	func testDeletedAccount() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let member = try await logInMember(to: server)

		try await post("Ropes", in: try await board("Boats", member), member)

		let topic = try await post("Sails", in: boats, admin)

		try await wait { member.boards.board(boats.id)?.topic(topic.id) != nil }

		let memberTopic = try XCTUnwrap(member.boards.board(boats.id)?.topic(topic.id))

		try await open(memberTopic, member)
		try await reply("Bye", to: memberTopic, member)
		try await wait { topic.replies.count == 1 && boats.topics.count == 2 }
		admin.accounts.delete([user("zoe")])
		try await wait { boats.topics.count == 1 && topic.replies.isEmpty && boats.start != nil }
		XCTAssertEqual(boats.board.topicCount, 1)
		XCTAssertEqual(boats.selectedTopic?.id, topic.id)
	}

	// MARK: - Size

	func testManyEntries() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let member = try await logInMember(to: server)
		let start = ContinuousClock.now

		try await server.order("fill Alex Large 600 4000")

		let large = try await board("Large", member)

		XCTAssertEqual(member.boards.unreadCount, 4600)
		XCTAssertEqual(large.topics.count, 50)

		while large.canLoadMore {
			member.boards.loadMoreTopics()
			try await wait { !large.wantsMore }
		}

		XCTAssertEqual(large.topics.count, 600)
		XCTAssertEqual(large.topics.map(\.title), (1...600).reversed().map { "Topic \($0)" })

		let topic = large.topics[0]

		try await open(topic, member)
		XCTAssertEqual(topic.firstUnreadID, topic.id)
		XCTAssertEqual(topic.replies.count, 4000)
		see(topic, member)
		XCTAssertEqual(member.boards.unreadCount, 599)

		// The next time, only the end is loaded.
		member.boards.selectTopic(nil)
		try await open(topic, member)
		XCTAssertEqual(topic.replies.count, 100)
		XCTAssertEqual(topic.earlierCount, 3900)
		member.boards.loadMoreReplies()
		try await wait { topic.replies.count == 200 }
		XCTAssertLessThan(ContinuousClock.now - start, .seconds(60))
	}
}
