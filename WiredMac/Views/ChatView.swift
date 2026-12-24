import SwiftUI

/// The public chat or a private one, with its users.
struct ChatView: View {
	let model: AppModel
	let session: Session
	@Bindable var chat: Chat

	@State private var transcript = TranscriptController()

	var body: some View {
		HStack(spacing: 0) {
			VStack(spacing: 0) {
				TranscriptView(transcript: chat.transcript, appearance: model.settings.chatAppearance, controller: transcript)
				Divider()
				InputField(text: $chat.draft, prompt: prompt, characterLimit: ChatInput.characterLimit, onKey: receive)
					.disabled(chat.hasEnded)
			}

			Divider()

			Group {
				if chat.isPublic, let person = session.inspectedPerson {
					UserInfoView(model: model, session: session, person: person)
						.frame(width: 290)
				} else {
					PeopleView(model: model, session: session, chat: chat)
						.frame(width: 230)
				}
			}
			.background(Color(nsColor: .textBackgroundColor))
		}
		.focusedSceneValue(\.transcript, transcript)
		.navigationTitle(chat.isPublic ? "Chat" : "Private Chat")
		.navigationSubtitle(subtitle)
		.toolbar {
			if chat.isPublic {
				publicActions
			} else {
				privateActions
			}
		}
	}

	private var subtitle: String {
		let topic = chat.topic.flatMap { $0.text.isEmpty ? nil : $0 }

		if chat.isPublic {
			return topic.map { String(localized: "\($0.text) · set by \($0.nick)") } ?? ""
		} else {
			return String(localized: "With \(chat.names(in: session)) · \(topic?.text ?? String(localized: "no topic"))")
		}
	}

	private var prompt: String {
		if chat.hasEnded {
			String(localized: "The private chat has ended")
		} else if !session.isConnected {
			String(localized: "Not connected")
		} else if chat.isPublic {
			String(localized: "Message to everyone")
		} else {
			String(localized: "Message to \(chat.names(in: session))")
		}
	}

	// MARK: - Actions

	@ToolbarContentBuilder
	private var publicActions: some ToolbarContent {
		let person = chat.selectedPerson

		ToolbarItemGroup {
			Button("Send Message", systemImage: "envelope") {
				if let person {
					session.showConversation(with: person)
				}
			}
			.help("Send a private message to the selected user")
			.disabled(person == nil)

			Button("Get Info", systemImage: "info.circle") { session.inspect(person) }
				.help("Show the details of the selected user")
				.disabled(person == nil || !session.canInspect)

			Menu("More", systemImage: "ellipsis") {
				if let person {
					Section(person.nick) {
						PersonActions(model: model, session: session, person: person)
					}
				}

				Button("Topic…") { model.sheet = .topic(session, chat) }
				Button("Server Info") { model.sheet = .serverInfo(session) }
				Button("Save Chat…") { chat.save(named: session.name) }
			}
			.menuIndicator(.hidden)
		}
	}

	@ToolbarContentBuilder
	private var privateActions: some ToolbarContent {
		ToolbarItemGroup {
			Menu("Invite", systemImage: "plus") {
				ForEach(session.publicChat.people.filter { !chat.contains($0) }) { person in
					Button(person.nick) { session.invite(person, to: chat) }
				}
			}
			.labelStyle(.titleAndIcon)
			.disabled(chat.hasEnded || !session.isConnected)

			Menu("More", systemImage: "ellipsis") {
				Button("Topic…") { model.sheet = .topic(session, chat) }
				Button("Save Chat…") { chat.save(named: session.name) }
			}
			.menuIndicator(.hidden)

			Button(chat.hasEnded ? "Close" : "Leave") { model.leave(chat, of: session) }
		}
	}

	private func receive(_ key: InputField.Key) -> Bool {
		switch key {
		case .send:
			session.submit(chat.draft, in: chat)

		case .sendAction:
			if !chat.draft.isEmpty {
				session.submit("/me \(chat.draft)", in: chat)
			}

		case .complete:
			guard let completion = ChatInput.completion(of: chat.draft, nicks: chat.people.map(\.nick)) else { return false }

			chat.draft = completion

		case .previous:
			guard let text = chat.history.previous(current: chat.draft) else { return false }

			chat.draft = text

		case .next:
			guard let text = chat.history.next() else { return false }

			chat.draft = text

		case .scroll(let action):
			transcript.perform(action)
		}

		return true
	}
}

extension Chat {
	/// Saves the text to a file that the user chooses.
	func save(named name: String) {
		let panel = NSSavePanel()

		panel.title = String(localized: "Save Chat")
		panel.allowedContentTypes = [.plainText]
		panel.nameFieldStringValue = name

		guard panel.runModal() == .OK, let url = panel.url else { return }

		do {
			try Data(transcript.plainText.utf8).write(to: url, options: .atomic)
		} catch {
			NSAlert(error: error).runModal()
		}
	}
}

extension FocusedValues {
	@Entry var transcript: TranscriptController?
}
