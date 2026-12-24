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
		let text: String
		let isOwn: Bool
	}

	let kind: Kind
	fileprivate(set) var person: Person
	fileprivate(set) var messages: [Message] = []
	fileprivate(set) var unreadCount = 0

	/// What is typed but not sent.
	var draft = ""

	fileprivate init(kind: Kind, person: Person) {
		self.kind = kind
		self.person = person
	}
}

/// The messages of a server since the start of the application, the latest conversation first.
@MainActor @Observable
final class Messages {
	private(set) var conversations: [Conversation] = []

	/// The conversation that is shown when the messages are.
	var selection: Conversation.ID? {
		didSet { markAsRead() }
	}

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

		return conversation
	}

	func add(_ text: String, to conversation: Conversation, isOwn: Bool) {
		conversation.messages.append(Conversation.Message(id: conversation.messages.count, date: .now, text: text, isOwn: isOwn))

		if !isOwn, !(isShown && selection == conversation.id) {
			conversation.unreadCount += 1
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
		if isShown, let conversation = selectedConversation, conversation.unreadCount > 0 {
			conversation.unreadCount = 0
		}
	}
}
