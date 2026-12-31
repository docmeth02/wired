import Foundation
import Observation

/// The server has not linked a board with the news.
struct NewsRefusal: LocalizedError {
	var errorDescription: String? { String(localized: "Not linked with the news") }

	var failureReason: String? {
		String(localized: "Only one board can have the news. A board with topics can only get them if there are no news and everybody could read it before. A new board can take over the news.")
	}
}

/// The boards of a server, where users begin topics and answer them. This loads what the user looks at, and keeps it true.
@MainActor @Observable
final class Boards {
	/// What is typed but not sent.
	struct Draft: Equatable {
		var title = ""
		var text = FormattedText()

		var isEmpty: Bool { self == Draft() }
	}

	/// A board that the user was looking at and that is gone.
	struct ClosedBoard: Equatable {
		var name: String
		/// What the user has typed there and not sent.
		var draft: String
		/// The pictures that were chosen there and not sent.
		var pictures: [PictureDraft] = []
	}
	struct LostDraft: Identifiable {
		let id = UUID()
		/// Of the board or the topic.
		let name: String
		let text: String
		var pictures: [PictureDraft] = []
		/// The board, as long as it can come back.
		var board: EntryID?
	}


	/// What the client asks the server for.
	private enum Step: Equatable {
		case boards
		case topics(EntryID)
		case replies(EntryID, board: EntryID)
		/// A topic that has got a reply, but is not loaded.
		case topic(EntryID)
	}

	/// The most entries of an answer.
	private static let topicsLength = 50
	private static let repliesLength = 100
	/// How long the client waits after a refusal without a time.
	private static let retryDelay: UInt32 = 10
	private static let maximumRetryDelay: UInt32 = 300
	/// More messages are not kept for later.
	private static let maximumMessages = 1000
	private static let maximumMessageBytes = 10_000_000
	/// If there are more, the list of topics is loaded again.
	private static let maximumMissingTopics = 20
	/// How often a list can end early before the client gives up.
	private static let maximumInterruptions = 3
	private static let maximumBoards = 1000

	private(set) var boards: [BoardContents] = []
	private(set) var selection: BoardContents.ID?
	private(set) var closedBoard: ClosedBoard?
	/// Its number, as long as it can come back.
	@ObservationIgnored private var closedID: EntryID?
	/// Whether the list has come since the connection began.
	private(set) var isLoaded = false
	/// Why something could not be loaded.
	private(set) var failure: String?
	private(set) var isReplying = false

	/// By the numbers of the boards and topics.
	private(set) var topicDrafts: [EntryID: Draft] = [:]
	private(set) var replyDrafts: [EntryID: FormattedText] = [:]
	/// Where the topics of these are, which need not be loaded.
	@ObservationIgnored private var replyPlaces: [EntryID: (board: EntryID, title: String)] = [:]
	/// What was typed for boards and topics that are gone, if the user was somewhere else.
	private(set) var lostDrafts: [LostDraft] = []
	@ObservationIgnored private var topicPictures: [EntryID: PictureDraft] = [:]
	@ObservationIgnored private var replyPictures: [EntryID: PictureDraft] = [:]

	/// Whether the user sees the boards, so that entries are read.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, !oldValue {
				failure = nil
				load()
				noteReading()
			}
		}
	}

	/// Whether the window shows the boards, also while the user is in another application.
	@ObservationIgnored var isInWindow = false {
		didSet {
			if isInWindow, !oldValue {
				load()
			}
		}
	}

	/// How long the client waits before it tells the server what was read, and before it asks for the list of boards because
	/// something has happened that it can't count.
	@ObservationIgnored var delay = Duration.seconds(3)

	@ObservationIgnored private unowned let session: Session
	@ObservationIgnored private var store: String?
	@ObservationIgnored private var needsBoards = false
	@ObservationIgnored private var missingTopics: Set<EntryID> = []
	/// What this client has written. Guests can only change that.
	@ObservationIgnored private var ownEntries: Set<EntryID> = []
	/// How many answers with the number of a new entry are on their way.
	@ObservationIgnored private var writingCount = 0
	/// New entries that may be from this guest, which only that answer tells.
	@ObservationIgnored private var doubtfulEntries: [ServerMessage] = []

	@ObservationIgnored private var step: Step?
	/// What has come since the request. The answer may show the state before it.
	@ObservationIgnored private var arrivals: [ServerMessage] = []
	@ObservationIgnored private var arrivedByteCount = 0
	@ObservationIgnored private var doubtfulByteCount = 0
	/// Whether the answer to the request can't be used any more.
	@ObservationIgnored private var isAnswerObsolete = false

	/// What the server doesn't know yet.
	@ObservationIgnored private var newMarkers: [Place: EntryID] = [:]
	@ObservationIgnored private var isSendingMarkers = false
	/// Whether the server didn't take them for now, so that its numbers are too high.
	@ObservationIgnored private var areMarkersRefused = false
	/// How far the user has read here since the login.
	@ObservationIgnored private var markers: [Place: EntryID] = [:]
	/// The topics that were read since the request, whose numbers in the answer are old.
	@ObservationIgnored private var topicsRead: Set<EntryID> = []
	@ObservationIgnored private var work: Task<Void, Never>?
	@ObservationIgnored private var markerWork: Task<Void, Never>?
	@ObservationIgnored private var refreshing: Task<Void, Never>?

	init(session: Session) {
		self.session = session
	}

	var selectedBoard: BoardContents? {
		selection.flatMap { board($0) }
	}

	func board(_ id: BoardContents.ID) -> BoardContents? {
		boards.first { $0.id == id }
	}

	private func board(ofTopic id: EntryID) -> BoardContents? {
		boards.first { $0.topic(id) != nil }
	}

	/// The board whose topics are the News of older clients.
	var newsBoard: BoardContents? {
		boards.first(where: \.board.isNews)
	}

	// MARK: - Connection

	func connectionBegan() {
		stop()
		isLoaded = false
		failure = nil
		ownEntries = []
		missingTopics = []
		markers = [:]

		guard session.usesBoards, let agreement = session.agreement else {
			boards = []
			newMarkers = [:]

			return
		}

		// The numbers mean something else now. The same boards may be there again.
		if store != nil, store != agreement.parameters.store {
			boards.filter { !drafts(in: $0).isEmpty || !pictures(in: $0).isEmpty }.forEach(close)
			lostDrafts = lostDrafts.map { LostDraft(name: $0.name, text: $0.text, pictures: $0.pictures) }
			boards = []
			closedID = nil
			(selection, topicDrafts, replyDrafts, replyPlaces, newMarkers) = (nil, [:], [:], [:], [:])
			(topicPictures, replyPictures) = ([:], [:])
		}

		store = agreement.parameters.store
		boards.forEach { $0.invalidate() }
		needsBoards = true
		load()
	}

	/// What was read is sent once more after the next login, as nobody knows whether it arrives.
	func connectionEnded() {
		session.sendReadMarkers(newMarkers)
		stop()
	}

	private func stop() {
		for task in [work, markerWork, refreshing] {
			task?.cancel()
		}

		(work, markerWork, refreshing, step) = (nil, nil, nil, nil)
		(isSendingMarkers, areMarkersRefused) = (false, false)
	}

	// MARK: - Loading

	/// The user is not idle any more, and gets what has waited for that.
	func userReturned() {
		load()
	}

	func reload() {
		failure = nil
		needsBoards = true
		boards.forEach { $0.invalidate() }
		load()
	}

	func loadMoreTopics() {
		selectedBoard?.loadMore()
		load()
	}

	func loadMoreReplies() {
		selectedBoard?.selectedTopic?.loadMore()
		load()
	}

	/// Whether the selected topics or replies are on their way.
	var isLoading: Bool {
		failure == nil && session.isConnected
	}

	private var nextStep: Step? {
		guard failure == nil else { return nil }

		if needsBoards { return .boards }

		if isShown || isInWindow, let board = selectedBoard {
			if let topic = board.selectedTopic, topic.needsReplies { return .replies(topic.id, board: board.id) }
			if board.needsTopics { return .topics(board.id) }
		}

		if let topic = missingTopics.first { return .topic(topic) }

		return boards.first { $0.board.isBulletin && $0.start == nil && (session.isMember ? $0.unreadCount : $0.board.topicCount) > 0 }.map { .topics($0.id) }
	}

	/// Loads what is missing. What the user has not asked for waits while the user is idle.
	private func load(isWanted: Bool = true) {
		guard session.isConnected, session.usesBoards, work == nil, isWanted || !session.isIdle, nextStep != nil else { return }

		work = Task {
			var interruptions = 0
			var pauses = ObsoleteAnswers(delay: delay)

			while !Task.isCancelled, let step = nextStep {
				do {
					try await perform(step)
					try await pauses.wait(after: isAnswerObsolete)
				} catch let error as ServerError where error.code == .tooManyRequests {
					try? await Task.sleep(for: Self.pause(after: error))
				} catch let error as ServerError where error.code == .notFound && (step != .boards || interruptions < Self.maximumInterruptions) {
					// The list only ends like this if the access to a board has ended meanwhile.
					if step == .boards {
						interruptions += 1
						try? await Task.sleep(for: delay)
					} else if !Task.isCancelled {
						remove(step)
					}
				} catch {
					// The end of the connection is no failure of its own.
					if !Task.isCancelled, let error = error as? ServerError {
						failure = error.fullDescription
					}
				}
			}

			if !Task.isCancelled {
				work = nil
			}
		}
	}

	private static func pause(after error: any Error) -> Duration {
		.seconds(min(max((error as? ServerError)?.retryDelay ?? retryDelay, 1), maximumRetryDelay))
	}

	/// What the client has asked for does not exist any more.
	private func remove(_ step: Step) {
		switch step {
		case .boards: break
		case .topics(let id): removeBoard(id)
		case .replies(let id, let boardID): removeTopic(id, from: boardID)
		case .topic(let id):
			missingTopics.remove(id)

			if let board = board(ofTopic: id) {
				removeTopic(id, from: board.id)
			}
		}
	}

	private func perform(_ step: Step) async throws {
		var boards: [Board] = []
		var page: [StoredEntry] = []
		var hasMore = false
		var command = Command.boards
		var end = EntryID.max

		// The numbers in the answer should not be older than what the user has read.
		if !newMarkers.isEmpty, !areMarkersRefused {
			try? await sendMarkers()
			try Task.checkCancellation()

			// The user has read on meanwhile.
			guard newMarkers.isEmpty || areMarkersRefused else { return }
		}

		self.step = step
		(arrivals, arrivedByteCount) = ([], 0)
		topicsRead = Set(newMarkers.keys.compactMap { if case .topic(let id) = $0 { id } else { nil } })
		isAnswerObsolete = false

		defer {
			if !Task.isCancelled {
				self.step = nil
			}
		}

		switch step {
		case .boards: needsBoards = false
		case .topics(let id):
			end = board(id)?.start ?? .max
			command = .entries(.board(id), before: end == .max ? nil : end, limit: Self.topicsLength, sortedByLast: true)
		case .replies(let id, let boardID):
			end = board(boardID)?.topic(id)?.start ?? .max
			command = .entries(.topic(id), before: end == .max ? nil : end, limit: Self.repliesLength)
		case .topic(let id): command = .topicStart(id)
		}

		do {
			try await session.perform([command]) { [session] message in
				switch message {
				case .board(let board) where boards.count < Self.maximumBoards: boards.append(board)
				case .entry(let entry) where entry.kind == .post && page.count < 200:
					session.pictures.received(entry.pictures)
					page.append(entry)
				case .commandEnded(_, _, hasMore: true, _, _, _, _): hasMore = true
				default: break
				}
			}
		} catch {
			if step == .boards {
				needsBoards = true
			}

			throw error
		}

		try Task.checkCancellation()

		guard !isAnswerObsolete else {
			if step == .boards {
				needsBoards = true
			}

			return
		}

		// The messages in between are counted once more, but not in these.
		let unreadCounts = topicsRead.compactMap { id in board(ofTopic: id)?.topic(id).map { (topic: $0, count: $0.unreadCount) } }

		switch step {
		case .boards: take(boards)
		case .topics(let id):
			guard let board = board(id) else { break }

			board.take(page.filter { $0.place == .board(id) }, before: end, hasMore: hasMore)

			// Topics can have been deleted while there was no connection.
			if board.start == 0 {
				replyPlaces.filter { $0.value.board == id && board.topic($0.key) == nil }.keys.sorted().forEach { keepDraft(ofTopic: $0, on: id) }
			}

			// It is further down, so nobody has said yet what has become of it.
			if end == .max, let topic = board.selectedTopic, topic.lastEntry < board.start ?? 0 {
				missingTopics.insert(topic.id)
			}
		case .replies(let id, let boardID):
			guard let board = board(boardID), let topic = board.topic(id) else { break }

			page.first { $0.id == id }.map { entry in board.update(topic) { $0.take(entry) } }
			topic.take(page.filter { $0.place == .topic(id) }, before: end, hasMore: hasMore, counts: canBeUnread)
		case .topic(let id):
			missingTopics.remove(id)

			if let entry = page.first(where: { $0.id == id }), case .board(let boardID) = entry.place, let board = board(boardID) {
				if let topic = board.topic(id) {
					board.update(topic) { $0.take(entry) }
				} else if let topic = BoardTopic(entry) {
					board.add(topic)
				}
			}
		}

		arrivals.forEach { apply($0, isRepeated: true) }

		// One of the list may be gone by now.
		if step == .boards {
			selectBoard()
		}

		unreadCounts.forEach { $0.topic.setUnreadCount($0.count) }
		noteReading()
	}

	private func take(_ list: [Board]) {
		// The list may lack a board that was announced while it was on its way.
		let ids = Set(list.map(\.id) + arrivals.compactMap { if case .boardChanged(let board) = $0 { board.id } else { nil } })

		isLoaded = true
		boards.map(\.id).filter { !ids.contains($0) }.forEach(removeBoard)
		list.forEach(change)
		session.updateNewsPage()
	}

	private func selectBoard() {
		if selectedBoard == nil, closedBoard == nil {
			select(boards.first { $0.unreadCount > 0 }?.id ?? boards.first?.id)
		}
	}

	private func refreshLater() {
		guard refreshing == nil else { return }

		refreshing = Task {
			guard (try? await Task.sleep(for: delay)) != nil else { return }

			refreshing = nil
			needsBoards = true
			load(isWanted: false)
		}
	}

	// MARK: - Messages

	func receive(_ message: ServerMessage) {
		if writingCount > 0, !session.isMember, case .entryAdded(let entry) = message, entry.nick == session.ownPerson?.nick, doubtfulEntries.count < Self.maximumMessages, doubtfulByteCount < Self.maximumMessageBytes {
			doubtfulByteCount += message.byteCount

			return doubtfulEntries.append(message)
		}

		if let step {
			switch message {
			case .entriesOutdated(.board(let id)):
				let isAffected = switch step {
				case .boards, .topic: true
				case .topics(let board), .replies(_, let board): board == id
				}

				if isAffected {
					isAnswerObsolete = true
					(arrivals, arrivedByteCount) = ([], 0)
				}
			case .entryRemoved, .entryChanged, .readMarker:
				// The numbers of a board don't tell whether this is counted.
				if step == .boards {
					isAnswerObsolete = true
				}
			default: break
			}

			arrivals.append(message)
			arrivedByteCount += message.byteCount

			if arrivals.count > Self.maximumMessages || arrivedByteCount > Self.maximumMessageBytes {
				isAnswerObsolete = true
				(arrivals, arrivedByteCount) = ([], 0)
			}
		}

		apply(message, isRepeated: false)
		load(isWanted: false)
	}

	/// `isRepeated` means that this has already happened, but not to what has just been loaded.
	private func apply(_ message: ServerMessage, isRepeated: Bool) {
		switch message {
		case .boardChanged(let board): change(board)
		case .boardRemoved(let id): removeBoard(id)
		case .entriesOutdated(.board(let id)):
			guard let board = board(id), !isRepeated else { return }

			board.invalidate()
			needsBoards = true

		case .entryAdded(let entry):
			session.pictures.received(entry.pictures)
			add(entry, isRepeated: isRepeated)

		case .entryChanged(let entry):
			guard let (board, topic) = find(entry.place, entry.id) else {
				if entry.isDeleted, !isRepeated {
					refreshLater()
				}

				return
			}

			if entry.isDeleted {
				forgetUnread(entry.id, in: topic, of: board, isRepeated: isRepeated)
			}

			board.update(topic) { $0.change(entry) }

		case .entryRemoved(.board(let boardID), let id, _):
			if !isRepeated {
				board(boardID)?.topicRemoved()

				// It could have been unread.
				if board(boardID)?.topic(id) == nil {
					refreshLater()
				}
			}

			missingTopics.remove(id)
			removeTopic(id, from: boardID, isRepeated: isRepeated)

		case .reactionChanged(let change):
			let isOwn = session.isOwnAccount(change.login, isMember: true)

			_ = loadedTopics.contains { $0.changeReactions(change, isOwn: isOwn) }

		case .entryRemoved(let place, let id, let state):
			guard let (board, topic) = find(place, id) else {
				if !isRepeated {
					refreshLater()
				}

				return
			}

			forgetUnread(id, in: topic, of: board, isRepeated: isRepeated)
			board.update(topic) { $0.remove(id, state: state) }

		case .readMarker(.board(let id), let number, let count):
			guard number >= markers[.board(id)] ?? 0 else { return }

			board(id)?.markAsRead(upTo: number, unreadCount: count)

			// The server didn't know yet what was read here.
			if isSendingMarkers || !newMarkers.isEmpty {
				refreshLater()
			}
		case .readMarker(.topic(let id), let number, let count):
			guard number >= markers[.topic(id)] ?? 0 else { return }
			guard let (board, topic) = find(.topic(id), id) else { return refreshLater() }

			if !isRepeated {
				board.subtractUnread(topic.unreadCount - count)
			}

			topic.setUnreadCount(count)

		default: break
		}
	}

	/// The topic that an entry belongs to, if it is loaded.
	private var loadedTopics: some Sequence<BoardTopic> {
		boards.lazy.flatMap(\.topics)
	}

	/// An entry that is loaded.
	func entry(_ id: EntryID) -> StoredEntry? {
		loadedTopics.lazy.compactMap { $0.entry(id) }.first
	}

	private func find(_ place: Place, _ id: EntryID) -> (BoardContents, BoardTopic)? {
		switch place {
		case .chat: nil
		case .board(let boardID): board(boardID).flatMap { board in board.topic(id).map { (board, $0) } }
		case .topic(let topicID): board(ofTopic: topicID).flatMap { board in board.topic(topicID).map { (board, $0) } }
		}
	}

	private func change(_ board: Board) {
		if let known = self.board(board.id) {
			known.change(board)
		} else if boards.count < Self.maximumBoards {
			boards.append(BoardContents(board))
			// They are in its fields again.
			lostDrafts.removeAll { $0.board == board.id }
		}

		boards.sort { ($0.board.position, $0.id) < ($1.board.position, $1.id) }
		session.updateNewsPage()
	}

	private func removeBoard(_ id: EntryID) {
		guard let board = board(id) else { return }

		close(board)
		session.pictures.entriesDeleted(board.topics.flatMap { [$0.id] + $0.replies.map(\.id) }, areAll: false)

		if selection == id {
			selection = nil
		}

		boards.removeAll { $0.id == id }
		session.updateNewsPage()
	}

	/// Tells the user that the board is gone, and keeps what was typed there.
	private func close(_ board: BoardContents) {
		// The topic would not be there again with the board.
		moveDraftOfGoneTopic(on: board)

		let text = drafts(in: board).joined(separator: "\n\n"), pictures = pictures(in: board)
		let hasDrafts = !text.isEmpty || !pictures.isEmpty

		if board.id == selection, isShown || isInWindow || hasDrafts {
			(closedBoard, closedID) = (ClosedBoard(name: board.board.name, draft: text, pictures: pictures), board.id)
		} else if hasDrafts {
			lostDrafts.append(LostDraft(name: board.board.name, text: text, pictures: pictures, board: board.id))
		}
	}

	private func pictures(in board: BoardContents) -> [PictureDraft] {
		let replies = replyPlaces.filter { $0.value.board == board.id }.keys.sorted().map { replyPictures[$0] }

		return ([topicPictures[board.id]] + replies).compactMap(\.self).filter(\.hasPictures)
	}

	/// Whether something was typed or chosen here and not sent, also for what is gone.
	var hasDrafts: Bool {
		!topicDrafts.isEmpty || !replyDrafts.isEmpty || !lostDrafts.isEmpty || closedBoard?.draft.isEmpty == false || hasUnsentPictures
	}

	var hasUnsentPictures: Bool {
		([closedBoard?.pictures ?? []] + lostDrafts.map(\.pictures) + [Array(topicPictures.values), Array(replyPictures.values)])
			.contains { $0.contains(where: \.hasPictures) }
	}

	private func drafts(in board: BoardContents) -> [String] {
		let topic = topicDrafts[board.id]
		let replies = replyPlaces.filter { $0.value.board == board.id }.keys.sorted().map { replyDrafts[$0]?.fallback }

		return ([topic?.title, topic?.text.fallback] + replies).compactMap(\.self).filter { !$0.isEmpty }
	}

	/// The user doesn't need it any more.
	func dismiss(_ draft: LostDraft) {
		lostDrafts.removeAll { $0.id == draft.id }

		// Otherwise it would be there again with the board.
		if let id = draft.board {
			let topics = replyPlaces.filter { $0.value.board == id }.keys

			(topicDrafts[id], topicPictures[id]) = (nil, nil)
			topics.forEach { (replyDrafts[$0], replyPictures[$0], replyPlaces[$0]) = (nil, nil, nil) }
		}
	}

	private func removeTopic(_ id: EntryID, from boardID: EntryID, isRepeated: Bool = false) {
		keepDraft(ofTopic: id, on: boardID)

		guard let board = board(boardID), let topic = board.topic(id) else { return }

		if !isRepeated {
			board.subtractUnread(topic.unreadCount)
		}

		// The server has deleted the replies as well, without a message about each of them.
		session.pictures.entriesDeleted([id] + topic.replies.map(\.id), areAll: topic.hasAllReplies)
		board.remove(id)
	}

	/// The page itself says it if the topic is shown.
	private func keepDraft(ofTopic id: EntryID, on boardID: EntryID) {
		if boardID != selection || id != selectedBoard?.selection {
			moveDraft(ofTopic: id)
		}
	}

	/// The user leaves the page of something that is gone, which has shown what was typed there.
	private func leaveGonePage() {
		if let closedBoard, !closedBoard.draft.isEmpty || !closedBoard.pictures.isEmpty, closedID.flatMap({ board($0) }) == nil {
			lostDrafts.append(LostDraft(name: closedBoard.name, text: closedBoard.draft, pictures: closedBoard.pictures, board: closedID))
		}

		(closedBoard, closedID) = (nil, nil)
		selectedBoard.map(moveDraftOfGoneTopic)
	}

	private func moveDraftOfGoneTopic(on board: BoardContents) {
		if let id = board.selection, self.board(ofTopic: id) == nil {
			moveDraft(ofTopic: id)
		}
	}

	private func moveDraft(ofTopic id: EntryID) {
		let pictures = [replyPictures[id]].compactMap(\.self).filter(\.hasPictures)

		guard replyDrafts[id] != nil || !pictures.isEmpty, let place = replyPlaces[id] else { return }

		lostDrafts.append(LostDraft(name: place.title, text: replyDrafts[id]?.fallback ?? "", pictures: pictures))
		(replyDrafts[id], replyPictures[id], replyPlaces[id]) = (nil, nil, nil)
	}

	private func add(_ entry: StoredEntry, isRepeated: Bool) {
		let isUnread = canBeUnread(entry)

		switch entry.place {
		case .chat: return
		case .board(let id):
			guard let board = board(id), let topic = BoardTopic(entry, unreadCount: isUnread ? 1 : 0) else { return }

			board.count(entry, isUnread: isUnread)
			board.add(topic)

		case .topic(let id):
			if let board = board(ofTopic: id), let topic = board.topic(id) {
				let isSeen = isShown && board.id == selection && id == board.selection

				board.count(entry, isUnread: isUnread)
				board.update(topic) { $0.add(entry, isUnread: isUnread, isSeen: isSeen) }
			} else {
				let known = entry.board.flatMap { board($0) }

				known?.count(entry, isUnread: isUnread)

				if !isRepeated {
					find(id, on: known)
				}
			}
		}

		if !isRepeated, isUnread, !isIgnored(entry) {
			session.report(.news, "\(entry.nick): \(entry.title.isEmpty ? entry.text.string : entry.title)", .boards)
		}
	}

	/// Loads a topic that has got a reply, so that it takes its place in the list.
	private func find(_ id: EntryID, on board: BoardContents?) {
		if board == nil {
			// It could be on any of them.
			refreshLater()
		}

		// A list that is on its way may be too old to have it.
		if (board.map { [$0] } ?? boards).contains(where: { $0.start != nil || step == .topics($0.id) }) {
			missingTopics.insert(id)
		}

		if missingTopics.count > Self.maximumMissingTopics {
			missingTopics = []
			isAnswerObsolete = true
			boards.forEach { $0.invalidate() }
		}
	}

	private func forgetUnread(_ id: EntryID, in topic: BoardTopic, of board: BoardContents, isRepeated: Bool) {
		if topic.entry(id) == nil, topic.unreadCount > 0, !isRepeated {
			missingTopics.insert(topic.id)
			refreshLater()
		}

		guard topic.isUnread(id, counts: canBeUnread) else { return }

		topic.setUnreadCount(topic.unreadCount - 1)

		if !isRepeated {
			board.subtractUnread(1)
		}
	}

	// MARK: - Selection

	func select(_ id: BoardContents.ID?) {
		guard id != selection || closedBoard != nil else { return }

		leaveGonePage()
		selection = id
		load()
	}

	func selectTopic(_ id: BoardTopic.ID?) {
		if id != selectedBoard?.selection {
			leaveGonePage()
		}

		selectedBoard?.select(id)
		load()
	}

	/// Shows a topic that is loaded.
	func open(_ topic: BoardTopic) {
		select(topic.boardID)
		selectTopic(topic.id)
	}

	// MARK: - Reading

	/// Whether the user has written something, with this account or as this guest.
	func isOwn(_ entry: StoredEntry) -> Bool {
		ownEntries.contains(entry.id) || session.isOwnAccount(entry.login, isMember: entry.isMember)
	}

	func isIgnored(_ entry: StoredEntry) -> Bool {
		!entry.isDeleted && session.settings.ignores(nick: entry.nick, login: entry.login)
	}

	private func canBeUnread(_ entry: StoredEntry) -> Bool {
		!entry.isDeleted && !isOwn(entry)
	}

	/// The topics that are not from ignored users.
	func topics(of board: BoardContents) -> [BoardTopic] {
		board.topics.filter { !isIgnored($0.first) }
	}

	/// The replies that are not from ignored users.
	func replies(to topic: BoardTopic) -> [StoredEntry] {
		topic.replies.filter { !isIgnored($0) }
	}

	/// The first entry that is new for the user, and that is shown.
	func firstUnreadID(in topic: BoardTopic) -> EntryID? {
		guard let id = topic.firstUnreadID, id != topic.id else { return topic.firstUnreadID }

		return topic.replies.first { $0.id >= id && !isIgnored($0) }?.id
	}

	func unreadCount(of board: BoardContents) -> Int {
		let ignoredCount = board.topics.reduce(0) { $0 + (isIgnored($1.first) ? $1.unreadCount : 0) }

		return max(board.unreadCount - ignoredCount, 0)
	}

	var unreadCount: Int {
		boards.reduce(0) { $0 + unreadCount(of: $1) }
	}

	/// The user has scrolled to an entry of the selected topic, or away from it.
	func setVisible(_ isVisible: Bool, _ id: EntryID, in topic: BoardTopic) {
		if isVisible {
			topic.visibleEntries.insert(id)
			noteReading()
		} else {
			topic.visibleEntries.remove(id)
		}
	}

	private func noteReading() {
		guard isShown, let board = selectedBoard, let topic = board.selectedTopic, let last = topic.visibleEntries.max() else { return }

		// Nobody will ever see the replies of ignored users that follow.
		let isRest = topic.replies.reversed().prefix { $0.id > last }.allSatisfy { isIgnored($0) || !canBeUnread($0) }
		let id = isRest ? max(topic.replies.last?.id ?? last, last) : last
		let count = topic.unreadCount

		if topic.see(id, counts: canBeUnread) {
			board.subtractUnread(count - topic.unreadCount)
			save(.topic(topic.id), id)
		}
	}

	func markAsRead(_ topic: BoardTopic) {
		board(topic.boardID)?.subtractUnread(topic.unreadCount)
		topic.setUnreadCount(0)
		save(.topic(topic.id), topic.lastEntry)
	}

	func markAsRead(_ board: BoardContents) {
		guard let last = board.board.lastEntry else { return }

		board.markAsRead(upTo: last, unreadCount: 0)
		save(.board(board.id), last)
	}

	/// Tells the server later what was read. It only remembers that for members.
	private func save(_ place: Place, _ id: EntryID) {
		switch place {
		case .topic(let topic) where step != .boards: topicsRead.insert(topic)
		default: isAnswerObsolete = true
		}

		guard session.isMember else { return }

		markers[place] = max(markers[place] ?? 0, id)
		newMarkers[place] = max(newMarkers[place] ?? 0, id)
		sendMarkersLater()
	}

	private func sendMarkersLater(after pause: Duration? = nil) {
		guard markerWork == nil, session.isConnected else { return }

		markerWork = Task {
			var pause = pause ?? delay

			while !newMarkers.isEmpty, session.isConnected, (try? await Task.sleep(for: pause)) != nil {
				do {
					try await sendMarkers()
					pause = delay
				} catch {
					pause = Self.pause(after: error)
				}
			}

			if !Task.isCancelled {
				markerWork = nil
			}
		}
	}

	private func sendMarkers() async throws {
		let markers = newMarkers, store = store

		guard !markers.isEmpty else { return }

		newMarkers = [:]
		isSendingMarkers = true

		defer {
			if !Task.isCancelled {
				isSendingMarkers = false
			}
		}

		do {
			try await session.perform(markers.map { .seen($0.key, $0.value) })

			if areMarkersRefused {
				areMarkersRefused = false
				refreshLater()
			}
		} catch {
			// What doesn't exist any more needs no marker, and the numbers of another store mean something else.
			if ![.notFound, .permissionDenied].contains((error as? ServerError)?.code), store == self.store {
				newMarkers.merge(markers) { max($0, $1) }

				if !Task.isCancelled {
					areMarkersRefused = true
					sendMarkersLater(after: Self.pause(after: error))
				}
			}

			throw error
		}
	}

	// MARK: - Bulletins

	/// The topics that the server wants everybody to see and the user has not seen. Guests only get the latest one.
	var bulletins: [BoardTopic] {
		let topics = boards.filter(\.board.isBulletin).flatMap(topics).filter { !$0.first.isDeleted && !isOwn($0.first) }.sorted { $0.id > $1.id }

		guard !session.isMember else { return topics.filter(\.isFirstUnread) }

		let seen = session.settings.seenBulletins[session.address.key].flatMap { $0.store == store ? $0.entryID : nil } ?? 0

		return topics.first.map { $0.id > seen ? [$0] : [] } ?? []
	}

	/// The user has seen these, and doesn't need to be told again.
	func dismiss(_ bulletins: [BoardTopic]) {
		if !session.isMember, let store, let last = bulletins.map(\.id).max() {
			session.settings.seenBulletins[session.address.key] = ReadMarker(store: store, entryID: last)
		}

		bulletins.forEach(markAsRead)
	}

	// MARK: - Writing

	func setDraft(_ draft: Draft, for board: BoardContents) {
		topicDrafts[board.id] = draft.isEmpty ? nil : draft
	}

	func setDraft(_ text: FormattedText, for topic: BoardTopic) {
		replyDrafts[topic.id] = text.isEmpty ? nil : text
		replyPlaces[topic.id] = text.isEmpty && replyPictures[topic.id] == nil ? nil : (topic.boardID, topic.title)
	}

	/// The pictures for a new topic on a board.
	func pictures(for board: BoardContents) -> PictureDraft {
		draft(board.id, in: &topicPictures)
	}

	/// The pictures for the next reply to a topic.
	func pictures(for topic: BoardTopic) -> PictureDraft {
		let draft = draft(topic.id, in: &replyPictures)

		replyPlaces = replyPlaces.filter { replyDrafts[$0.key] != nil || replyPictures[$0.key] != nil }
		replyPlaces[topic.id] = (topic.boardID, topic.title)

		return draft
	}

	/// What was chosen for a topic that is gone.
	func pictures(ofTopic id: EntryID) -> [PictureDraft] {
		[replyPictures[id]].compactMap(\.self)
	}

	private func draft(_ id: EntryID, in drafts: inout [EntryID: PictureDraft]) -> PictureDraft {
		if let draft = drafts[id] { return draft }

		let draft = PictureDraft()

		drafts = drafts.filter { !$0.value.isEmpty }
		drafts[id] = draft

		return draft
	}

	/// The user may not use formatting any more.
	func removeFormatting() {
		topicDrafts = topicDrafts.mapValues { Draft(title: $0.title, text: $0.text.withoutFormatting) }
		replyDrafts = replyDrafts.mapValues(\.withoutFormatting)
	}

	/// Begins the topic of the draft for a board and shows it. Returns `false` if its pictures could not be sent, which
	/// then tell why.
	@discardableResult
	func post(in board: BoardContents) async throws -> Bool {
		let draft = topicDrafts[board.id] ?? Draft(), pictures = pictures(for: board)
		var id: EntryID?

		func post(with pictures: [Picture] = []) async throws {
			id = try await write(.write(.board(board.id), session.usable(draft.text), title: draft.title.plainLine, pictures: pictures.map(\.id)))
		}

		if !pictures.hasPictures {
			try await post()
		} else if await pictures.send(with: session, needing: .place, message: post) != .sent {
			return false
		}

		if topicDrafts[board.id] == draft {
			topicDrafts[board.id] = nil
		}

		if let id, board.topic(id) != nil {
			select(board.id)
			selectTopic(id)
		}

		return true
	}

	/// Whether the server would refuse a text because of its length.
	func isTooLong(_ text: FormattedText) -> Bool {
		text.plain().fallback.utf8.count > session.agreement?.parameters.textLength ?? .max
	}

	/// Sends the draft for a topic. If the server refuses it, the text stays.
	func reply(to topic: BoardTopic) {
		let draft = replyDrafts[topic.id] ?? FormattedText(), pictures = pictures(for: topic)

		guard !isReplying, session.isConnected, !draft.isEmpty || pictures.hasPictures, session.formattingProblem(of: draft) == nil,
			!isTooLong(draft) else { return }

		isReplying = true

		Task {
			defer { isReplying = false }

			let answered = topic.answered

			do {
				func reply(with pictures: [Picture] = []) async throws {
					try await write(.write(.topic(topic.id), session.usable(draft), answering: answered?.id, pictures: pictures.map(\.id)))
				}

				if !pictures.hasPictures {
					try await reply()
				} else {
					let outcome = await pictures.send(with: session, needing: answered == nil ? .place : .answered, message: reply)

					if outcome == .answeredIsGone {
						endAnswering(answered, in: topic)
					}

					guard outcome == .sent else { return }
				}

				if replyDrafts[topic.id] == draft {
					setDraft(FormattedText(), for: topic)
				}

				endAnswering(answered, in: topic)
			} catch let error as ServerError where error.code == .notFound && answered != nil {
				endAnswering(answered, in: topic)
				session.show(Chat.AnsweredIsGone())
			} catch {
				show(error)
			}
		}
	}

	/// The user may have begun to answer something else.
	private func endAnswering(_ answered: StoredEntry?, in topic: BoardTopic) {
		if topic.answered?.id == answered?.id {
			topic.answered = nil
		}
	}

	/// Creates something, and returns its number.
	private func create(_ command: Command) async throws -> EntryID? {
		var id: EntryID?

		try await session.perform([command]) { message in
			if case .commandEnded(_, _, _, _, let created?, _, _) = message {
				id = created
			}
		}

		return id
	}

	/// Returns the number of the new entry.
	@discardableResult
	private func write(_ command: Command) async throws -> EntryID? {
		writingCount += 1

		defer {
			writingCount -= 1

			if writingCount == 0 {
				let entries = doubtfulEntries

				(doubtfulEntries, doubtfulByteCount) = ([], 0)
				entries.forEach(receive)
			}
		}

		let id = try await create(command)

		if let id {
			ownEntries.insert(id)
		}

		return id
	}

	func canEdit(_ entry: StoredEntry) -> Bool {
		session.isConnected && !entry.isDeleted && isOwn(entry)
	}

	func canDelete(_ entry: StoredEntry) -> Bool {
		session.isConnected && !entry.isDeleted && (isOwn(entry) || session.has(.moderate))
	}

	/// Whether the user can delete a topic with what others have written there.
	func canDeleteAll(_ topic: BoardTopic) -> Bool {
		session.isConnected && session.has(.moderate) && (topic.state.replyCount > 0 || topic.first.isDeleted)
	}

	func save(_ draft: Draft, of entry: StoredEntry) async throws {
		var title: String?

		if case .board = entry.place {
			title = draft.title.plainLine
		}

		try await session.perform([.edit(entry.id, session.usable(draft.text), title: title)])
	}

	func delete(_ entry: StoredEntry, withReplies: Bool = false) {
		Task {
			do {
				try await session.perform([.deleteEntry(entry.id, withReplies: withReplies)])
			} catch {
				show(error)
			}
		}
	}

	// MARK: - Managing

	var canManage: Bool {
		session.isConnected && session.usesBoards && session.has(.manageBoards)
	}

	/// Creates a board and shows it, or changes one.
	func save(_ changes: BoardChanges, of board: BoardContents?) async throws {
		if let board {
			try await edit(board.id, changes)
		} else {
			var changes = changes
			let name = changes.name ?? ""
			let isNews = changes.isNews == true

			(changes.name, changes.isNews) = (nil, nil)

			let id = try await create(.createBoard(name, changes))

			if let id {
				select(id)

				if isNews {
					do {
						try await edit(id, BoardChanges(isNews: true))
					} catch {
						// The board exists nevertheless, and must not be created once more.
						show(error)
					}
				}
			}
		}
	}

	private func edit(_ id: Board.ID, _ changes: BoardChanges) async throws {
		do {
			try await session.perform([.editBoard(id, changes)])
		} catch let error as ServerError where error.code == .permissionDenied && changes.isNews == true {
			throw NewsRefusal()
		}
	}

	func delete(_ board: BoardContents) {
		Task {
			do {
				try await session.perform([.deleteBoard(board.id)])

				// Who deletes a board needs no note about it, unless there is a text to save.
				if closedBoard == ClosedBoard(name: board.board.name, draft: "") {
					select(boards.first?.id)
				}
			} catch {
				show(error)
			}
		}
	}

	func canMove(_ board: BoardContents, by offset: Int) -> Bool {
		canManage && boards.firstIndex { $0.id == board.id }.map { boards.indices.contains($0 + offset) } == true
	}

	func move(_ board: BoardContents, by offset: Int) {
		guard canMove(board, by: offset), let index = boards.firstIndex(where: { $0.id == board.id }) else { return }

		move(from: [index], to: offset > 0 ? index + offset + 1 : index + offset)
	}

	/// Changes the order with new places for as few boards as necessary.
	func move(from offsets: IndexSet, to offset: Int) {
		var order = boards
		var last = 0
		var commands: [Command] = []

		order.move(fromOffsets: offsets, toOffset: offset)

		for board in order {
			if board.board.position <= last {
				commands.append(.editBoard(board.id, BoardChanges(position: last + 1)))
				last += 1
			} else {
				last = board.board.position
			}
		}

		guard canManage, !commands.isEmpty else { return }

		Task {
			do {
				try await session.perform(commands)
			} catch {
				show(error)
			}
		}
	}

	/// The boards as they are now. The server doesn't tell each change of the access by itself.
	func current() async throws -> [Board] {
		do {
			return try await list()
		} catch let error as ServerError where error.code == .notFound {
			// The access to a board has ended meanwhile.
			return try await list()
		}
	}

	private func list() async throws -> [Board] {
		var list: [Board] = []

		try await session.perform([.boards]) { message in
			if case .board(let board) = message, list.count < Self.maximumBoards {
				list.append(board)
			}
		}

		return list
	}

	private func show(_ error: any Error) {
		// The page itself shows that the connection is lost.
		if error is ServerError || error is NewsRefusal {
			session.show(error)
		}
	}
}
