import Foundation
import Observation

/// A board, and the part of its topics that is loaded.
@MainActor @Observable
final class BoardContents: Identifiable {
	/// More are not loaded.
	private static let maximumTopics = 5000
	private static let maximumBytes = 20_000_000

	let id: EntryID
	private(set) var board: Board
	/// What others have written and the user has not read, as far as it is known.
	private(set) var unreadCount: Int
	/// The latest activity comes first.
	private(set) var topics: [BoardTopic] = []
	/// All topics are known whose latest entry has this number or a higher one. It is 0 if nothing is missing, and `nil` before
	/// the first answer.
	private(set) var start: EntryID?
	/// The topic that the user reads. It may have been deleted meanwhile.
	private(set) var selection: BoardTopic.ID?
	private(set) var wantsMore = false

	init(_ board: Board) {
		id = board.id
		self.board = board
		unreadCount = board.unreadCount ?? 0
	}

	var selectedTopic: BoardTopic? {
		selection.flatMap(topic)
	}

	func topic(_ id: BoardTopic.ID) -> BoardTopic? {
		topics.first { $0.id == id }
	}

	/// Takes what the server says now.
	func change(_ board: Board) {
		self.board = board

		if let count = board.unreadCount {
			unreadCount = count
		}
	}

	func select(_ id: BoardTopic.ID?) {
		guard id != selection else { return }

		selectedTopic?.close()
		selection = id
		selectedTopic?.open()
	}

	// MARK: - Loading

	private var isFull: Bool {
		topics.count >= Self.maximumTopics || topics.reduce(0) { $0 + $1.first.byteCount } >= Self.maximumBytes
	}

	var canLoadMore: Bool {
		start.map { $0 > 0 } == true && !isFull
	}

	var needsTopics: Bool {
		start == nil || wantsMore && canLoadMore
	}

	func loadMore() {
		wantsMore = canLoadMore
	}

	/// Nothing is sure any more. It stays on the screen until it is loaded again.
	func invalidate() {
		start = nil
		topics.forEach { $0.invalidate() }
	}

	/// Takes the topics that the server has listed by their latest entries, before `end`.
	func take(_ page: [StoredEntry], before end: EntryID, hasMore: Bool) {
		let listed = page.compactMap { entry in
			topic(entry.id).map { topic in
				topic.take(entry)

				return topic
			} ?? BoardTopic(entry)
		}
		let ids = Set(listed.map(\.id))
		let lowest = listed.map(\.lastEntry).min() ?? 0
		// Otherwise the same ones would come again and again.
		let start = hasMore && lowest < end ? lowest : 0

		topics.removeAll { topic in
			// The first answer begins the list anew. Only the topic that the user reads stays, if it is further down.
			ids.contains(topic.id) || topic.lastEntry >= start && topic.lastEntry < end || end == .max && topic.id != selection
		}
		topics += listed
		self.start = start
		wantsMore = false
		sort()
	}

	private func sort() {
		topics.sort { $0.lastEntry > $1.lastEntry }
	}

	// MARK: - Changes

	/// Adds a topic that is new, or that has got its place among the others because of a new reply.
	func add(_ topic: BoardTopic) {
		guard start != nil, self.topic(topic.id) == nil else { return }

		topics.append(topic)
		sort()

		removeLast()
	}

	/// Makes room, for which one topic may not be enough.
	private func removeLast() {
		while isFull, let last = topics.lastIndex(where: { $0.id != selection }) {
			topics.remove(at: last)

			if start != nil {
				start = topics.last { $0.id != selection }?.lastEntry
			}
		}
	}

	func remove(_ id: BoardTopic.ID) {
		topics.removeAll { $0.id == id }
	}

	/// Changes a topic, which can get another place because of it.
	func update(_ topic: BoardTopic, _ change: (BoardTopic) -> Void) {
		let last = topic.lastEntry

		change(topic)

		if topic.lastEntry != last {
			sort()
		}

		removeLast()
	}

	/// Counts a new entry, unless it was counted before.
	func count(_ entry: StoredEntry, isUnread: Bool) {
		guard entry.id > board.lastEntry ?? 0 else { return }

		board.lastEntry = entry.id

		if case .board = entry.place {
			board.topicCount += 1
		}

		if isUnread {
			unreadCount += 1
		}
	}

	func topicRemoved() {
		board.topicCount = max(board.topicCount - 1, 0)
	}

	func subtractUnread(_ count: Int) {
		unreadCount = max(unreadCount - count, 0)
	}

	/// The user has read everything up to an entry with another client, or wants that.
	func markAsRead(upTo id: EntryID, unreadCount: Int) {
		self.unreadCount = unreadCount

		for topic in topics where unreadCount == 0 || topic.lastEntry <= id {
			topic.setUnreadCount(0)
		}

		// Of some topics, only a part was read.
		if topics.contains(where: { $0.unreadCount > 0 && $0.id <= id }) {
			start = nil
		}
	}
}
