import Foundation
import Observation

/// Private messages with a user, or what the user has broadcast.
@MainActor @Observable
final class Conversation: Identifiable {
	enum Kind {
		case messages, broadcasts
	}

	struct Message: Identifiable {
		let id: Int
		let date: Date
		let text: FormattedText
		let pictures: [Picture]
		let isOwn: Bool
		/// Whether this calls the user as one of those who run the server.
		let isPage: Bool
		/// The number under which the server has stored it for all who run it.
		fileprivate(set) var pageID: EntryID?
		/// Whether there was a longer pause before it, so that the time is shown again.
		let isAfterPause: Bool
		/// Whether it belongs to the message before, because the same user went on writing.
		let isContinuation: Bool
	}

	/// When there is more, the oldest messages are dropped.
	private static let maximumMessages = 1000
	private static let maximumCharacters = 1_000_000
	private static let pause: TimeInterval = 5 * 60

	let kind: Kind
	fileprivate(set) var person: Person
	fileprivate(set) var messages: [Message] = []
	fileprivate(set) var unreadCount = 0

	/// What is typed but not sent.
	var draft = FormattedText()
	let pictures = PictureDraft()

	@ObservationIgnored private var characterCount = 0

	fileprivate init(kind: Kind, person: Person) {
		self.kind = kind
		self.person = person
	}

	fileprivate func removeOwnMessage(_ text: FormattedText) {
		if let index = messages.lastIndex(where: { $0.isOwn && $0.text == text }) {
			characterCount -= messages.remove(at: index).text.fallback.utf16.count
		}
	}

	fileprivate func forgetPageIDs() {
		for index in messages.indices where messages[index].pageID != nil {
			messages[index].pageID = nil
		}
	}

	fileprivate func add(_ text: FormattedText, isOwn: Bool, date: Date, isPage: Bool, pageID: EntryID?, pictures: [Picture]) {
		let last = messages.last
		let isAfterPause = last.map { date.timeIntervalSince($0.date) > Self.pause } ?? true

		messages.append(Message(id: last.map { $0.id + 1 } ?? 0, date: date, text: text, pictures: pictures, isOwn: isOwn, isPage: isPage, pageID: pageID,
			isAfterPause: isAfterPause, isContinuation: !isAfterPause && last?.isOwn == isOwn && !isPage))
		characterCount += text.fallback.utf16.count

		while messages.count > Self.maximumMessages || characterCount > Self.maximumCharacters, messages.count > 1 {
			characterCount -= messages.removeFirst().text.fallback.utf16.count
		}
	}
}

/// The messages of a server since the start of the application, the latest conversation first.
@MainActor @Observable
final class Messages {
	private static let maximumConversations = 200

	private(set) var conversations: [Conversation] = []

	/// The conversation that is shown when the messages are.
	var selection: Conversation.ID? {
		didSet { markAsRead() }
	}

	@ObservationIgnored var announcer = Announcer()
	/// Told that the user sees a conversation.
	@ObservationIgnored var didShow: (Conversation) -> Void = { _ in }

	/// Whether the user sees the messages.
	@ObservationIgnored var isShown = false {
		didSet { markAsRead() }
	}

	var selectedConversation: Conversation? {
		conversations.first { $0.id == selection }
	}

	var unreadCount: Int {
		conversations.reduce(0) { $0 + $1.unreadCount }
	}

	/// Finds or begins a conversation. If the user has connected again, `isOnline` tells which connections are over.
	func conversation(with person: Person, kind: Conversation.Kind, isOnline: (Person) -> Bool) -> Conversation {
		let known = conversations.first { conversation in
			conversation.kind == kind && (conversation.person === person ||
				conversation.person.resembles(person) && !isOnline(conversation.person))
		}

		if let known {
			known.person = person

			return known
		}

		let conversation = Conversation(kind: kind, person: person)

		conversations.insert(conversation, at: 0)

		if conversations.count > Self.maximumConversations,
			let index = conversations.lastIndex(where: { $0.id != selection && $0.draft.isEmpty && $0.pictures.isEmpty }) {
			conversations.remove(at: index)
		}

		return conversation
	}

	/// A message was not sent. It goes back to where it was typed.
	func takeBack(_ text: FormattedText, from conversation: Conversation) {
		conversation.removeOwnMessage(text)
		conversation.draft.restore(text)
	}

	/// The server has other pages now.
	func forgetPageIDs() {
		conversations.forEach { $0.forgetPageIDs() }
	}

	/// A page with a number is not counted here, but with the other pages.
	func add(_ text: FormattedText, to conversation: Conversation, isOwn: Bool, date: Date = .now, isPage: Bool = false, pageID: EntryID? = nil, pictures: [Picture] = []) {
		conversation.add(text, isOwn: isOwn, date: date, isPage: isPage, pageID: pageID, pictures: pictures)

		if !isOwn {
			if isShown, selection == conversation.id {
				announcer.add(isPage ? String(localized: "Page from \(conversation.person.nick): \(text.string)") : "\(conversation.person.nick): \(Transcript.Item.text(text.string, with: pictures))")
				didShow(conversation)
			} else if pageID == nil {
				conversation.unreadCount += 1
			}
		}

		if let index = conversations.firstIndex(where: { $0 === conversation }), index > 0 {
			conversations.insert(conversations.remove(at: index), at: 0)
		}
	}

	func clear() {
		conversations = []
		selection = nil
	}

	private func markAsRead() {
		guard isShown, let conversation = selectedConversation else { return }

		if conversation.unreadCount > 0 {
			conversation.unreadCount = 0
		}

		didShow(conversation)
	}
}
