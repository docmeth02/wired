import AppKit

/// What a user may read of the public chat from before the login.
enum HistoryAccess: Comparable {
	case none, latest, all
}

/// The part of the public chat that a server for Wired 1.2 has stored. This loads it into the chat, keeps it true, and
/// remembers how far the user has read.
///
/// Everything from `start` on is known and up to date. What is above it in the chat, from before the connection was lost
/// for example, stays on the screen until the user goes there, and is then compared with the server.
@MainActor
final class ChatArchive {
	/// Something that has happened to an entry.
	private enum Change {
		case changed(StoredEntry)
		case removed
	}

	private struct Author: Hashable {
		var nick: String
		var login: String
		var isMember: Bool?
	}

	/// The most entries of an answer.
	private static let pageLength = 200
	/// If more is unread, the user begins with the last ones of it.
	private static let maximumOpeningCount = 1000
	/// How long the client waits before it tells the server what was read, and after a refusal without a time.
	private static let markerDelay = Duration.seconds(3)
	private static let retryDelay: UInt32 = 10
	/// How long the client waits after a failure before it tries again.
	private static let pause = Duration.seconds(30)
	private static let maximumAuthors = 1000
	private static let maximumChanges = 1000
	private static let maximumChangedBytes = 10_000_000

	private unowned let session: Session
	private let chat: Chat

	/// Whether the server stores the chat now, and sends what it has stored.
	private(set) var isAvailable = false
	/// Identifies the data that the numbers belong to.
	private var store: String?
	/// Whose marker this is.
	private var login: String?
	/// For how long the server stores the chat, as the user was told.
	private var announcedDuration = 0

	/// The number from which on everything is known, or `nil` before the first answer. It is 0 if there is nothing older.
	private var start: EntryID? {
		didSet { updateCompleteStart() }
	}
	/// The oldest number that the server has listed, if there was nothing older.
	private var oldest: EntryID?
	/// The newest entry of others.
	private var newest: EntryID = 0
	/// The newest entry that has come as a message.
	private var lastArrival: EntryID = 0
	/// The entries up to this number were removed by the user.
	private var cleared: EntryID = 0
	/// The newest entry from before the connection.
	private var lastKnown: EntryID?
	/// Whether what is not confirmed by the server has to go, and not only what it has within its answers.
	private var isOutdated = false

	/// The numbers that have come since the last request, whose answer may lack them.
	private var arrivals: Set<EntryID> = []
	/// The changes since the last request, whose answer may show the state before them.
	private var changes: [EntryID: Change] = [:]
	/// The reactions since the last request.
	private var reactionChanges: [ReactionChange] = []
	private var changedByteCount = 0
	/// What the user could read before the rights have changed, or `nil` if they are not known yet.
	private var access: HistoryAccess?

	/// Whether the answer to the last request can't be used any more.
	private var isAnswerObsolete = false
	/// Whether the user has removed all lines since the last request.
	private var isAnswerCleared = false

	/// Whether the place where the user has stopped reading is not found yet.
	private var isOpening = false
	private var openingCount = 0
	/// A line that the user wants to see.
	private var wanted: EntryID? {
		didSet { chat.isSearchingLine = wanted != nil }
	}
	/// Whether the user was told that something could not be loaded.
	private var hasFailed = false
	private var pauseEnd: ContinuousClock.Instant?

	/// The last entry that was read, if it is known.
	private var marker: EntryID?
	private var sentMarker: EntryID = 0
	/// Whether the server remembers the marker, as it does for members.
	private var hasServerMarker = false

	private var work: Task<Void, Never>?
	/// How long the client waits when an answer is obsolete again.
	var obsoleteDelay = Duration.seconds(1)
	private var markerWork: Task<Void, Never>?
	/// Authors who are not online, so that lines of the same one belong together.
	private var authors: [Author: Person] = [:]

	init(session: Session, chat: Chat) {
		self.session = session
		self.chat = chat
	}

	// MARK: - Connection

	func connectionBegan() {
		connectionEnded()

		guard let agreement = session.agreement, agreement.capabilities.contains(.entries) else { return }

		if let store, store != agreement.parameters.store {
			chat.removeAllStoredLines()
			(cleared, marker) = (0, nil)
		}

		// Another user has read something else.
		if login != session.credentials.login {
			marker = nil
		}

		store = agreement.parameters.store
		login = session.credentials.login
		isAnswerCleared = false
		sentMarker = 0
		lastKnown = chat.transcript.lastNumber
		(newest, lastArrival, start, oldest) = (0, 0, nil, nil)
		(isOpening, openingCount) = (true, 0)
		(hasFailed, pauseEnd, hasServerMarker, access) = (false, nil, false, nil)
		chat.disownLines()
		parametersChanged()
	}

	/// The server stores the chat for another time, or not any more.
	func parametersChanged() {
		guard let agreement = session.agreement, agreement.capabilities.contains(.entries) else { return }

		guard agreement.parameters.store == store else {
			// The markers of the old data mean nothing now.
			marker = nil

			// The rights stay the same, so the server doesn't tell them again.
			let access = access

			connectionBegan()
			self.access = access

			return
		}

		let duration = agreement.parameters.historyDuration

		isAvailable = duration > 0

		if duration != announcedDuration {
			announcedDuration = duration

			if isAvailable {
				let time = Duration.seconds(duration).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide))

				chat.note(String(localized: "The server stores this chat for up to \(time)"))
			}
		}

		load(isWanted: false)
	}

	/// The user is not idle any more, and gets what has waited for that.
	func userReturned() {
		load()
	}

	/// The user may be able to read older lines from now on.
	func rightsChanged() {
		let oldAccess = access

		access = session.historyAccess

		guard let oldAccess, session.historyAccess > oldAccess else { return }

		if work != nil {
			// The server may have begun its answer before.
			isAnswerObsolete = true
		} else if let oldest {
			start = oldest
			load(isWanted: false)
		}
	}

	func connectionEnded() {
		sendMarker()
		work?.cancel()
		work = nil
		markerWork?.cancel()
		markerWork = nil
		wanted = nil
		isAvailable = false
	}

	// MARK: - Loading

	/// Loads what is missing where the user is reading. What the user has not asked for waits while the user is idle.
	private func load(isWanted: Bool = true) {
		guard isAvailable, work == nil, isWanted || !session.isIdle, needsMore else { return }

		work = Task {
			var pauses = ObsoleteAnswers(delay: obsoleteDelay)

			while !Task.isCancelled, needsMore {
				do {
					try await loadPage()
					try await pauses.wait(after: isAnswerObsolete)
				} catch let error as ServerError where error.code == .tooManyRequests {
					try? await Task.sleep(for: .seconds(max(error.retryDelay ?? Self.retryDelay, 1)))
				} catch {
					// The end of the connection is no failure of its own.
					if !Task.isCancelled, let error = error as? ServerError {
						pauseEnd = .now + Self.pause
						isOpening = false

						if !hasFailed {
							hasFailed = true
							chat.note(String(localized: "The older lines could not be loaded. \(error.fullDescription)"))
						}
					}

					break
				}
			}

			if !Task.isCancelled {
				work = nil
				wanted = nil
			}
		}
	}

	/// Loads what is needed to show an older line.
	func find(_ number: EntryID) {
		pauseEnd = nil

		guard isAvailable, needsMore(for: number) else { return NSSound.beep() }

		wanted = number
		load()
	}

	private func needsMore(for number: EntryID) -> Bool {
		start.map { max(number, cleared) < $0 } != false && !chat.transcript.isFull
	}

	private func updateCompleteStart() {
		chat.setCompleteStart(start.map { $0 <= cleared ? 0 : $0 } ?? .max)
	}

	private var needsMore: Bool {
		guard pauseEnd.map({ $0 < .now }) ?? true else { return false }
		guard let start else { return true }
		guard start > cleared else { return false }

		return isOpening || isNear(start) || wanted.map(needsMore) == true
	}

	/// Whether the user is reading close to this entry or above it.
	private func isNear(_ number: EntryID) -> Bool {
		let transcript = chat.transcript

		// There is no room for older lines, but those that are there have to be true.
		guard !transcript.isFull || transcript.firstNumber.map({ $0 < number }) == true else { return false }

		let entry = transcript.entries.first { $0.number.map { $0 >= number } == true }

		return chat.transcriptController.isReading(near: entry?.id)
	}

	private func loadPage() async throws {
		let end = start ?? .max
		var page: [StoredEntry] = []
		var hasMore = false
		var commands = [Command.entries(.chat(Chat.publicID), before: start, limit: Self.pageLength)]

		if start == nil {
			sendMarker()

			// Guests have no markers.
			if !session.credentials.isGuest {
				commands.insert(.markers, at: 0)
			}
		}

		(arrivals, changes, reactionChanges, changedByteCount) = ([], [:], [], 0)
		isAnswerObsolete = false

		try await session.perform(commands) { message in
			switch message {
			case .entry(let entry) where entry.place == .chat(Chat.publicID) && entry.kind != .post && page.count < Self.pageLength:
				if entry.id < end, entry.id > page.last?.id ?? 0 {
					page.append(entry)
				}
			case .commandEnded(_, _, hasMore: true, _, _, _, _): hasMore = true
			default: break
			}
		}
		try Task.checkCancellation()

		if isAnswerCleared {
			cleared = max(cleared, page.last { !arrivals.contains($0.id) }?.id ?? 0)
			isAnswerCleared = false
		}

		if isAnswerObsolete {
			start = nil
		} else {
			take(page, before: end, hasMore: hasMore)
		}
	}

	private func take(_ page: [StoredEntry], before end: EntryID, hasMore: Bool) {
		let first = page.first?.id
		let start = hasMore ? first ?? 0 : 0
		// What is missing in the answer doesn't exist any more. But older lines can also be missing because the user may not
		// read them after another login, and whoever has seen them can keep them.
		let confirmed = isOutdated || session.historyAccess == .all ? start : first ?? end

		if confirmed < end {
			chat.updateStoredLines(confirmed..<end, with: page.compactMap(current).compactMap(item), keeping: arrivals)
		}

		self.start = start
		oldest = start == 0 ? first ?? end : nil
		newest = max(newest, page.last { !isOwn($0) }?.id ?? 0)
		openingCount += page.count

		if start == 0 {
			isOutdated = false
		}

		if let lastKnown, start <= lastKnown {
			self.lastKnown = nil

			if first.map({ $0 > lastKnown }) ?? (end > lastKnown), session.historyAccess != .all {
				chat.noteGap(String(localized: "Some lines may be missing here"), after: lastKnown)
			}
		}

		if isOpening {
			open()
		}

		if let wanted, chat.transcript.contains(wanted) {
			self.wanted = nil
			chat.showStoredLine(wanted)
		} else if let wanted, !needsMore(for: wanted) {
			self.wanted = nil
			NSSound.beep()
		}
	}

	/// The entry with what has happened to it while it was on its way, or `nil` if it is gone.
	private func current(_ entry: StoredEntry) -> StoredEntry? {
		var entry = entry

		switch changes[entry.id] {
		case .changed(var newEntry):
			newEntry.reactions = newEntry.isDeleted ? [] : entry.reactions
			entry = newEntry
		case .removed: return nil
		case nil: break
		}

		for change in reactionChanges where change.entryID == entry.id {
			entry.reactions.apply(change, isOwn: isOwn(change))
		}

		return entry
	}

	private func isOwn(_ change: ReactionChange) -> Bool {
		session.isOwnAccount(change.login, isMember: true)
	}

	/// Whether all that the user has not removed after this number is there.
	private func isKnown(after number: EntryID) -> Bool {
		start.map { $0 <= max(number, cleared) } == true
	}

	/// Shows the first line that is unread, as soon as it is known.
	private func open() {
		if !hasServerMarker, marker == nil {
			marker = session.settings.readMarkers[session.address.key].flatMap { $0.store == store ? $0.entryID : nil }
		}

		let isComplete = isKnown(after: marker ?? .max)

		guard isComplete || openingCount >= Self.maximumOpeningCount else { return }

		isOpening = false

		if let marker {
			chat.showUnreadLines(after: marker, isComplete: isComplete)
		}

		noteReading()
		saveMarkerLater()
	}

	// MARK: - Entries

	/// Whether this is something new. The server can also have listed it before.
	func receive(_ number: EntryID, isOwn: Bool) -> Bool {
		guard number > lastArrival else { return false }

		lastArrival = number

		if work != nil {
			arrivals.insert(number)
			checkSize()
		}

		if !isOwn {
			newest = max(newest, number)
		}

		return true
	}

	func receive(_ topic: Topic) {
		// Those who join get the last topic, which is not new.
		guard let number = topic.entryID, !chat.isLoading else { return }

		let isOwn = session.isOwnAccount(topic.login, isMember: topic.isMember)

		guard receive(number, isOwn: isOwn) else { return }

		chat.addStoredLine(Transcript.Item(content: .event(Self.note(about: topic.text, by: topic.nick)), date: topic.date ?? .now, number: number,
			isOwn: isOwn))
	}

	func receive(_ message: ServerMessage) {
		switch message {
		case .entryChanged(let entry):
			var entry = entry

			keep(.changed(entry), of: entry.id)
			entry.reactions = entry.isDeleted ? [] : chat.reactions(to: entry.id)
			item(entry).map(chat.changeStoredLine)
		case .reactionChanged(let change):
			if work != nil {
				reactionChanges.append(change)
				changedByteCount += change.nick.utf8.count
				checkSize()
			}

			chat.changeReactions(change, isOwn: isOwn(change))
		case .entryRemoved(_, let number, _):
			keep(.removed, of: number)
			chat.removeStoredLine(number)

		case .entriesOutdated:
			isAnswerObsolete = true
			isOutdated = true
			(start, oldest) = (nil, nil)
			load(isWanted: false)

		case .readMarker(_, let number, let unreadCount):
			hasServerMarker = true

			// This client may have read more, and not told it yet.
			guard isOpening || number >= marker ?? 0 else { return }

			marker = max(marker ?? 0, number)
			sentMarker = number

			if isOpening {
				chat.setUnreadCount(unreadCount)
			} else {
				chat.forgetUnreadLines(upTo: number, count: isKnown(after: number) ? nil : unreadCount)
			}

		default: break
		}
	}

	/// Remembers a change for the answer that is on its way. The last one counts.
	private func keep(_ change: Change, of number: EntryID) {
		guard work != nil else { return }

		changes[number] = change

		if case .changed(let entry) = change {
			changedByteCount += entry.byteCount
		}

		checkSize()
	}

	/// It is easier to ask again if too much happens meanwhile.
	private func checkSize() {
		if max(arrivals.count, changes.count, reactionChanges.count) > Self.maximumChanges || changedByteCount > Self.maximumChangedBytes {
			(arrivals, changes, reactionChanges, changedByteCount) = ([], [:], [], 0)
			isAnswerObsolete = true
		}
	}

	/// How the chat shows an entry, or `nil` if it doesn't.
	private func item(_ entry: StoredEntry) -> Transcript.Item? {
		guard entry.id > cleared, !session.settings.ignores(nick: entry.nick, login: entry.login) else { return nil }

		var item = Transcript.Item(content: .event(""), date: entry.date, number: entry.id)

		guard !entry.isDeleted else {
			item.content = .event(FormattedText(String(localized: "This line was deleted")))
			item.isPlaceholder = true

			return item
		}

		switch entry.kind {
		case .said: item.content = .said(entry.text, by: entry.nick)
		case .action: item.content = .action(entry.text, by: entry.nick)
		case .topic: item.content = .event(Self.note(about: entry.text, by: entry.nick))
		case .post: return nil
		}

		item.person = entry.kind == .topic ? nil : author(of: entry)
		item.isOwn = isOwn(entry)
		item.isEdited = entry.isEdited
		item.pictures = entry.pictures
		session.pictures.received(entry.pictures)
		item.answeredNumber = entry.answeredEntry
		item.reactions = entry.reactions

		return item
	}

	private static func note(about topic: FormattedText, by nick: String) -> FormattedText {
		topic.isEmpty ? FormattedText(String(localized: "\(nick) has removed the topic")) :
			FormattedText(sentence: String(localized: "\("\u{1}") has set the topic “\("\u{2}")”"), FormattedText(nick), topic)
	}

	private func isOwn(_ entry: StoredEntry) -> Bool {
		session.isOwnAccount(entry.login, isMember: entry.isMember)
	}

	private func author(of entry: StoredEntry) -> Person {
		if entry.isMember == true, let person = chat.people.last(where: { $0.isMember == true && ($0.nick, $0.login) == (entry.nick, entry.login) }) {
			return person
		}

		let author = Author(nick: entry.nick, login: entry.login, isMember: entry.isMember)

		if let person = authors[author] { return person }

		if authors.count >= Self.maximumAuthors {
			authors = [:]
		}

		let person = Person(nick: entry.nick, login: entry.login, isMember: entry.isMember)

		authors[author] = person

		return person
	}

	// MARK: - Reading

	/// The user has removed all lines, so they must not come back.
	func clear() {
		cleared = max(newest, lastArrival, chat.transcript.lastNumber ?? 0)
		arrivals = []

		// The first answer has lines from before that nobody knows yet.
		if start == nil {
			isAnswerCleared = true
		}

		updateCompleteStart()
	}

	/// The user sees another part of the chat, or something new.
	func viewChanged() {
		load()
		noteReading()
	}

	private func noteReading() {
		guard isAvailable, start != nil, !isOpening, chat.isShown,
			let number = chat.transcriptController.isAtEnd ? newest : chat.lastVisibleNumber, number > marker ?? 0 else { return }

		marker = number
		saveMarkerLater()
	}

	private func saveMarkerLater() {
		guard markerWork == nil, hasNewMarker else { return }

		markerWork = Task {
			var delay = Self.markerDelay

			while hasNewMarker, (try? await Task.sleep(for: delay)) != nil {
				delay = await saveMarker()
			}

			if !Task.isCancelled {
				markerWork = nil
			}
		}
	}

	private var hasNewMarker: Bool {
		isAvailable && marker ?? 0 > sentMarker
	}

	/// Remembers how far the user has read, also for the next time. Returns how long to wait before the next one.
	private func saveMarker() async -> Duration {
		guard let marker = takeMarker() else { return Self.markerDelay }

		do {
			try await session.perform([.seen(.chat(Chat.publicID), marker)])
		} catch let error as ServerError where error.code == .tooManyRequests {
			if !Task.isCancelled, sentMarker == marker {
				sentMarker = 0
			}

			return .seconds(max(error.retryDelay ?? Self.retryDelay, 1))
		} catch {
			// The next one counts for this one, too.
		}

		return Self.markerDelay
	}

	/// Does the same without waiting for the answer.
	private func sendMarker() {
		if !isOpening, let marker = takeMarker() {
			session.sendReadMarker(marker)
		}
	}

	/// The marker for the server, if there is a new one. Those of guests are saved here.
	private func takeMarker() -> EntryID? {
		guard hasNewMarker, let marker, let store else { return nil }

		sentMarker = marker

		guard !hasServerMarker else { return marker }

		session.settings.readMarkers[session.address.key] = ReadMarker(store: store, entryID: marker)

		return nil
	}
}
