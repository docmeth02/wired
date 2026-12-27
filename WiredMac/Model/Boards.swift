import Foundation
import Observation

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
	/// If there are more, the list of topics is loaded again.
	private static let maximumMissingTopics = 20
	private static let maximumBoards = 1000

	private(set) var boards: [BoardContents] = []
	private(set) var selection: BoardContents.ID?
	private(set) var closedBoard: ClosedBoard?
	/// Whether the list has come since the connection began.
	private(set) var isLoaded = false
	/// Why something could not be loaded.
	private(set) var failure: String?
	private(set) var isReplying = false

	/// By the numbers of the boards and topics.
	private(set) var topicDrafts: [EntryID: Draft] = [:]
	private(set) var replyDrafts: [EntryID: FormattedText] = [:]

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
	/// Whether the answer to the request can't be used any more.
	@ObservationIgnored private var isAnswerObsolete = false

	@ObservationIgnored private var newMarkers: [Place: EntryID] = [:]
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
		connectionEnded()
		isLoaded = false
		failure = nil
		ownEntries = []
		missingTopics = []

		guard session.usesBoards, let agreement = session.agreement else {
			boards = []

			return
		}

		// The numbers mean something else now.
		if store != nil, store != agreement.parameters.store {
			close(selectedBoard)
			boards = []
			(selection, topicDrafts, replyDrafts) = (nil, [:], [:])
		}

		store = agreement.parameters.store
		boards.forEach { $0.invalidate() }
		needsBoards = true
		load()
	}

	func connectionEnded() {
		sendMarkers()

		for task in [work, markerWork, refreshing] {
			task?.cancel()
		}

		(work, markerWork, refreshing, step) = (nil, nil, nil, nil)
	}

	// MARK: - Loading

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

	private func load() {
		guard session.isConnected, session.usesBoards, work == nil, nextStep != nil else { return }

		work = Task {
			while !Task.isCancelled, let step = nextStep {
				do {
					try await perform(step)
				} catch let error as ServerError where error.code == .tooManyRequests {
					try? await Task.sleep(for: .seconds(max(error.retryDelay ?? Self.retryDelay, 1)))
				} catch let error as ServerError where error.code == .notFound {
					if !Task.isCancelled {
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

	/// What the client has asked for does not exist any more.
	private func remove(_ step: Step) {
		switch step {
		case .boards: failure = ServerError(code: .notFound, text: "").fullDescription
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

		self.step = step
		arrivals = []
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
			try await session.perform([command]) { message in
				switch message {
				case .board(let board) where boards.count < Self.maximumBoards: boards.append(board)
				case .entry(let entry) where entry.kind == .post && page.count < 200: page.append(entry)
				case .commandEnded(_, _, hasMore: true, _, _): hasMore = true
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

		switch step {
		case .boards: take(boards)
		case .topics(let id):
			guard let board = board(id) else { break }

			board.take(page.filter { $0.place == .board(id) }, before: end, hasMore: hasMore)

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
		noteReading()
	}

	private func take(_ list: [Board]) {
		let ids = Set(list.map(\.id))

		isLoaded = true
		boards.map(\.id).filter { !ids.contains($0) }.forEach(removeBoard)
		list.forEach(change)
		session.updateNewsPage()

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
			load()
		}
	}

	// MARK: - Messages

	func receive(_ message: ServerMessage) {
		if writingCount > 0, !session.isMember, case .entryAdded(let entry) = message, entry.nick == session.ownPerson?.nick {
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
					arrivals = []
				}
			case .entryRemoved, .entryChanged, .readMarker:
				// The numbers of a board don't tell whether this is counted.
				if step == .boards {
					isAnswerObsolete = true
				}
			default: break
			}

			arrivals.append(message)
		}

		apply(message, isRepeated: false)
		load()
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

		case .entryAdded(let entry): add(entry, isRepeated: isRepeated)
		case .entryChanged(let entry):
			guard let (board, topic) = find(entry.place, entry.id) else { return }

			if entry.isDeleted {
				forgetUnread(entry.id, in: topic, of: board, isRepeated: isRepeated)
			}

			board.update(topic) { $0.change(entry) }

		case .entryRemoved(.board(let boardID), let id, _):
			if !isRepeated {
				board(boardID)?.topicRemoved()
			}

			missingTopics.remove(id)
			removeTopic(id, from: boardID, isRepeated: isRepeated)

		case .entryRemoved(let place, let id, let state):
			guard let (board, topic) = find(place, id) else { return }

			forgetUnread(id, in: topic, of: board, isRepeated: isRepeated)
			board.update(topic) { $0.remove(id, state: state) }

		case .readMarker(.board(let id), let number, let count):
			board(id)?.markAsRead(upTo: number, unreadCount: count)
		case .readMarker(.topic(let id), _, let count):
			guard let (board, topic) = find(.topic(id), id) else { return refreshLater() }

			if !isRepeated {
				board.subtractUnread(topic.unreadCount - count)
			}

			topic.setUnreadCount(count)

		default: break
		}
	}

	/// The topic that an entry belongs to, if it is loaded.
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
		}

		boards.sort { ($0.board.position, $0.id) < ($1.board.position, $1.id) }
		session.updateNewsPage()
	}

	private func removeBoard(_ id: EntryID) {
		guard let board = board(id) else { return }

		if selection == id {
			if isShown || isInWindow || hasDraft(board) {
				close(board)
			}

			selection = nil
		}

		boards.removeAll { $0.id == id }
		session.updateNewsPage()
	}

	/// Tells the user that the board is gone, and keeps what was typed there.
	private func close(_ board: BoardContents?) {
		guard let board else { return }

		closedBoard = ClosedBoard(name: board.board.name, draft: drafts(in: board).joined(separator: "\n\n"))
	}

	private func hasDraft(_ board: BoardContents) -> Bool {
		!drafts(in: board).isEmpty
	}

	private func drafts(in board: BoardContents) -> [String] {
		let topic = topicDrafts[board.id]

		return [topic?.title, topic?.text.fallback, board.selection.flatMap { replyDrafts[$0]?.fallback }].compactMap(\.self).filter { !$0.isEmpty }
	}

	private func removeTopic(_ id: EntryID, from boardID: EntryID, isRepeated: Bool = false) {
		guard let board = board(boardID), let topic = board.topic(id) else { return }

		if !isRepeated {
			board.subtractUnread(topic.unreadCount)
		}

		board.remove(id)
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
			} else if !isRepeated {
				// It could be on any board.
				refreshLater()

				if boards.contains(where: { $0.start != nil }) {
					missingTopics.insert(id)
				}

				if missingTopics.count > Self.maximumMissingTopics {
					missingTopics = []
					boards.forEach { $0.invalidate() }
				}
			}
		}

		if !isRepeated, isUnread, !isIgnored(entry) {
			session.report(.news, "\(entry.nick): \(entry.title.isEmpty ? entry.text.string : entry.title)", .boards)
		}
	}

	private func forgetUnread(_ id: EntryID, in topic: BoardTopic, of board: BoardContents, isRepeated: Bool) {
		guard topic.isUnread(id, counts: canBeUnread) else { return }

		topic.setUnreadCount(topic.unreadCount - 1)

		if !isRepeated {
			board.subtractUnread(1)
		}
	}

	// MARK: - Selection

	func select(_ id: BoardContents.ID?) {
		guard id != selection || closedBoard != nil else { return }

		closedBoard = nil
		selection = id
		load()
	}

	func selectTopic(_ id: BoardTopic.ID?) {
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
		let id = topic.replies.reversed().prefix { $0.id > last }.allSatisfy(isIgnored) ? max(topic.replies.last?.id ?? last, last) : last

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
		guard session.isMember else { return }

		newMarkers[place] = max(newMarkers[place] ?? 0, id)

		guard markerWork == nil else { return }

		markerWork = Task {
			var pause = delay

			while !newMarkers.isEmpty, (try? await Task.sleep(for: pause)) != nil {
				let markers = newMarkers

				(newMarkers, pause) = ([:], delay)

				do {
					try await session.perform(markers.map { .seen($0.key, $0.value) })
				} catch let error as ServerError where error.code == .tooManyRequests {
					newMarkers.merge(markers) { max($0, $1) }
					pause = .seconds(max(error.retryDelay ?? Self.retryDelay, 1))
				} catch {
					// The next one counts for this one, too.
				}
			}

			if !Task.isCancelled {
				markerWork = nil
			}
		}
	}

	private func sendMarkers() {
		session.sendReadMarkers(newMarkers)
		newMarkers = [:]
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
	}

	/// The user may not use formatting any more.
	func removeFormatting() {
		topicDrafts = topicDrafts.mapValues { Draft(title: $0.title, text: $0.text.withoutFormatting) }
		replyDrafts = replyDrafts.mapValues(\.withoutFormatting)
	}

	/// Begins the topic of the draft for a board and shows it.
	func post(in board: BoardContents) async throws {
		guard let draft = topicDrafts[board.id] else { return }

		let id = try await write(.write(.board(board.id), session.usable(draft.text), title: draft.title.plainLine))

		if topicDrafts[board.id] == draft {
			topicDrafts[board.id] = nil
		}

		if let id, board.topic(id) != nil {
			select(board.id)
			selectTopic(id)
		}
	}

	/// Sends the draft for a topic. If the server refuses it, the text stays.
	func reply(to topic: BoardTopic) {
		guard !isReplying, session.isConnected, let draft = replyDrafts[topic.id], session.formattingProblem(of: draft) == nil else { return }

		isReplying = true

		Task {
			defer { isReplying = false }

			do {
				let answered = topic.answered

				try await write(.write(.topic(topic.id), session.usable(draft), answering: answered?.id))

				if replyDrafts[topic.id] == draft {
					replyDrafts[topic.id] = nil
				}

				if topic.answered?.id == answered?.id {
					topic.answered = nil
				}
			} catch {
				show(error)
			}
		}
	}

	/// Creates something, and returns its number.
	private func create(_ command: Command) async throws -> EntryID? {
		var id: EntryID?

		try await session.perform([command]) { message in
			if case .commandEnded(_, _, _, _, let created?) = message {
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

				doubtfulEntries = []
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
			try await session.perform([.editBoard(board.id, changes)])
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
						try await session.perform([.editBoard(id, BoardChanges(isNews: true))])
					} catch {
						// The board exists nevertheless, and must not be created once more.
						show(error)
					}
				}
			}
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
		if let error = error as? ServerError {
			session.show(error)
		}
	}
}
