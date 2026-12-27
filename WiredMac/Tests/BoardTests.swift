import XCTest

@testable import WiredMacKit

/// Boards with a server for Wired 1.2.
class BoardTests: ServerTestCase {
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

	// MARK: - Reactions

	func testReactions() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let member = try await logInMember(to: server), guest = try await logInGuest(to: server)
		let topic = try await post("Sails", in: createBoard("Boats", admin), admin)
		let memberBoats = try await board("Boats", member), guestBoats = try await board("Boats", guest)
		let memberTopic = try XCTUnwrap(memberBoats.topics.first), guestTopic = try XCTUnwrap(guestBoats.topics.first)
		let sessions = [admin, member, guest]

		func summaries(_ id: EntryID) -> [String] {
			sessions.map { $0.reactions(to: id).map { "\($0.emoji)\($0.count)\($0.isOwn ? "!" : "")" }.joined(separator: " ") }
		}

		// The first entry is in the list of topics, and the replies are only loaded when somebody reads them.
		XCTAssertEqual(sessions.map { $0.canReact(to: topic.id) }, [true, true, false])
		member.react(with: "🎉", to: topic.id)
		try await wait { summaries(topic.id) == ["🎉1", "🎉1!", "🎉1"] }
		try await reply("The red ones", to: topic, admin)

		let reply = topic.replies[0].id

		XCTAssertFalse(member.canReact(to: reply))
		try await open(memberTopic, member)
		member.react(with: "👍", to: reply)
		try await wait { summaries(reply) == ["👍1", "👍1!", ""] }
		try await open(guestTopic, guest)
		XCTAssertEqual(summaries(reply), ["👍1", "👍1!", "👍1"])
		admin.react(with: "👍", to: reply)
		try await wait { summaries(reply) == ["👍2!", "👍2!", "👍2"] }

		// They are no replies, and stay when the text changes.
		XCTAssertEqual(topic.state.replyCount, 1)
		try await admin.boards.save(Boards.Draft(text: "The blue ones"), of: topic.replies[0])
		try await admin.boards.save(Boards.Draft(title: "Masts", text: "Hello"), of: topic.first)
		try await wait { guestTopic.title == "Masts" && guestTopic.replies[0].text == "The blue ones" }
		XCTAssertEqual(summaries(reply), ["👍2!", "👍2!", "👍2"])
		XCTAssertEqual(summaries(topic.id), ["🎉1", "🎉1!", "🎉1"])

		let list = ReactorList()

		try await list.load(reply, from: guest)
		XCTAssertEqual(list.reactors?.map(\.nicks), [["Zoe", "Alex"]])
		member.react(with: "👍", to: reply)
		try await wait { summaries(reply) == ["👍1!", "👍1", "👍1"] }
		XCTAssertEqual(list.reactors?.map(\.nicks), [["Alex"]])

		// Nothing is left on a placeholder.
		admin.boards.delete(topic.first)
		try await wait { sessions.allSatisfy { $0.boards.entry(topic.id)?.isDeleted == true } }
		XCTAssertEqual(summaries(topic.id), ["", "", ""])
		XCTAssertFalse(member.canReact(to: topic.id))
		XCTAssertNil(alerts.current)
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
		XCTAssertEqual(guestTopic.latestReply?.nick, "Alex")

		// The same is in the list for those who come later.
		let later = try await board("Boats", try await logInGuest("Kim", to: server))

		XCTAssertEqual(later.topics.map(\.latestReply), guestBoats.topics.map(\.latestReply))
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

	/// What was typed stays if the server has got too much.
	func testLimit() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let topic = try await post("Sails", in: try await createBoard("Boats", admin), admin)

		for number in 2...10 {
			try await reply(FormattedText("Reply \(number)"), to: topic, admin)
		}

		admin.boards.setDraft("One more", for: topic)
		admin.boards.reply(to: topic)
		try await wait { self.alerts.failure != nil && !admin.boards.isReplying }
		XCTAssertEqual(admin.boards.replyDrafts[topic.id], "One more")
		XCTAssertEqual(topic.replies.count, 9)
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
		} catch {
			XCTAssertTrue(error is NewsRefusal, "\(error)")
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
		try await wait { admin.boards.selection == boats.id }
		XCTAssertNil(admin.boards.closedBoard)
		XCTAssertNil(alerts.failure)

		// Only one board can have the news. The new one is there nevertheless.
		let fourth = BoardEditor(session: admin, contents: nil)

		fourth.name = "More News"
		fourth.isNews = true
		isSaved = await fourth.save()
		XCTAssertTrue(isSaved)
		XCTAssertTrue(try XCTUnwrap(alerts.failure).message.contains("Only one board can have the news"))
		XCTAssertEqual(admin.boards.selectedBoard?.board.name, "More News")
		XCTAssertEqual(admin.boards.selectedBoard?.board.isNews, false)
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
		try await wait { boats.board.access == [self.user("zoe"): Board.Access(canRead: false)] }
		try await wait { admin.accounts.editor.map { $0 !== editor && $0.boards != nil } == true }
		XCTAssertEqual(admin.accounts.editor?.access(to: boats.board), Board.Access(canRead: false))
		XCTAssertNil(alerts.failure)

		// If the server refuses it, the editor stays, and can save the rest.
		let second = try XCTUnwrap(admin.accounts.editor)

		second.set(Board.Access(canReply: false), on: boats.board)
		second.downloadLimit = "10"
		try await admin.perform([.deleteBoard(boats.id)])
		admin.accounts.save()
		try await wait { self.alerts.failure != nil && !admin.accounts.isSaving }
		XCTAssertTrue(admin.accounts.editor === second)
		try await wait { second.boards?.count == 1 }
		XCTAssertTrue(second.boardChanges.isEmpty)
		XCTAssertTrue(second.changesAccount)
		admin.accounts.save()
		try await wait { admin.accounts.editor.map { $0 !== second } == true }
		XCTAssertEqual(admin.accounts.editor?.downloadLimit, "10")
	}

	/// Whoever manages boards can change the access of an account that has more privileges, but not the account.
	func testBoardsOfPowerfulAccount() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let boats = try await createBoard("Boats", admin)
		var privileges = Privileges()

		privileges.editAccounts = true
		try await admin.perform([.createUser(UserAccount(name: "zoe", password: PasswordHash(password: "lighthouse"), group: "",
			privileges: privileges), rights: [:])])

		let helper = try await logInMember("Helper", to: server)

		try await wait { helper.boards.canManage }
		helper.accounts.go(to: .select([user("admin")]))
		try await wait { helper.accounts.editor?.boards?.count == 2 }

		let editor = try XCTUnwrap(helper.accounts.editor)

		XCTAssertEqual(helper.accounts.obstacle, .privileges)
		editor.set(Board.Access(canReply: true), on: boats.board)
		XCTAssertNil(helper.accounts.obstacle)
		XCTAssertTrue(helper.accounts.canSave)
		helper.accounts.save()
		try await wait { boats.board.access == [self.user("admin"): Board.Access(canReply: true)] }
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

	/// What was typed for something that ends while the user is somewhere else.
	func testLostDrafts() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let (boats, party) = (try await createBoard("Boats", admin), try await createBoard("Party", admin))
		let topics = (try await post("Sails", in: boats, admin), try await post("Oars", in: boats, admin))
		let member = try await logInMember(to: server)
		let memberBoats = try await board("Boats", member)

		try await wait { memberBoats.topics.count == 2 }
		member.boards.setDraft("Red ones", for: try XCTUnwrap(memberBoats.topic(topics.0.id)))
		member.boards.setDraft("Two", for: try XCTUnwrap(memberBoats.topic(topics.1.id)))
		member.boards.setDraft(Boards.Draft(title: "Rope", text: "Who?"), for: memberBoats)
		_ = try await board("Party", member)

		func lost() -> [[String]] {
			member.boards.lostDrafts.map { [$0.name, $0.text] }
		}

		admin.boards.delete(topics.0.first)
		try await wait { !lost().isEmpty }
		XCTAssertEqual(lost(), [["Sails", "Red ones"]])
		XCTAssertNil(member.boards.closedBoard)

		try await admin.boards.save(BoardChanges(isClosed: true), of: boats)
		try await wait { lost().count == 2 }
		XCTAssertEqual(lost(), [["Sails", "Red ones"], ["Boats", "Rope\n\nWho?\n\nTwo"]])
		XCTAssertEqual(member.boards.selectedBoard?.id, party.id)

		// The fields of the board are there again, those of the topic are not.
		try await admin.boards.save(BoardChanges(isClosed: false), of: boats)
		try await wait { member.boards.board(boats.id) != nil }
		XCTAssertEqual(lost(), [["Sails", "Red ones"]])
		XCTAssertEqual(member.boards.replyDrafts[topics.1.id], "Two")
		member.boards.dismiss(member.boards.lostDrafts[0])
		XCTAssertEqual(lost(), [])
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
		XCTAssertTrue(admin.accounts.canDeleteEntries(of: [user("zoe")]))
		admin.accounts.delete([user("zoe")], withEntries: true)
		try await wait { boats.topics.count == 1 && topic.replies.isEmpty && boats.start != nil }
		XCTAssertEqual(boats.board.topicCount, 1)
		XCTAssertEqual(boats.selectedTopic?.id, topic.id)
	}

	/// Without that, they stay, but nobody can change them any more.
	func testEntriesOfDeletedAccount() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let boats = try await createBoard("Boats", admin)
		let member = try await logInMember(to: server)

		try await post("Ropes", in: try await board("Boats", member), member)
		try await wait { boats.topics.count == 1 }
		admin.accounts.delete([user("zoe")])
		try await wait { !member.isConnected && !admin.accounts.isLoading && !admin.accounts.list.contains(self.user("zoe")) }
		try await createMember(admin)

		let again = try await board("Boats", try await logInMember("Zoe 2", to: server))

		XCTAssertEqual(again.topics.map(\.title), ["Ropes"])
		XCTAssertEqual(boats.topics.count, 1)
		XCTAssertNil(alerts.failure)
	}

	/// What others do must not make an idle user active, but it is there when the user comes back.
	func testIdleUser() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)
		let boats = try await createBoard("Boats", admin)
		let guest = try await logInGuest(to: server)
		let guestBoats = try await board("Boats", guest)

		try await server.order("idle Mira")
		try await wait { guest.isIdle }

		try await post("Sails", in: boats, admin)
		try await server.order("outdate \(boats.id)")
		try await wait { guestBoats.start == nil }

		let rules = try await createBoard("Rules", admin, BoardChanges(isBulletin: true))

		try await post("Be kind", in: rules, admin)
		try await admin.boards.save(BoardChanges(isNews: false), of: XCTUnwrap(admin.boards.newsBoard))
		try await wait { guest.has(.news) && guest.boards.boards.last?.board.topicCount == 1 }
		try await Task.sleep(for: .milliseconds(300))
		try await guest.perform([.ping])
		XCTAssertTrue(guest.isIdle)
		XCTAssertNil(guestBoats.start)

		guest.submit("I am here", in: guest.publicChat)
		try await wait { !guest.isIdle && guestBoats.start != nil && guest.boards.bulletins.map(\.title) == ["Be kind"] }
		XCTAssertEqual(guestBoats.topics.map(\.title), ["Sails"])
		XCTAssertNil(alerts.failure)
	}

	/// A server can send small entries first and then large ones, or make them larger.
	func testSizeLimits() throws {
		func entry(_ id: Int, _ size: Int, in place: String = "t1") throws -> StoredEntry {
			let message = "350 \(place)|\(id)|post|2026-12-24T12:00:00+00:00|Mira|mira|\(String(repeating: "x", count: size))|title=T|replies=0|last=\(id)"

			guard case .entry(let entry) = ServerMessage(Data(message.replacing("|", with: "\u{1C}").utf8)) else { throw MalformedMessage() }

			return entry
		}

		let large = 1_000_000
		let topic = try XCTUnwrap(BoardTopic(entry(1, 1, in: "b2"), unreadCount: 0))

		topic.take(try (2...101).map { try entry($0, 1) }, before: .max, hasMore: false) { _ in false }

		for id in 102...113 {
			topic.add(try entry(id, large), isUnread: false, isSeen: false)
		}

		XCTAssertLessThan(topic.replies.reduce(0) { $0 + $1.byteCount }, 10_000_000)
		XCTAssertEqual(topic.replies.last?.id, 113)
		topic.take(try (2...101).map { try entry($0, 1) }, before: .max, hasMore: false) { _ in false }

		for id in 80...101 {
			topic.change(try entry(id, large))
		}

		XCTAssertLessThan(topic.replies.reduce(0) { $0 + $1.byteCount }, 10_000_000)

		let board = BoardContents(try XCTUnwrap(Self.parsedBoard(Self.board())))

		board.take(try (1...100).map { try entry($0, 1, in: "b2") }, before: .max, hasMore: false)

		for id in 101...125 {
			board.add(try XCTUnwrap(BoardTopic(entry(id, large, in: "b2"), unreadCount: 0)))
		}

		XCTAssertLessThan(board.topics.reduce(0) { $0 + $1.first.byteCount }, 20_000_000)
		XCTAssertEqual(board.topics.first?.id, 125)

		var transcript = Transcript()

		for number in 1...10 {
			transcript.append(Transcript.Item(content: .said("x", by: "Mira"), number: EntryID(number)))
		}

		for number in 1...10 {
			transcript.change(Transcript.Item(content: .said(FormattedText(String(repeating: "x", count: large / 2)), by: "Mira"), number: EntryID(number)))
		}

		XCTAssertLessThan(transcript.entries.count, 5)
	}

	/// The client asks less and less often if the server says each time that the answer is not true any more.
	func testEndlessAnswers() async throws {
		let server = try await startServer(.scripted)
		var count = 0
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1") { command in
			guard command == "BOARDS" else { return [] }

			count += 1

			return ["357 b2", Self.board()]
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		session.boards.delay = .milliseconds(100)
		session.boards.reload()
		try await Task.sleep(for: .seconds(2))
		XCTAssertLessThan(count, 10)
	}

	// MARK: - Answers and messages in between

	/// Answers the questions for boards and entries, one after the other, and everything else with nothing. The last answer
	/// to a command counts for all that follow.
	private func logIn(answering answers: [String: [[String]]], agreement: String = "x1 draft=1 entries=1 change=1 boards=1") async throws
		-> (session: Session, asked: () -> [String]) {
		let server = try await startServer(.scripted)
		var left = answers, asked: [String] = []
		let work = server.answer(agreement: agreement) { command in
			guard let list = left[command] else { return [] }

			asked.append(command)

			if list.count > 1 {
				left[command]?.removeFirst()
			}

			return list[0]
		}

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server)

		prepare(session)

		return (session, { asked })
	}

	/// Nobody knows whether the server has done what it didn't answer any more. So the text stays and nothing is sent again.
	func testLostAnswers() async throws {
		let server = try await startServer(.scripted)
		let creating = ["SAY", "WRITE", "PAGE", "CREATECODE"]
		var received: [String] = []
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1 page=1 invites=1") { command in
			let name = String(command.prefix { $0 != " " })

			if creating.contains(name) {
				received.append(command)
				try? server.closeConnection()
			}

			return switch command {
			case "BOARDS": [Self.board()]
			case Self.topics: [Self.topic()]
			default: []
			}
		}

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server)

		prepare(session)
		settings["Alex"]?.reconnectsAutomatically = true
		try await wait { session.boards.boards.first?.topics.count == 1 }

		func lose(_ action: () async -> Void) async throws {
			let count = received.count, connections = session.connectionCount

			await action()
			try await wait { received.count == count + 1 && session.connectionCount == connections + 1 && session.isConnected && !session.publicChat.isLoading }
			// Whatever is sent after the login comes before this.
			try await session.perform([.ping])
			XCTAssertEqual(received.count, count + 1)
		}

		func fail(_ action: () async throws -> Void) async {
			do {
				try await action()
				XCTFail("no error")
			} catch {
				XCTAssertTrue(error is LinkError, "\(error)")
			}
		}

		let topic = try XCTUnwrap(session.boards.boards.first?.topics.first)

		session.boards.setDraft("A reply", for: topic)
		try await lose { session.boards.reply(to: topic) }
		XCTAssertEqual(session.boards.replyDrafts[topic.id]?.string, "A reply")

		let board = try XCTUnwrap(session.boards.boards.first)

		session.boards.setDraft(Boards.Draft(title: "Rope", text: "Who has some?"), for: board)
		try await lose { await fail { try await session.boards.post(in: board) } }
		XCTAssertEqual(session.boards.topicDrafts[2]?.title, "Rope")
		try await lose { await fail { _ = try await session.page("Help") } }
		try await lose { _ = await session.codes.create(count: 3, validFor: nil, note: "") }
		try await lose { session.submit("Hello", in: session.publicChat) }
		XCTAssertEqual(received.map { $0.prefix { $0 != " " } }, ["WRITE", "WRITE", "PAGE", "CREATECODE", "SAY"])
	}

	private static let topics = "ENTRIES b2|limit=50|sort=last", replies = "ENTRIES t5|limit=100"

	private static func board(topics: Int = 1, last: Int = 5, unread: Int = 1) -> String {
		"360 2|Boats|write=1|answer=1|position=1|topics=\(topics)|last=\(last)|unread=\(unread)"
	}

	private static func topic(replies: Int = 0, last: Int = 5, unread: Int = 1) -> String {
		"350 b2|5|post|2026-12-24T12:00:00+00:00|Mira|mira|Who has some?|title=Sails|replies=\(replies)|last=\(last)|unread=\(unread)"
	}

	private static func parsedBoard(_ message: String) -> Board? {
		if case .board(let board) = ServerMessage(Data(message.replacing("|", with: "\u{1C}").utf8)) { board } else { nil }
	}

	private static func parsedReply(_ id: Int, _ text: String) -> StoredEntry? {
		let message = reply(352, id, text) + "|board=2"

		return if case .entryAdded(let entry) = ServerMessage(Data(message.replacing("|", with: "\u{1C}").utf8)) { entry } else { nil }
	}

	private static func reply(_ code: Int, _ id: Int, _ text: String, topic: Int = 5) -> String {
		"\(code) t\(topic)|\(id)|post|2026-12-24T12:00:00+00:00|Mira|mira|\(text)"
	}

	/// What others do while the server answers is neither lost nor counted twice.
	func testMessagesDuringAnswer() async throws {
		let (session, _) = try await logIn(answering: [
			"BOARDS": [[Self.board()], [Self.board(last: 6, unread: 2)]],
			// The topic is still as it was before the reply.
			Self.topics: [[Self.reply(352, 6, "Me"), Self.topic()]],
			Self.replies: [[Self.reply(353, 6, "Not me"), "354 t5|7|replies=2|last=8", Self.reply(350, 6, "Me"), Self.reply(350, 7, "Gone"),
				Self.reply(350, 8, "Yes"), Self.reply(352, 8, "Yes"), Self.reply(352, 9, "Really")]],
		])

		try await wait { session.boards.selectedBoard?.topic(5)?.state.lastEntry == 6 }

		let board = try XCTUnwrap(session.boards.selectedBoard), topic = try XCTUnwrap(board.topic(5))

		XCTAssertEqual(topic.state.replyCount, 1)
		XCTAssertEqual(topic.unreadCount, 2)
		try await wait { board.unreadCount == 2 }
		try await open(topic, session)
		XCTAssertEqual(topic.replies.map(\.text.string), ["Not me", "Yes", "Really"])
		XCTAssertEqual(topic.state, TopicState(replyCount: 3, lastEntry: 9))
		XCTAssertNil(session.boards.failure)
	}

	/// An answer that was already on its way when everything became outdated is not used.
	func testOutdatedAnswer() async throws {
		let (session, asked) = try await logIn(answering: [
			"BOARDS": [[Self.board(last: 7)]],
			Self.topics: [[Self.topic(replies: 2, last: 7)]],
			Self.replies: [[Self.reply(350, 6, "Old"), "357 b2", Self.reply(350, 7, "Older")], [Self.reply(350, 7, "New")]],
		])

		try await wait { session.boards.selectedBoard?.topic(5) != nil }
		session.boards.selectTopic(5)

		let topic = try XCTUnwrap(session.boards.selectedBoard?.topic(5))

		try await wait { !topic.isOpening }
		XCTAssertEqual(topic.replies.map(\.text.string), ["New"])
		try await wait { session.boards.selectedBoard?.start == 0 }
		XCTAssertEqual(asked().filter { $0 == Self.replies }.count, 2)
		XCTAssertEqual(asked().filter { $0 == Self.topics }.count, 2)
		XCTAssertEqual(asked().filter { $0 == "BOARDS" }.count, 2)
	}

	/// What the user reads while an answer with the old numbers is on its way stays read.
	func testReadingDuringAnswer() async throws {
		let server = try await startServer(.scripted)
		var asked: [String] = [], isRead = false
		var session: Session?
		/// The command that the user is faster than.
		var place: String?
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1") { command in
			asked.append(command)

			if command == place, let session, let topic = session.boards.selectedBoard?.topic(5) {
				place = nil
				session.boards.markAsRead(topic)

				return command == "BOARDS" ? [Self.board()] : [Self.topic()]
			}

			switch command {
			case "SEEN t5|5":
				isRead = true

				return []
			case "BOARDS": return [Self.board(unread: isRead ? 0 : 1)]
			case Self.topics: return [Self.topic(unread: isRead ? 0 : 1)]
			default: return []
			}
		}

		defer { work.cancel() }

		let reader = try await logIn("Alex", to: server), boards = reader.boards

		session = reader
		boards.delay = .seconds(1)
		reader.shownPage = .boards

		for command in ["BOARDS", Self.topics] {
			isRead = false
			boards.reload()
			try await wait { boards.isLoaded && boards.selectedBoard?.start == 0 && boards.unreadCount == 1 && boards.selectedBoard?.topic(5)?.unreadCount == 1 }
			asked = []
			place = command
			boards.reload()
			try await wait { place == nil && boards.selectedBoard?.start == 0 }
			XCTAssertEqual(boards.unreadCount, 0, command)
			XCTAssertEqual(boards.selectedBoard?.topic(5)?.unreadCount, 0, command)
			try await wait { asked.contains("SEEN t5|5") }

			// Another client was not as far.
			try server.send("356 t5|3|1")
			try server.send("353 t5|4|post|2026-12-24T12:00:00+00:00|Mira|mira|x")
			try await Task.sleep(for: .milliseconds(100))
			XCTAssertEqual(boards.unreadCount, 0, command)
		}
	}

	/// If the server doesn't take the markers for now, they are sent again, and then the numbers are asked for once more.
	func testRefusedMarkers() async throws {
		let server = try await startServer(.scripted)
		var seenCount = 0
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1") { command in
			switch command {
			case "SEEN t5|5":
				seenCount += 1

				return seenCount == 1 ? ["541|retry=1"] : []
			case "BOARDS": return [Self.board(unread: seenCount > 1 ? 0 : 1)]
			case Self.topics: return [Self.topic(unread: seenCount > 1 ? 0 : 1)]
			default: return []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server), boards = session.boards

		prepare(session)
		try await wait { boards.selectedBoard?.topic(5) != nil }
		boards.markAsRead(try XCTUnwrap(boards.selectedBoard?.topic(5)))
		try await wait { seenCount == 1 }
		boards.reload()
		try await wait { boards.selectedBoard?.start == 0 }
		XCTAssertEqual(boards.selectedBoard?.topic(5)?.unreadCount, 0)
		try await wait { seenCount == 2 && boards.unreadCount == 0 }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(seenCount, 2)
	}

	/// The highest numbers that a server can send are no danger.
	func testLargeNumbers() async throws {
		let largest = Int.max, id = EntryID.max
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1") { command in
			switch command {
			case "BOARDS": [Self.board(topics: largest, last: 5, unread: largest), Self.board(topics: Int(UInt32.max), unread: Int(UInt32.max))
				.replacing("360 2|", with: "360 3|"), "360 4|Sails|position=\(largest)|unread=\(UInt32.max)"]
			case Self.topics: [Self.topic(replies: Int(UInt32.max), last: 5, unread: Int(UInt32.max))]
			default: []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		prepare(session)
		try await wait { session.boards.boards.count == 3 }
		XCTAssertGreaterThan(session.boards.unreadCount, Int(UInt32.max))
		session.boards.select(2)
		try await wait { session.boards.selectedBoard?.topic(5) != nil }

		let topic = try XCTUnwrap(session.boards.selectedBoard?.topic(5))

		try await open(topic, session)
		try server.send(Self.reply(352, Int(id), "Last"))
		try await wait { topic.replies.count == 1 }
		see(topic, session)
		XCTAssertEqual(topic.unreadCount, 0)
	}

	/// The memory for topics has a limit, also while the user reads the oldest one.
	func testLimitOfTopics() throws {
		func parse(_ message: String) -> ServerMessage? {
			ServerMessage(Data(message.replacing("|", with: "\u{1C}").utf8))
		}

		func entry(_ number: Int) throws -> StoredEntry {
			guard case .entry(let entry) = parse("350 b2|\(number)|post|2026-12-24T12:00:00+00:00|Mira|mira|x|replies=0|last=\(number)") else {
				throw MalformedMessage()
			}

			return entry
		}

		guard case .board(let board) = parse(Self.board()) else { return XCTFail("no board") }

		let contents = BoardContents(board)

		contents.take(try (1...4990).map(entry), before: .max, hasMore: false)
		contents.select(1)

		for number in 4991...5100 {
			contents.add(try XCTUnwrap(BoardTopic(entry(number))))
		}

		XCTAssertLessThan(contents.topics.count, 5001)
		XCTAssertEqual(contents.topics.last?.id, 1)
		XCTAssertEqual(contents.start, contents.topics.dropLast().last?.id)
	}

	/// A busy server is asked again, and what doesn't exist any more disappears.
	func testRefusedQuestions() async throws {
		let (session, asked) = try await logIn(answering: [
			"BOARDS": [["541|retry=1"], [Self.board()]],
			Self.topics: [["541|retry=1"], [Self.topic()]],
			Self.replies: [["540 Not Found"]],
		])

		try await wait { session.boards.selectedBoard?.topic(5) != nil }
		XCTAssertNil(session.boards.failure)
		XCTAssertEqual(asked(), ["BOARDS", "BOARDS", Self.topics, Self.topics])

		let picture = session.pictures.picture(Picture(id: 31, kind: .png, size: 100, name: "Harbor.png", dimensions: PictureDimensions(width: 10, height: 10)), of: 5)

		session.boards.selectTopic(5)
		try await wait { session.boards.selectedBoard?.topics.isEmpty == true }
		XCTAssertFalse(picture.canBeLoaded)
		XCTAssertEqual(session.boards.selectedBoard?.selection, 5)
		XCTAssertNil(session.boards.selectedBoard?.selectedTopic)

		let (other, _) = try await logIn(answering: ["BOARDS": [[Self.board()]], Self.topics: [["500 Command Failed"], [Self.topic()]]])

		// Another error waits for the user.
		try await wait { other.boards.failure != nil }
		XCTAssertTrue(other.boards.selectedBoard?.topics.isEmpty == true)
		other.boards.reload()
		try await wait { other.boards.selectedBoard?.topics.count == 1 }
		XCTAssertNil(other.boards.failure)
	}

	/// Without the present access, saving could undo what others have changed. Drafts in all topics of a lost board are kept.
	func testLostBoard() async throws {
		let (session, _) = try await logIn(answering: [
			"BOARDS": [[Self.board(topics: 2)], ["500 Command Failed"]],
			Self.topics: [[Self.topic(), Self.topic().replacing("|5|", with: "|4|")]],
		])

		try await wait { session.boards.selectedBoard?.topics.count == 2 }

		let board = try XCTUnwrap(session.boards.selectedBoard)
		let editor = BoardEditor(session: session, contents: board)

		editor.name = "Ships"
		await editor.load()
		XCTAssertNotNil(editor.failure)
		XCTAssertFalse(editor.canSave)

		for topic in board.topics.sorted(by: { $0.id < $1.id }) {
			session.boards.setDraft(FormattedText("Answer to \(topic.id)"), for: topic)
		}

		// What is too long for the server stays in the field.
		let text = FormattedText(String(repeating: "x", count: 65537))
		let topic = board.topics[0]

		XCTAssertTrue(session.boards.isTooLong(text))
		session.boards.setDraft(text, for: topic)
		session.boards.reply(to: topic)
		XCTAssertFalse(session.boards.isReplying)
		session.boards.setDraft(FormattedText("Answer to \(topic.id)"), for: topic)

		session.boards.receive(.boardRemoved(2))
		XCTAssertEqual(session.boards.closedBoard?.draft, "Answer to 4\n\nAnswer to 5")
	}

	/// A reply to a topic that isn't loaded can be on any board.
	func testUnknownTopic() async throws {
		let server = try await startServer(.scripted)
		var isAsked = false
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1") { command in
			switch command {
			case "BOARDS": return [Self.board(last: isAsked ? 6 : 5, unread: isAsked ? 2 : 1)]
			case Self.topics: return []
			case "ENTRIES t5|after=0|limit=1":
				isAsked = true

				return [Self.topic(replies: 1, last: 6, unread: 2)]
			default: return []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		prepare(session)
		try await wait { session.boards.selectedBoard?.start == 0 }
		try server.send(Self.reply(352, 6, "Me"))
		try await wait { session.boards.selectedBoard?.topics.first?.state.replyCount == 1 }
		XCTAssertEqual(session.boards.selectedBoard?.topics.first?.unreadCount, 2)
		try await wait { session.boards.unreadCount == 2 }
	}

	/// The board of a reply is known, so nobody has to ask for all of them. A list tells what is true at its place.
	func testUnknownTopicOnKnownBoard() async throws {
		let (session, asked) = try await logIn(answering: [
			"BOARDS": [["540 Not Found"], [Self.board()]],
			Self.topics: [[]],
			"ENTRIES t5|after=0|limit=1": [[Self.topic(replies: 1, last: 6, unread: 2)]],
		])

		try await wait { session.boards.selectedBoard?.start == 0 }
		session.boards.receive(.entryAdded(try XCTUnwrap(Self.parsedReply(6, "Me"))))
		try await wait { session.boards.selectedBoard?.topics.first?.state.replyCount == 1 }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(session.boards.unreadCount, 2)
		XCTAssertNil(session.boards.failure)
		XCTAssertEqual(asked().count { $0 == "BOARDS" }, 2)
	}

	/// A server that never ends the list is not asked for ever.
	func testListThatNeverEnds() async throws {
		let (session, asked) = try await logIn(answering: ["BOARDS": [["540 Not Found"]]])

		try await wait { session.boards.failure != nil }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(asked().count { $0 == "BOARDS" }, 4)
	}

	/// The list of topics can be older than a reply that arrives before its end.
	func testReplyDuringTopics() async throws {
		let (session, _) = try await logIn(answering: [
			"BOARDS": [[Self.board()]],
			Self.topics: [[Self.reply(352, 6, "Me") + "|board=2"]],
			"ENTRIES t5|after=0|limit=1": [[Self.topic(replies: 1, last: 6, unread: 2)]],
		])

		try await wait { session.boards.selectedBoard?.topics.map(\.id) == [5] }
		XCTAssertEqual(session.boards.selectedBoard?.topics.first?.unreadCount, 2)
	}

	/// So many that the client loads the list again instead of each topic.
	func testManyRepliesDuringTopics() async throws {
		let (session, _) = try await logIn(answering: [
			"BOARDS": [[Self.board()]],
			Self.topics: [(100...120).map { Self.reply(352, $0, "Me", topic: $0 - 50) + "|board=2" }, [Self.topic(replies: 1, last: 120, unread: 2)]],
		])

		try await wait { session.boards.selectedBoard?.topics.map(\.id) == [5] }
	}

	/// A board of the list that is gone at its end is not selected.
	func testBoardRemovedDuringList() async throws {
		let (session, _) = try await logIn(answering: [
			"BOARDS": [[Self.board(), "360 3|Ships|position=2|topics=0", "362 2"]],
		])

		try await wait { session.boards.isLoaded }
		XCTAssertEqual(session.boards.boards.map(\.id), [3])
		XCTAssertEqual(session.boards.selection, 3)
		XCTAssertNil(session.boards.closedBoard)
	}

	/// A new board can be missing in a list that was requested before.
	func testBoardAnnouncedDuringList() async throws {
		let (session, _) = try await logIn(answering: [
			"BOARDS": [[Self.board()], [Self.board(), Self.board(topics: 0).replacing("360 2|Boats", with: "361 3|Ships")]],
			Self.topics: [[]],
		])

		try await wait { session.boards.boards.count == 1 }
		session.boards.receive(.boardChanged(try XCTUnwrap(Self.parsedBoard("360 3|Ships|position=2|topics=0"))))
		session.boards.select(3)
		session.boards.reload()
		try await wait { session.boards.isLoaded && session.boards.boards.count == 2 && session.boards.selectedBoard?.start == 0 }
		XCTAssertEqual(session.boards.selection, 3)
		XCTAssertNil(session.boards.closedBoard)
	}

	/// The list of topics tells who has answered last, and new replies change that.
	func testLatestReply() async throws {
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1") { command in
			switch command {
			case "BOARDS": [Self.board(last: 7)]
			case Self.topics: [Self.topic(replies: 2, last: 7) + "|last-nick=Kim|last-time=2026-12-25T12:00:00+00:00"]
			default: []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		prepare(session)
		try await wait { session.boards.selectedBoard?.topic(5) != nil }

		let topic = try XCTUnwrap(session.boards.selectedBoard?.topic(5))

		XCTAssertEqual(topic.latestReply?.nick, "Kim")
		XCTAssertEqual(topic.latestReply?.date, Date(protocolString: "2026-12-25T12:00:00+00:00"))
		try server.send(Self.reply(352, 8, "Me") + "|board=2")
		try await wait { topic.state.replyCount == 3 }
		XCTAssertEqual(topic.latestReply?.nick, "Mira")

		// Nobody has told who has written the one before.
		try server.send("354 t5|8|replies=2|last=7")
		try await wait { topic.state.replyCount == 2 }
		XCTAssertNil(topic.latestReply)
	}

	/// If the server can't delete what somebody has written, the account can be gone nevertheless, so nobody can try again.
	func testInterruptedDeletion() async throws {
		let (session, asked) = try await logIn(answering: [
			"DELETEUSER zoe|entries=1": [["500 Command Failed"]], "BOARDS": [[]], "USERS": [["611 Done"]], "GROUPS": [["621 Done"]],
		])

		try await wait { session.accounts.canDeleteEntries(of: [self.user("zoe")]) && session.boards.isLoaded }
		XCTAssertFalse(session.accounts.canDeleteEntries(of: [AccountID(kind: .group, name: "crew")]))
		session.accounts.delete([user("zoe")], withEntries: true)
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.message, "If the account is gone nevertheless, the server deletes what it has written later by itself.")
		try await wait { asked().contains("USERS") }
	}

	/// Boards need the capability for entries, so a server that offers only the boards gets no question for them.
	func testBoardsWithoutEntries() async throws {
		let (session, asked) = try await logIn(answering: ["BOARDS": [[Self.board()]]], agreement: "x1 draft=1 boards=1")

		XCTAssertFalse(session.usesBoards)
		XCTAssertTrue(session.hasNews)
		XCTAssertEqual(session.newsPage, .news)
		XCTAssertEqual(asked(), [])
	}

	/// What was typed and the open topic stay when the connection comes back, unless the server has begun anew.
	func testReconnecting() async throws {
		let server = try await startServer(.scripted)
		var store = "A"
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 boards=1", parameters: "protocol=1.2 command=262144 text=65536 store=\(store)") { command in
			switch command {
			case "BOARDS": [Self.board()]
			case Self.topics: [Self.topic()]
			default: []
			}
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		prepare(session)
		try await wait { session.boards.selectedBoard?.topic(5) != nil }

		let topic = try XCTUnwrap(session.boards.selectedBoard?.topic(5))

		try await open(topic, session)
		session.boards.setDraft("I do", for: topic)

		for (next, isKept) in [("A", true), ("B", false)] {
			store = next
			try server.closeConnection()
			try await wait { !session.isConnected }
			session.reconnect()
			try await wait { session.isConnected && (isKept ? session.boards.selectedBoard?.start == 0 : session.boards.closedBoard != nil) }
			XCTAssertEqual(session.boards.replyDrafts[5]?.string, isKept ? "I do" : nil)
			XCTAssertEqual(session.boards.selectedBoard?.selection, isKept ? 5 : nil)
			XCTAssertEqual(session.boards.closedBoard?.draft, isKept ? nil : "I do")
		}

		// Also what was typed on boards that are not shown.
		try await wait { !session.boards.boards.isEmpty }

		let boats = try XCTUnwrap(session.boards.boards.first)

		session.boards.select(boats.id)
		try await wait { boats.topic(5) != nil }
		session.boards.setDraft("I do", for: try XCTUnwrap(boats.topic(5)))
		session.boards.setDraft(Boards.Draft(title: "Rope", text: "Who?"), for: boats)
		session.shownPage = .chat
		session.boards.select(nil)
		store = "C"
		try server.closeConnection()
		try await wait { !session.isConnected }
		session.reconnect()
		try await wait { session.isConnected && !session.boards.lostDrafts.isEmpty }
		// The first one was on the page that the user has left.
		XCTAssertEqual(session.boards.lostDrafts.map { [$0.name, $0.text] }, [["Boats", "I do"], ["Boats", "Rope\n\nWho?\n\nI do"]])
		XCTAssertEqual(session.boards.lostDrafts.map(\.board), [nil, nil])
	}

	// MARK: - Size

	func testManyEntries() async throws {
		let server = try await startBoardServer()
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		try await server.order("fill Large 600 4000")

		let member = try await logInMember(to: server)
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
	}
}

/// The board with the news of a real server, which clients for Wired 1.1 and older servers use as well.
final class NewsBoardTests: ServerTestCase {
	override class var serverVersion: TestServer.Version { .extended }

	private func connect(_ nick: String = "Alex", login: String = "admin", to server: TestServer) async throws -> Session {
		let session = try await logIn(nick, to: server, login: login)

		session.settings.reconnectsAutomatically = true
		session.boards.delay = .milliseconds(50)
		session.shownPage = .boards
		try await wait { session.boards.newsBoard?.start != nil }

		return session
	}

	private func titles(_ session: Session) -> [String] {
		session.boards.newsBoard?.topics.map(\.title) ?? []
	}

	private func post(_ title: String, _ text: FormattedText, in board: BoardContents, _ session: Session) async throws {
		session.boards.setDraft(Boards.Draft(title: title, text: text), for: board)
		try await session.boards.post(in: board)
	}

	/// Both sides see what the other one posts.
	func testOldClient() async throws {
		let server = try await startServer(.wired)
		let (alex, mira) = (try await connect(to: server), try await connect("Mira", login: "guest", to: server))
		let board = try XCTUnwrap(alex.boards.newsBoard)

		XCTAssertEqual(titles(alex), [])
		try await server.order("wire")
		try await server.order("type /post from wire")
		try await wait { self.titles(alex) == ["from wire"] && self.titles(mira) == ["from wire"] }
		XCTAssertEqual(alex.boards.unreadCount, 1)

		try await post("Party", "On **Friday**", in: board, alex)
		try await wait { self.titles(mira) == ["Party", "from wire"] }
		try await server.order("type /news")
		try await server.order("shows Party")
		try await server.order("shows On **Friday**")

		// Replies only exist on the board.
		alex.boards.setDraft("I will be there", for: board.topics[0])
		alex.boards.reply(to: board.topics[0])
		try await wait { mira.boards.newsBoard?.topics.first?.state.replyCount == 1 }
		try await server.order("type /news -1")
		try await server.order("shows Displayed 1 post")
		try await server.order("hides I will be there")

		alex.boards.delete(try XCTUnwrap(board.topics.last?.first))
		try await wait { self.titles(alex) == ["Party"] && self.titles(mira) == ["Party"] }

		// Clients for Wired 1.1 can't see the replies, so the topics stay when one of them clears the news.
		try await alex.perform([.clearNews])
		try await server.order("type /post again")
		try await wait { self.titles(alex) == ["again", "Party"] && self.titles(mira) == ["again", "Party"] }
		XCTAssertNil(alerts.current)
	}

	/// An administrator who updates finds the old posts on the board. They are not new, and can be deleted.
	func testUpdate() async throws {
		let server = try await startServer(.wired)

		try await server.order("update third second first")

		let alex = try await connect(to: server)
		let board = try XCTUnwrap(alex.boards.newsBoard)

		XCTAssertEqual(alex.boards.boards.count, 1)
		XCTAssertEqual(titles(alex), ["third", "second", "first"])
		XCTAssertEqual([alex.boards.unreadCount, alex.boards.bulletins.count, board.board.topicCount], [0, 0, 3])
		XCTAssertEqual(board.topics.map(\.first.nick), ["Old", "Old", "Old"])
		XCTAssertFalse(alex.has(.news))

		// An older version has run in between.
		try await server.order("add fourth")
		try await wait { self.titles(alex) == ["fourth", "third", "second", "first"] }
		alex.boards.delete(board.topics[1].first)
		try await wait { self.titles(alex) == ["fourth", "second", "first"] }
		XCTAssertNil(alerts.current)
	}

	/// Everything is there after each kind of end. Without the database, the news come back from their file, with new numbers.
	func testRestarts() async throws {
		let server = try await startServer(.wired)
		let alex = try await connect(to: server)
		let mira = try await connect("Mira", login: "guest", to: server)

		try await post("Party", "Tonight", in: XCTUnwrap(alex.boards.newsBoard), alex)
		try await alex.boards.save(BoardChanges(name: "Crew", isClosed: true), of: nil)
		try await wait { alex.boards.boards.count == 2 }

		let id = alex.boards.newsBoard?.topics.first?.id

		for order in ["restart", "kill"] {
			let counts = [alex, mira].map(\.connectionCount)

			try await server.order(order)
			try await wait { zip([alex, mira], counts).allSatisfy { $0.connectionCount > $1 && $0.isConnected } && self.titles(alex) == ["Party"] && self.titles(mira) == ["Party"] }
			XCTAssertEqual(alex.boards.boards.map(\.board.name), ["News", "Crew"])
			XCTAssertEqual(mira.boards.boards.map(\.board.name), ["News"])
			XCTAssertEqual(alex.boards.newsBoard?.topics.first?.id, id)
		}

		try await server.order("reset")
		try await wait { alex.isConnected && alex.boards.boards.map(\.board.name) == ["News"] && alex.boards.newsBoard?.topics.map(\.first.text.string) == ["Party\nTonight"] }
		XCTAssertEqual(alex.boards.unreadCount, 0)
	}
}

/// The same with the script that other tests use, so that both behave the same.
final class SimulatedBoardTests: BoardTests {
	override class var serverVersion: TestServer.Version { .simulated }
}
