import Foundation
import Observation

/// The public chat or a private one.
@MainActor @Observable
final class Chat: Identifiable {
	static let publicID: ChatID = 1

	/// What was said by a user, who may not be known yet.
	struct Line {
		var userID: UserID
		var text: String
		var isAction = false
		/// Whether the user of this client has said it.
		var isOwn = false
	}

	/// What was said before the list of users is complete.
	private struct WaitingLines {
		private static let maximumLines = 1000
		private static let maximumCharacters = 200_000

		private(set) var lines: [Line] = []
		private var characterCount = 0

		mutating func append(_ line: Line) {
			characterCount += line.text.utf16.count

			if lines.count < Self.maximumLines, characterCount <= Self.maximumCharacters {
				lines.append(line)
			}
		}
	}

	let chatID: ChatID
	private(set) var transcript = Transcript()
	/// The users in the order in which they came.
	private(set) var people: [Person] = []
	private(set) var topic: Topic?
	private(set) var unreadCount = 0
	/// Whether the list of users has not come yet.
	private(set) var isLoading = true
	/// Whether nothing more can be said, because this private chat is over.
	private(set) var hasEnded = false
	/// The names in the title of a private chat that has ended.
	private var formerNames: String?

	/// What is typed but not sent.
	var draft = "" {
		didSet {
			if draft != oldValue {
				refusal = nil
			}
		}
	}

	/// Why the draft was not sent, until it changes.
	private(set) var refusal: String?

	/// The first line of others after the last one that the user has seen. It stays marked until the user has read the
	/// chat and goes away, or says something.
	private(set) var firstUnreadID: Transcript.Entry.ID?
	/// The lines of others below the visible part, if the user reads older text.
	private(set) var newLineCount = 0

	@ObservationIgnored var history = InputHistory()

	/// The user who is selected in the list.
	var selection: UserID?

	/// The view of the text, which keeps its position and selection while another page is shown.
	@ObservationIgnored private(set) lazy var transcriptController = TranscriptController { [weak self] in
		if let self, newLineCount > 0 {
			newLineCount = 0
		}
	}

	@ObservationIgnored var announcer = Announcer()

	/// Whether the user sees this chat.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, unreadCount > 0 {
				unreadCount = 0
			} else if !isShown, oldValue, transcriptController.isAtEnd {
				firstUnreadID = nil
			}
		}
	}

	/// The users of the list that is not complete yet.
	@ObservationIgnored private var incoming: [Person] = []
	@ObservationIgnored private var waiting = WaitingLines()
	@ObservationIgnored private var userIDs: Set<UserID> = []
	@ObservationIgnored private let isIgnored: (Person) -> Bool

	init(_ chatID: ChatID, isIgnored: @escaping (Person) -> Bool) {
		self.chatID = chatID
		self.isIgnored = isIgnored
	}

	var selectedPerson: Person? {
		people.first { $0.id == selection }
	}

	var isPublic: Bool {
		chatID == Self.publicID
	}

	// MARK: - Users

	/// Forgets the users until there is a new list. The last topic can still be read.
	func removePeople() {
		people = []
		userIDs = []
		incoming = []
		waiting = WaitingLines()
		selection = nil
		isLoading = true
	}

	/// Adds a user from the list or one who has joined. Returns whether the user is new for those who see the list.
	@discardableResult
	func add(_ person: Person) -> Bool {
		guard userIDs.insert(person.id).inserted else { return false }

		if isLoading {
			incoming.append(person)
		} else {
			people.append(person)
		}

		return !isLoading
	}

	func finishLoading() {
		guard isLoading else { return }

		isLoading = false
		people = incoming
		incoming = []

		for line in waiting.lines {
			receive(line)
		}

		waiting = WaitingLines()
	}

	/// Removes a user. Returns whether the user was in the list.
	func remove(_ id: UserID) -> Bool {
		guard userIDs.remove(id) != nil else { return false }

		if isLoading {
			incoming.removeAll { $0.id == id }
		} else if let index = people.firstIndex(where: { $0.id == id }) {
			people.remove(at: index)

			if selection == id {
				selection = nil
			}

			return true
		}

		return false
	}

	func contains(_ person: Person) -> Bool {
		userIDs.contains(person.id)
	}

	/// The other users of a private chat. It is empty if there are none.
	func names(in session: Session) -> String {
		if let formerNames { return formerNames }

		let nicks = people.filter { !session.isOwn($0) }.map(\.nick)

		return nicks.formatted(.list(type: .and))
	}

	// MARK: - Text

	/// Adds what was said. Returns who has said it, if it can be seen at once.
	@discardableResult
	func receive(_ line: Line) -> Person? {
		guard !isLoading else {
			waiting.append(line)

			return nil
		}

		guard userIDs.contains(line.userID), let person = people.first(where: { $0.id == line.userID }), !isIgnored(person) else { return nil }

		transcript.append(line.isAction ? .action(line.text, by: person.nick) : .said(line.text, by: person.nick), person: person)

		if !line.isOwn {
			markAsUnread(transcript.entries.last)

			if isShown {
				announcer.add(transcript.entries.last?.plainText ?? "")
			} else {
				unreadCount += 1
			}
		}

		return person
	}

	private func markAsUnread(_ entry: Transcript.Entry?) {
		let isAtEnd = transcriptController.isAtEnd

		if isShown ? !isAtEnd : unreadCount == 0, newLineCount == 0 {
			firstUnreadID = entry?.id
		}

		if !isAtEnd {
			newLineCount += 1
		}
	}

	/// Takes the draft to send it. Whoever answers has read the chat.
	func send(_ text: String) {
		history.append(text)
		draft = ""
		firstUnreadID = nil
		transcriptController.scrollToEnd()
	}

	/// Leaves a text in the field that can't be sent.
	func refuse(_ text: String, because reason: String) {
		draft = text
		refusal = reason
		announcer.add(reason)
	}

	/// Empties the field. The text can be brought back like one that was sent.
	func clearDraft() {
		history.keep(draft)
		draft = ""
	}

	/// Adds something that happened.
	func note(_ text: String) {
		transcript.append(.event(text))
	}

	/// Adds what a user has done other than speaking.
	func notePresence(_ text: String) {
		transcript.append(.presence(text))
	}

	func setTopic(_ topic: Topic?) {
		self.topic = topic
	}

	func clear() {
		transcript.clear()
		firstUnreadID = nil
	}

	func end(in session: Session) {
		guard !hasEnded else { return }

		formerNames = names(in: session)
		removePeople()
		hasEnded = true
		note(String(localized: "The private chat has ended"))
	}
}
