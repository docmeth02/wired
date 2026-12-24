import SwiftUI

/// The conversations with other users of a server, and one of them.
struct MessagesView: View {
	let model: AppModel
	let session: Session
	@Bindable var messages: Messages

	var body: some View {
		HStack(spacing: 0) {
			List(messages.conversations, selection: $messages.selection) { conversation in
				ConversationRow(conversation: conversation)
					.listRowSeparator(.hidden)
			}
			.listStyle(.inset)
			.accessibilityLabel("Conversations")
			.frame(width: 290)

			Divider()

			if let conversation = messages.selectedConversation {
				ConversationView(session: session, conversation: conversation)
					.id(conversation.id)
			} else {
				Text(messages.conversations.isEmpty ? "No messages" : "Choose a conversation")
					.foregroundStyle(.secondary)
					.frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationTitle("Messages")
		.navigationSubtitle(subtitle)
		.toolbar {
			ToolbarItemGroup {
				Menu("More", systemImage: "ellipsis") {
					Button("Clear Messages…") { model.question = .clearMessages(session) }
						.disabled(messages.conversations.isEmpty)
				}
				.menuIndicator(.hidden)

				if session.privileges.broadcast {
					Button("Broadcast…") { model.sheet = .broadcast(session) }
						.disabled(!session.isConnected)
				}

				Menu("New Message", systemImage: "square.and.pencil") {
					ForEach(session.publicChat.people) { person in
						Button(person.nick) { session.showConversation(with: person) }
					}
				}
				.labelStyle(.titleAndIcon)
				.disabled(!session.isConnected)
			}
		}
	}

	private var subtitle: String {
		let broadcasts = messages.conversations.filter { $0.kind == .broadcasts }.count
		let conversations = AttributedString(localized: "^[\(messages.conversations.count - broadcasts) conversation](inflect: true)")

		guard broadcasts > 0 else { return String(conversations.characters) }

		return String((conversations + ", " + AttributedString(localized: "^[\(broadcasts) broadcast](inflect: true)")).characters)
	}
}

private struct ConversationRow: View {
	let conversation: Conversation

	var body: some View {
		HStack(spacing: 10) {
			AvatarView(nick: conversation.person.nick, icon: conversation.person.icon, size: 32)

			VStack(alignment: .leading, spacing: 1) {
				Text(conversation.person.nick)
					.fontWeight(.semibold)

				Group {
					if conversation.kind == .broadcasts {
						Text("Broadcast to everyone")
					} else {
						Text(conversation.messages.last?.text ?? "")
					}
				}
				.font(.callout)
				.foregroundStyle(.secondary)
			}
			.lineLimit(1)

			Spacer(minLength: 0)

			if conversation.unreadCount > 0 {
				Text("\(conversation.unreadCount) new")
					.font(.callout.weight(.semibold))
					.foregroundStyle(.tint)
			}
		}
		.padding(.vertical, 5)
		.accessibilityElement(children: .combine)
	}
}

private struct ConversationView: View {
	/// The time is shown again after a longer pause.
	private static let pause: TimeInterval = 5 * 60

	let session: Session
	@Bindable var conversation: Conversation

	var body: some View {
		VStack(spacing: 0) {
			GeometryReader { geometry in
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 10) {
						ForEach(conversation.messages) { message in
							if isAfterPause(message) {
								Text(message.date.relativeDescription)
									.font(.callout)
									.foregroundStyle(.secondary)
									.frame(maxWidth: .infinity)
							}

							MessageBubble(message: message, nick: conversation.person.nick)
						}

						Text("Messages are not kept after you quit.")
							.font(.callout)
							.foregroundStyle(.secondary)
					}
					.padding(20)
					.frame(minHeight: geometry.size.height, alignment: .bottom)
				}
				.defaultScrollAnchor(.bottom)
			}

			Divider()

			InputField(text: $conversation.draft, prompt: prompt) { key in
				guard case .send = key else { return false }

				session.reply(conversation.draft, to: conversation)

				return true
			}
		}
	}

	private var prompt: String {
		session.isConnected ? String(localized: "Reply to \(conversation.person.nick)") : String(localized: "Not connected")
	}

	private func isAfterPause(_ message: Conversation.Message) -> Bool {
		message.id == 0 || message.date.timeIntervalSince(conversation.messages[message.id - 1].date) > Self.pause
	}
}

private struct MessageBubble: View {
	let message: Conversation.Message
	let nick: String

	var body: some View {
		LinkedText(text: message.text)
			.font(.system(size: 14))
			.padding(.horizontal, 13)
			.padding(.vertical, 9)
			.background(message.isOwn ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 14))
			.padding(message.isOwn ? .leading : .trailing, 80)
			.frame(maxWidth: .infinity, alignment: message.isOwn ? .trailing : .leading)
			.accessibilityElement(children: .combine)
			.accessibilityLabel(message.isOwn ? "You: \(message.text)" : "\(nick): \(message.text)")
	}
}
