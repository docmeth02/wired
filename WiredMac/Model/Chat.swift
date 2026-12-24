import Foundation
import Observation

/// The public chat or a private one.
@MainActor @Observable
final class Chat: Identifiable {
	static let publicID: ChatID = 1

	private struct Line {
		var userID: UserID
		var text: String
		var isAction: Bool
	}

	private static let waitingLines = 1000

	let chatID: ChatID
	private(set) var transcript = Transcript()
	/// The users in the order in which they came.
	private(set) var people: [Person] = []
	private(set) var topic: Topic?
	private(set) var unreadCount = 0
	/// Whether nothing more can be said, because this private chat is over.
	private(set) var hasEnded = false
	/// The names in the title of a private chat that has ended.
	private var formerNames: String?

	/// What is typed but not sent.
	var draft = ""
	@ObservationIgnored var history = InputHistory()

	/// The user who is selected in the list.
	var selection: UserID?

	/// Whether the user sees this chat.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, unreadCount > 0 {
				unreadCount = 0
			}
		}
	}

	/// What was said before the list of users is complete.
	@ObservationIgnored private var waiting: [Line]? = []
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

	/// Whether the list of users has not come yet.
	var isLoading: Bool {
		waiting != nil
	}

	// MARK: - Users

	/// Forgets the users until there is a new list. The last topic can still be read.
	func removePeople() {
		people = []
		waiting = []
	}

	/// Adds a user from the list or one who has joined.
	func add(_ person: Person) {
		guard !people.contains(where: { $0.id == person.id }) else { return }

		people.append(person)

		if !isLoading {
			note(String(localized: "\(person.nick) has joined"))
		}
	}

	func finishLoading() {
		let lines = waiting ?? []

		waiting = nil

		for line in lines {
			receive(line)
		}
	}

	/// Removes a user, with a note about it if there is no better one.
	func remove(_ id: UserID, note text: String? = nil) {
		guard let index = people.firstIndex(where: { $0.id == id }) else { return }

		let person = people.remove(at: index)

		if !isLoading {
			note(text ?? String(localized: "\(person.nick) has left"))
		}
	}

	func contains(_ person: Person) -> Bool {
		people.contains { $0 === person }
	}

	/// The other users of a private chat.
	func names(in session: Session) -> String {
		if let formerNames { return formerNames }

		let nicks = people.filter { !session.isOwn($0) }.map(\.nick)

		return nicks.isEmpty ? String(localized: "nobody") : nicks.formatted(.list(type: .and))
	}

	// MARK: - Text

	func receive(_ text: String, isAction: Bool, from userID: UserID) {
		receive(Line(userID: userID, text: text, isAction: isAction))
	}

	private func receive(_ line: Line) {
		if let count = waiting?.count {
			if count < Self.waitingLines {
				waiting?.append(line)
			}

			return
		}

		guard let person = people.first(where: { $0.id == line.userID }), !isIgnored(person) else { return }

		transcript.append(line.isAction ? .action(line.text, by: person.nick) : .said(line.text, by: person.nick), icon: person.icon)

		if !isShown {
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
