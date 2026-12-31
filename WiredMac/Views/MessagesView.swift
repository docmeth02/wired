import SwiftUI

/// The conversations with other users of a server, and one of them.
struct MessagesView: View {
	let model: AppModel
	let session: Session
	let messages: Messages

	var body: some View {
		SplitPage(settings: model.settings, pane: .conversations, edge: .leading) {
			if let conversation = messages.selectedConversation {
				ConversationView(session: session, conversation: conversation)
					.id(conversation.id)
			} else if messages.conversations.isEmpty {
				ContentUnavailableView("No Messages", systemImage: "envelope", description: Text("Choose New Message to write to someone on the server."))
			} else {
				ContentUnavailableView("Choose a Conversation", systemImage: "envelope")
			}
		} side: {
			List(messages.conversations, selection: Binding(in: messages, \.selection, none: nil)) { conversation in
				ConversationRow(conversation: conversation, icon: session.icon(of: conversation.person))
					.listRowSeparator(.hidden)
					.typeSelectEquivalent(Text(conversation.person.nick))
			}
			.listStyle(.inset)
			.accessibilityLabel("Conversations")
			.focusedOnOpening(messages.selectedConversation == nil)
		}
		.background(Color(nsColor: .textBackgroundColor))
		.navigationSubtitle(subtitle)
		.toolbar {
			ToolbarItemGroup {
				if session.privileges.broadcast {
					Button("Broadcast…", systemImage: "megaphone") { model.sheet = .broadcast(session) }
						.help("Broadcast to Everyone")
						.disabled(!session.isConnected)
				}

				Menu("New Message", systemImage: "square.and.pencil") {
					ForEach(session.publicChat.people.filter(session.canWrite)) { person in
						Button(person.nick) { session.showConversation(with: person) }
					}
				}
				.labelStyle(.titleAndIcon)
				.disabled(!session.publicChat.people.contains(where: session.canWrite))

				Menu("More", systemImage: "ellipsis") {
					ClearMessagesButton(model: model, session: session)
					PageButton(model: model, session: session)
				}
				.menuIndicator(.hidden)
				.accessibilityLabel("More")
			}
		}
	}

	private var subtitle: String {
		guard !messages.conversations.isEmpty else { return "" }

		let broadcasts = messages.conversations.filter { $0.kind == .broadcasts }.count
		let conversations = String(localized: "\(messages.conversations.count - broadcasts) conversations")

		return broadcasts > 0 ? [conversations, String(localized: "\(broadcasts) broadcasts")].joinedPhrases : conversations
	}
}

struct ClearMessagesButton: View {
	let model: AppModel
	let session: Session?

	var body: some View {
		Button("Clear Messages…") { model.question = session.map(AppModel.Question.clearMessages) }
			.disabled(session?.messages.conversations.isEmpty != false)
	}
}

private struct ConversationRow: View {
	let conversation: Conversation
	let icon: Icon?

	var body: some View {
		HStack(spacing: 10) {
			AvatarView(nick: conversation.person.nick, icon: icon, size: 32)

			VStack(alignment: .leading, spacing: 1) {
				Text(conversation.person.nick)
					.fontWeight(.semibold)

				Group {
					if conversation.kind == .broadcasts {
						Text("Broadcast to everyone")
					} else {
						Text(conversation.messages.last.map { Transcript.Item.text($0.text.string, with: $0.pictures) } ?? "")
					}
				}
				.font(.callout)
				.foregroundStyle(.secondary)
			}
			.lineLimit(1)

			Spacer(minLength: 0)

			if conversation.unreadCount > 0 {
				UnreadBadge(count: conversation.unreadCount)
			}
		}
		.padding(.vertical, 5)
		.accessibilityElement(children: .combine)
	}
}

/// The number of unread messages, with the colors the other way round where the row is selected.
private struct UnreadBadge: View {
	let count: Int

	@Environment(\.backgroundProminence) private var prominence

	var body: some View {
		Text(count, format: .number)
			.font(.callout.weight(.semibold))
			.monospacedDigit()
			.foregroundStyle(prominence == .increased ? Color.accentColor : .white)
			.padding(.horizontal, 7)
			.frame(minWidth: 20, minHeight: 20)
			.background(prominence == .increased ? .white : Color.accentColor, in: .capsule)
			.accessibilityLabel("\(count) unread")
	}
}

private struct ConversationView: View {
	let session: Session
	@Bindable var conversation: Conversation

	var body: some View {
		VStack(spacing: 0) {
			GeometryReader { geometry in
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 0) {
						ForEach(conversation.messages) { message in
							if message.isAfterPause {
								Text(message.date.relativeDescription)
									.font(.callout)
									.foregroundStyle(.secondary)
									.frame(maxWidth: .infinity)
									.padding(.top, message.id == conversation.messages.first?.id ? 0 : 24)
									.padding(.bottom, 2)
							}

							// Messages that belong together are close to each other.
							MessageBubble(session: session, message: message, nick: conversation.person.nick)
								.padding(.top, message.isContinuation ? 3 : 12)
						}

						Text("Messages are not kept after you quit.")
							.font(.callout)
							.foregroundStyle(.secondary)
							.frame(maxWidth: .infinity)
							.padding(.top, 20)
					}
					.padding(20)
					.frame(minHeight: geometry.size.height, alignment: .bottom)
				}
				.defaultScrollAnchor(.bottom)
			}

			Divider()

			PictureComposer(session: session, draft: conversation.pictures, audience: pictureAudience, hasEnded: hasLeft) {
				InputField(text: $conversation.draft, prompt: prompt,
					note: hasLeft && !conversation.draft.isEmpty ? prompt : session.formattingProblem(of: conversation.draft), takesFormatting: session.takesFormatting) { key in
					guard case .send = key else { return false }

					session.reply(conversation.draft, to: conversation)

					return true
				}
				.disabled(hasLeft)
			}
		}
		.takesPictures(session, conversation.pictures, isOff: hasLeft)
	}

	private var pictureAudience: PictureAudience {
		.some(missing: session.recipient(of: conversation).map { $0.isExtended == false ? [$0.nick] : [] } ?? [])
	}

	/// Whether nobody would get a reply. While there is no list of users, that is not known.
	private var hasLeft: Bool {
		session.isConnected && !session.publicChat.isLoading && session.recipient(of: conversation) == nil
	}

	private var prompt: String {
		if !session.isConnected {
			String(localized: "Not connected")
		} else if hasLeft {
			String(localized: "\(conversation.person.nick) has left")
		} else {
			String(localized: "Reply to \(conversation.person.nick)")
		}
	}
}

private struct MessageBubble: View {
	let session: Session
	let message: Conversation.Message
	let nick: String

	var body: some View {
		VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 4) {
			if !message.text.isEmpty || message.isPage {
				bubble
			}

			if !message.pictures.isEmpty {
				// The server keeps private messages nowhere, and their pictures not for long.
				PictureList(session: session, pictures: message.pictures, entry: nil)
					.accessibilityElement(children: .contain)
					.accessibilityLabel(message.isOwn ? "Your pictures" : "Pictures from \(nick)")
			}
		}
		.frame(maxWidth: 560, alignment: message.isOwn ? .trailing : .leading)
		.padding(message.isOwn ? .leading : .trailing, 80)
		.frame(maxWidth: .infinity, alignment: message.isOwn ? .trailing : .leading)
	}

	private var bubble: some View {
		VStack(alignment: .leading, spacing: 3) {
			if message.isPage {
				Label("Page to the sysop", systemImage: "bell")
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			LinkedText(text: message.text, backgroundColor: backgroundColor)
				.chatText()
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 9)
		.background(message.isOwn ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary.opacity(0.7)), in: .rect(cornerRadius: 18))
		.accessibilityElement(children: .combine)
		.accessibilityLabel(message.isOwn ? "You: \(message.text.string)" : message.isPage ? "Page from \(nick): \(message.text.string)" :
			"\(nick): \(message.text.string)")
		.accessibilityActions { LinkActions(text: message.text) }
	}

	/// About what the bubble looks like on the page.
	private var backgroundColor: NSColor {
		let isOwn = message.isOwn

		return NSColor(name: nil) { appearance in
			var color = NSColor.textBackgroundColor

			appearance.performAsCurrentDrawingAppearance {
				color = color.blended(withFraction: isOwn ? 0.2 : 0.1, of: isOwn ? .controlAccentColor : .labelColor) ?? color
			}

			return color
		}
	}
}
