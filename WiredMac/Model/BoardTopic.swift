import Foundation
import Observation

/// A topic on a board, and the part of its replies that is loaded.
@MainActor @Observable
final class BoardTopic: Identifiable {
	/// More are not loaded.
	private static let maximumReplies = 5000
	private static let maximumBytes = 10_000_000
	private static let maximumTitleLength = 100

	let id: EntryID
	let boardID: EntryID
	/// The entry that began the topic, or its placeholder.
	private(set) var first: StoredEntry
	private(set) var state: TopicState
	/// The latest reply that somebody has told about. It may have been deleted meanwhile.
	private var knownReply: LatestReply?
	/// What others have written and the user has not read.
	private(set) var unreadCount: Int
	/// Without those that are not loaded, by their numbers.
	private(set) var replies: [StoredEntry] = []

	/// Whether the topic has no replies that are not loaded.
	var hasAllReplies: Bool { replies.count { !$0.isDeleted } >= state.replyCount }

	/// The number from which on all replies are known, or `nil` before the first answer. It is 0 if nothing is missing. What is
	/// before it may not be true any more.
	private(set) var start: EntryID?
	/// Whether the place where the user has stopped reading is not found yet.
	private(set) var isOpening = false
	/// The first entry that was unread when the user has opened the topic, or that came while nobody was looking.
	private(set) var firstUnreadID: EntryID?
	/// The reply that the user answers, instead of the topic itself.
	var answered: StoredEntry?
	/// Whether the user wants to see earlier replies.
	private(set) var wantsMore = false
	/// The last entry that the user has seen since the topic was opened.
	@ObservationIgnored private var lastSeen: EntryID = 0
	@ObservationIgnored private var byteCount = 0
	/// What the user has on the screen.
	@ObservationIgnored var visibleEntries: Set<EntryID> = []

	/// Returns `nil` if the entry doesn't begin a topic.
	init?(_ entry: StoredEntry, unreadCount: Int = 0) {
		guard case .board(let board) = entry.place else { return nil }

		id = entry.id
		boardID = board
		first = entry
		state = entry.topicState ?? TopicState(replyCount: 0, lastEntry: entry.id)
		knownReply = entry.latestReply
		self.unreadCount = entry.unreadCount ?? unreadCount
	}

	/// The number that decides about its place among the topics.
	var lastEntry: EntryID {
		state.lastEntry ?? id
	}

	/// Who has written last, or `nil` if there are no replies or it is not known.
	var latestReply: LatestReply? {
		guard state.replyCount > 0, let id = state.lastEntry else { return nil }

		return knownReply?.id == id ? knownReply : index(of: id).map { LatestReply(replies[$0]) }
	}

	/// The title, or the beginning of the text if it has none.
	var title: String {
		if first.isDeleted { return String(localized: "Deleted Topic") }

		return first.title.isEmpty ? first.words.firstLine(characters: Self.maximumTitleLength) : first.title
	}

	func entry(_ id: EntryID) -> StoredEntry? {
		id == self.id ? first : index(of: id).map { replies[$0] }
	}

	/// The place of a reply, or where it would be.
	private func position(of id: EntryID) -> Int {
		var (start, end) = (0, replies.count)

		while start < end {
			let middle = (start + end) / 2

			if replies[middle].id < id {
				start = middle + 1
			} else {
				end = middle
			}
		}

		return start
	}

	private func index(of id: EntryID) -> Int? {
		let position = position(of: id)

		return position < replies.count && replies[position].id == id ? position : nil
	}

	// MARK: - Loading

	private var isFull: Bool {
		replies.count >= Self.maximumReplies || byteCount >= Self.maximumBytes
	}

	var canLoadMore: Bool {
		start.map { $0 > 0 } == true && !isFull
	}

	/// The replies before those that are loaded.
	var earlierCount: Int {
		max(state.replyCount - replies.count { !$0.isDeleted }, 1)
	}

	var needsReplies: Bool {
		guard let start else { return true }

		// What is on the screen has to be true.
		return start > 0 && (replies.first.map { $0.id < start } == true || (isOpening || wantsMore) && !isFull)
	}

	/// The user begins to read.
	func open() {
		(isOpening, firstUnreadID, lastSeen) = (true, nil, 0)
	}

	func loadMore() {
		wantsMore = canLoadMore
	}

	/// Nothing is sure any more. It stays on the screen until it is loaded again.
	func invalidate() {
		start = nil
	}

	/// Forgets the replies when the user doesn't read them any more.
	func close() {
		(replies, byteCount, start, isOpening, firstUnreadID, wantsMore) = ([], 0, nil, false, nil, false)
	}

	/// Takes what the server has listed before `end`. `counts` tells which entries can be unread.
	func take(_ page: [StoredEntry], before end: EntryID, hasMore: Bool, counts: (StoredEntry) -> Bool) {
		let page = page.filter { $0.id != id && $0.id < end }

		replace(position(of: hasMore ? page.first?.id ?? 0 : 0)..<position(of: end), with: page)
		start = hasMore ? page.first?.id ?? 0 : 0
		wantsMore = false

		if isOpening {
			let unread = unreadEntries(after: 0, counts: counts)

			if start == 0 || unread.count >= unreadCount || isFull {
				firstUnreadID = unreadCount > 0 ? unread.suffix(unreadCount).first?.id : nil
				isOpening = false
			}
		}
	}

	private func replace(_ range: Range<Int>, with entries: [StoredEntry]) {
		byteCount += entries.reduce(0) { $0 + $1.byteCount } - replies[range].reduce(0) { $0 + $1.byteCount }
		replies.replaceSubrange(range, with: entries)
	}

	// MARK: - Changes

	/// Takes the topic as the server has listed it.
	func take(_ entry: StoredEntry) {
		replace(entry)

		if let count = entry.unreadCount {
			unreadCount = count
		}
	}

	func change(_ entry: StoredEntry) {
		var entry = entry

		entry.reactions = entry.isDeleted ? [] : self.entry(entry.id)?.reactions ?? []
		replace(entry)
	}

	/// Changes the reactions to an entry. Returns whether it is there.
	func changeReactions(_ change: ReactionChange, isOwn: Bool) -> Bool {
		guard var entry = entry(change.entryID) else { return false }

		if !entry.isDeleted {
			entry.reactions.apply(change, isOwn: isOwn)
			replace(entry)
		}

		return true
	}

	private func replace(_ entry: StoredEntry) {
		if entry.id == id {
			first = entry
		} else if let index = index(of: entry.id) {
			replace(index..<index + 1, with: [entry])
			removeFirst()
		}

		if let state = entry.topicState {
			self.state = state
		}

		if let reply = entry.latestReply {
			knownReply = reply
		}

		if answered?.id == entry.id {
			answered = entry
		}
	}

	/// Adds a new reply, unless it is already counted. `isUnread` tells whether the user has to read it, and `isSeen` whether the
	/// user is looking.
	func add(_ entry: StoredEntry, isUnread: Bool, isSeen: Bool) {
		if entry.id > lastEntry {
			state = TopicState(replyCount: state.replyCount + 1, lastEntry: entry.id)
			knownReply = LatestReply(entry)

			if isUnread {
				unreadCount += 1
			}
		}

		guard start != nil, index(of: entry.id) == nil else { return }

		let position = position(of: entry.id)

		replace(position..<position, with: [entry])

		if isUnread, !isSeen, !isOpening, firstUnreadID ?? 0 <= lastSeen {
			firstUnreadID = entry.id
		}

		removeFirst()
	}

	/// Makes room, for which one reply may not be enough.
	private func removeFirst() {
		while isFull, replies.count > 1 {
			replace(0..<1, with: [])

			if start != nil {
				start = replies[0].id
			}
		}
	}

	func remove(_ id: EntryID, state: TopicState?) {
		if let index = index(of: id) {
			replace(index..<index + 1, with: [])
		}

		if let state {
			self.state = state
		}

		if answered?.id == id {
			answered = nil
		}

		if firstUnreadID == id {
			firstUnreadID = replies.first { $0.id > id }?.id
		}
	}

	// MARK: - Reading

	/// The loaded entries after a number that can be unread.
	private func unreadEntries(after id: EntryID, counts: (StoredEntry) -> Bool) -> [StoredEntry] {
		(([first] + replies[position(of: id)...]).filter { $0.id > id && counts($0) })
	}

	/// Whether the user has not read an entry, or `false` if that is not known.
	func isUnread(_ id: EntryID, counts: (StoredEntry) -> Bool) -> Bool {
		guard unreadCount > 0, let entry = entry(id), counts(entry) else { return false }

		if id == self.id, start != 0 {
			return isFirstUnread
		}

		return start.map { $0 <= id } == true && unreadEntries(after: id, counts: counts).count < unreadCount
	}

	/// Whether the topic itself is unread, and not only replies.
	var isFirstUnread: Bool {
		unreadCount > state.replyCount
	}

	/// The user has seen everything up to an entry. Returns whether there was something new.
	func see(_ id: EntryID, counts: (StoredEntry) -> Bool) -> Bool {
		guard start != nil, !isOpening, id > lastSeen else { return false }

		lastSeen = id

		guard unreadCount > 0 else { return false }

		let count = min(unreadEntries(after: id, counts: counts).count, unreadCount)

		defer { unreadCount = count }

		return count < unreadCount
	}

	func setUnreadCount(_ count: Int) {
		unreadCount = max(count, 0)

		if unreadCount == 0 {
			firstUnreadID = nil
		}
	}
}

extension ServerMessage {
	/// The size of a message about a board, as far as it can be large.
	var byteCount: Int {
		switch self {
		case .entryAdded(let entry), .entryChanged(let entry): entry.byteCount
		case .boardChanged(let board): board.name.utf8.count + board.about.utf8.count + (board.access ?? [:]).keys.reduce(0) { $0 + $1.name.utf8.count }
		default: 0
		}
	}
}

extension StoredEntry {
	/// The text, or what stands for the pictures.
	var words: String { Transcript.Item.text(text.string, with: pictures) }

	var byteCount: Int {
		text.string.utf8.count + title.utf8.count + nick.utf8.count + login.utf8.count + text.styles.count * 32 + pictures.count * 256
	}
}

private extension String {
	/// The first line that has something in it, up to a length.
	func firstLine(characters count: Int) -> String {
		let line = split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""

		return line.count > count ? line.prefix(count) + "…" : line
	}
}
