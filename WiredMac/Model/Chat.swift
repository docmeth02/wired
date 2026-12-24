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
	var draft = ""
	@ObservationIgnored var history = InputHistory()

	/// The user who is selected in the list.
	var selection: UserID?

	/// The view of the text, which keeps its position and selection while another page is shown.
	@ObservationIgnored private(set) lazy var transcriptController = TranscriptController()

	/// Whether the user sees this chat.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, unreadCount > 0 {
				unreadCount = 0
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

	/// Adds a user from the list or one who has joined.
	func add(_ person: Person) {
		guard userIDs.insert(person.id).inserted else { return }

		if isLoading {
			incoming.append(person)
		} else {
			people.append(person)
			note(String(localized: "\(person.nick) has joined"))
		}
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

	/// Removes a user, with a note about it if there is no better one.
	func remove(_ id: UserID, note text: String? = nil) {
		guard userIDs.remove(id) != nil else { return }

		if isLoading {
			incoming.removeAll { $0.id == id }
		} else if let index = people.firstIndex(where: { $0.id == id }) {
			let person = people.remove(at: index)

			if selection == id {
				selection = nil
			}

			note(text ?? String(localized: "\(person.nick) has left"))
		}
	}

	func contains(_ person: Person) -> Bool {
		userIDs.contains(person.id)
	}

	/// The other users of a private chat.
	func names(in session: Session) -> String {
		if let formerNames { return formerNames }

		let nicks = people.filter { !session.isOwn($0) }.map(\.nick)

		return nicks.isEmpty ? String(localized: "nobody") : nicks.formatted(.list(type: .and))
	}

	// MARK: - Text

	func receive(_ line: Line) {
		guard !isLoading else {
			waiting.append(line)

			return
		}

		guard userIDs.contains(line.userID), let person = people.first(where: { $0.id == line.userID }), !isIgnored(person) else { return }

		transcript.append(line.isAction ? .action(line.text, by: person.nick) : .said(line.text, by: person.nick), person: person)

		if !isShown, !line.isOwn {
			unreadCount += 1
		}
	}

	/// Adds something that happened.
	func note(_ text: String) {
		transcript.append(.event(text))
	}

	func setTopic(_ topic: Topic?) {
		self.topic = topic
	}

	func clear() {
		transcript.clear()
	}

	func end(in session: Session) {
		guard !hasEnded else { return }

		formerNames = names(in: session)
		removePeople()
		hasEnded = true
		note(String(localized: "The private chat has ended"))
	}
}
