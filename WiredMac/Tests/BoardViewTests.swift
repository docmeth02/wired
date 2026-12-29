import SwiftUI
import XCTest

@testable import WiredMacKit

/// The views of the boards in windows that are not shown.
final class BoardViewTests: ViewTestCase {
	override func setUp() async throws {
		try await super.setUp()
		showAllToAccessibility()
	}

	private func connect(_ model: AppModel, to server: TestServer) async throws -> Session {
		let count = model.sessions.count

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.count > count && model.sessions.last?.publicChat.people.isEmpty == false && model.sessions.last?.isConnected == true }

		return try XCTUnwrap(model.sessions.last)
	}

	private func openWindow(_ model: AppModel) -> NSWindow {
		openWindow(NSHostingView(rootView: MainView(model: model)), width: 1000, height: 560)
	}

	private func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
		let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
			windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
			keyCode: keyCode))

		NSApp.postEvent(event, atStart: true)

		let next = try XCTUnwrap(NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true))

		if modifiers.isEmpty || !window.performKeyEquivalent(with: next) {
			window.sendEvent(next)
		}
	}

	private func elements(_ object: NSObject) -> [NSObject] {
		[object] + object.accessibilityElements.flatMap(elements)
	}

	/// What VoiceOver says about everything in a window.
	private func labels(of window: NSWindow) -> [String] {
		elements(window).compactMap { $0.accessibilityName ?? $0.accessibilityText("accessibilityValue", .value) }
	}

	private func scrollViews(in view: NSView?) -> [NSScrollView] {
		view.map { [$0 as? NSScrollView].compactMap { $0 } + $0.subviews.flatMap(scrollViews) } ?? []
	}

	/// The keys open a topic where the user has stopped reading, and go back to the list.
	func testReading() async throws {
		let server = try await startBoardServer()

		try await server.order("fill Large 5 300")

		let guest = try await logIn("Mira", to: server)
		let reader = try await logIn("Alex", to: server, login: "admin")

		reader.shownPage = .boards
		try await wait { reader.boards.boards.count == 2 }
		reader.boards.select(reader.boards.boards[1].id)
		try await wait { reader.boards.selectedBoard?.topics.count == 5 }

		let id = try XCTUnwrap(reader.boards.selectedBoard?.topics.first?.id)

		// The replies have the numbers after that of their topic.
		try await reader.perform([.seen(.topic(id), id + 220)])
		reader.close()

		let model = try makeModel(bookmarks: [])
		let session = try await connect(model, to: server), boards = session.boards

		try await wait { boards.boards.count == 2 }
		boards.select(boards.boards[1].id)
		model.show(.boards, of: session)

		let window = openWindow(model)
		let board = try XCTUnwrap(boards.selectedBoard)

		// The window is in the background, so nothing is read yet.
		try await wait { board.topics.count == 5 && window.firstResponder is NSTableView }
		XCTAssertEqual(board.topics[0].unreadCount, 80)
		model.isWindowActive = true
		// The table may get its rows later than the model.
		try await wait {
			let table = self.scrollViews(in: window.contentView).first { ($0.documentView as? NSTableView)?.numberOfRows == 5 }?.documentView

			return table != nil && window.makeFirstResponder(table)
		}
		try press("\u{F701}", 125, in: window)
		try await wait { (window.firstResponder as? NSTableView)?.selectedRow == 0 }
		XCTAssertNil(board.selection)
		try press("\r", 36, in: window)
		try await wait { board.selection == id }

		let topic = try XCTUnwrap(board.selectedTopic)

		try await wait { topic.visibleEntries.contains(id + 221) }
		XCTAssertEqual(topic.firstUnreadID, id + 221)
		XCTAssertFalse(topic.visibleEntries.contains(id + 300))
		XCTAssertFalse(topic.visibleEntries.contains(id))
		try await wait { topic.unreadCount < 80 }
		XCTAssertGreaterThan(topic.unreadCount, 50)
		XCTAssertTrue(labels(of: window).contains("New replies"))
		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		// A new reply doesn't move what the user reads.
		try await boards.save(BoardChanges(access: [AccountID(kind: .user, name: "guest"): Board.Access(canReply: true)]), of: board)
		guest.shownPage = .boards
		try await wait { guest.boards.board(board.id)?.board.canReply == true }
		guest.boards.select(board.id)
		try await wait { guest.boards.selectedBoard?.topic(id) != nil }

		let guestTopic = try XCTUnwrap(guest.boards.selectedBoard?.topic(id))

		guest.boards.setDraft("The last one", for: guestTopic)
		guest.boards.reply(to: guestTopic)
		try await wait { topic.state.replyCount == 301 }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertFalse(topic.visibleEntries.contains(id + 301))

		// One's own reply is shown.
		boards.setDraft("My own", for: topic)
		boards.reply(to: topic)
		try await wait { topic.visibleEntries.contains(id + 302) }
		try await wait { topic.unreadCount == 0 }

		// Earlier replies appear above, and the user stays where the button was.
		let first = try XCTUnwrap(topic.replies.first?.id)
		let content = try XCTUnwrap(scrollViews(in: window.contentView).first { $0.documentView?.frame.height ?? 0 > 2000 })

		XCTAssertGreaterThan(first, id + 1)
		// On a slow Mac, the window may still be on its way to the user's own reply.
		try await wait {
			if !topic.visibleEntries.contains(id) {
				content.contentView.scroll(to: .zero)
				content.reflectScrolledClipView(content.contentView)
			}

			return topic.visibleEntries.contains(id)
		}

		let button = try XCTUnwrap(elements(window).first { $0.accessibilityName?.hasPrefix("Show Earlier Replies") == true })

		button.perform(NSSelectorFromString("accessibilityPerformPress"))
		try await wait { topic.replies.first.map { $0.id < first } == true && topic.visibleEntries.contains(first) }
		XCTAssertFalse(topic.visibleEntries.contains(id))

		try press("[", 33, .command, in: window)
		try await wait { board.selection == nil }
		model.close(session)
	}

	/// A new reply to a topic with thousands of them doesn't block the window.
	func testLargeTopic() async throws {
		let server = try await startBoardServer()

		try await server.order("fill Large 600 4000")

		let guest = try await logIn("Mira", to: server)
		let model = try makeModel(bookmarks: [])
		let session = try await connect(model, to: server), boards = session.boards

		try await wait { boards.boards.count == 2 }
		boards.select(boards.boards[1].id)
		model.show(.boards, of: session)

		let window = openWindow(model)
		let board = try XCTUnwrap(boards.selectedBoard)

		try await wait { board.topics.count == 50 }

		while board.canLoadMore {
			boards.loadMoreTopics()
			try await wait { !board.wantsMore }
		}

		XCTAssertEqual(board.topics.count, 600)
		boards.selectTopic(board.topics[0].id)

		let topic = try XCTUnwrap(board.selectedTopic)

		try await wait { topic.replies.count == 4000 && !topic.isOpening && topic.visibleEntries.contains(topic.id) }
		try await boards.save(BoardChanges(access: [AccountID(kind: .user, name: "guest"): Board.Access(canReply: true)]), of: board)
		guest.shownPage = .boards
		try await wait { guest.boards.board(board.id)?.board.canReply == true }
		guest.boards.select(board.id)
		try await wait { guest.boards.selectedBoard?.topic(topic.id) != nil }

		let guestTopic = try XCTUnwrap(guest.boards.selectedBoard?.topic(topic.id))
		let monitor = Task {
			var longest = Duration.zero, last = ContinuousClock.now

			while (try? await Task.sleep(for: .milliseconds(5))) != nil {
				longest = max(longest, ContinuousClock.now - last)
				last = .now
			}

			return longest
		}

		for number in 1...10 {
			guest.boards.setDraft(FormattedText("New \(number)"), for: guestTopic)
			guest.boards.reply(to: guestTopic)
			try await wait { topic.state.replyCount == 4000 + number && !guest.boards.isReplying }
		}

		window.displayIfNeeded()
		monitor.cancel()

		let longest = await monitor.value

		XCTAssertLessThan(longest, .milliseconds(500))
		XCTAssertLessThan(topic.visibleEntries.count, 60)
		model.close(session)
	}

	/// The first field of each sheet has the keys.
	func testFocus() async throws {
		let server = try await startBoardServer()
		let model = try makeModel(bookmarks: [])
		let session = try await connect(model, to: server), boards = session.boards

		session.shownPage = .boards
		try await wait { boards.selectedBoard?.start != nil && boards.canManage }

		let board = try XCTUnwrap(boards.selectedBoard)

		boards.setDraft(Boards.Draft(title: "Sails", text: "Who has some?"), for: board)
		try await boards.post(in: board)

		let topic = try XCTUnwrap(board.selectedTopic)

		boards.setDraft("I do", for: topic)
		boards.reply(to: topic)
		try await wait { topic.replies.count == 1 }

		for sheet in [AppModel.Sheet.newTopic(session, board), .editedEntry(session, topic.first), .editedEntry(session, topic.replies[0]), .board(session, nil), .board(session, board)] {
			let window = openWindow(NSHostingView(rootView: SheetView(model: model, sheet: sheet)), width: 640, height: 600)

			try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }
			window.close()
		}

		model.close(session)
	}

	/// Old servers have the news as before, and nothing of the boards. If a board shows the news, they have no page of their own.
	func testPagesOfServers() async throws {
		let oldServer = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])
		let old = try await connect(model, to: oldServer)
		let window = openWindow(model)

		try await wait { self.labels(of: window).contains("News") }
		XCTAssertFalse(labels(of: window).contains("Boards"))
		XCTAssertFalse(old.usesBoards)
		XCTAssertEqual(old.newsPage, .news)
		model.show(.accounts, of: old)
		old.accounts.go(to: .create)
		try await wait { old.accounts.editor != nil }
		XCTAssertNil(old.accounts.editor?.boards)
		model.close(old)

		let session = try await connect(model, to: try await startBoardServer())

		try await wait { self.labels(of: window).contains("Boards") }
		XCTAssertFalse(labels(of: window).contains("News"))
		try await wait { session.boards.boards.count == 1 }

		// The link to the news is removed, so both exist.
		try await session.boards.save(BoardChanges(isNews: false), of: session.boards.boards[0])
		try await wait { self.labels(of: window).contains("News") && self.labels(of: window).contains("Boards") }

		// The other server has the news on a board.
		let other = try await connect(model, to: try await startBoardServer())

		try await wait { other.boards.newsBoard != nil }
		model.show(.news, of: session)
		model.showOtherSession(forward: true)
		XCTAssertTrue(model.shownSession?.session === other)
		XCTAssertEqual(model.shownSession?.page, .boards)
		model.close(other)
		model.close(session)
	}
}
