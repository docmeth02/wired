import SwiftUI
import UniformTypeIdentifiers

/// The public chat or a private one, with its users.
struct ChatView: View {
	let model: AppModel
	let session: Session
	@Bindable var chat: Chat

	var body: some View {
		SplitPage(settings: model.settings, pane: .people) {
			VStack(spacing: 0) {
				TranscriptView(transcript: chat.transcript, look: model.settings.chatLook, firstUnreadID: chat.firstUnreadID,
					actions: Self.lineActions(model, session, chat), controller: chat.transcriptController)
					.overlay(alignment: .bottom) { newLinesButton }
				Divider()

				if chat.editing != nil {
					EditingBar(chat: chat)
				}

				InputField(text: $chat.draft, prompt: prompt, note: chat.refusal ?? session.formattingProblem(of: chat.draft),
					takesFormatting: chat.takesFormatting, lineFormats: lineFormats, characterLimit: ChatInput.characterLimit,
					editedID: chat.editing?.number, takesLines: session.takesLinesInChat, onKey: receive)
					.disabled(chat.hasEnded)
			}
		} side: {
			if let person = session.inspectedPerson, chat.contains(person) {
				UserInfoView(model: model, session: session, person: person)
			} else {
				PeopleView(model: model, session: session, chat: chat)
			}
		}
		.focusedSceneValue(\.transcript, chat.transcriptController)
		.navigationSubtitle(subtitle)
		.toolbar {
			if chat.isPublic {
				publicActions
			} else {
				privateActions
			}
		}
	}

	@ViewBuilder
	private var newLinesButton: some View {
		if chat.newLineCount > 0 {
			Button("\(chat.newLineCount) new", systemImage: "arrow.down", action: chat.transcriptController.scrollToEnd)
				.labelStyle(.titleAndIcon)
				.buttonStyle(.borderedProminent)
				.buttonBorderShape(.capsule)
				// The button of an inactive window is translucent.
				.background(Color(nsColor: .textBackgroundColor), in: .capsule)
				.help("Scroll to the end of the chat")
				.padding(.bottom, 10)
		}
	}

	/// If each line becomes a message of its own, every one of them would have the number 1.
	private var lineFormats: Set<LineFormat> {
		Set(LineFormat.allCases).subtracting(session.takesLinesInChat ? [] : [.numbers])
	}

	private var subtitle: String {
		let topic = chat.topic.flatMap { $0.text.isEmpty ? nil : $0 }

		if chat.isPublic {
			return topic.map { String(localized: "\($0.text.string) · set by \($0.nick)") } ?? ""
		} else {
			let names = chat.names(in: session)
			let topic = topic?.text.string ?? String(localized: "no topic")

			return names.isEmpty ? String(localized: "With nobody · \(topic)") : String(localized: "With \(names) · \(topic)")
		}
	}

	private var prompt: String {
		if chat.hasEnded {
			String(localized: "The private chat has ended")
		} else if !session.isConnected {
			String(localized: "Not connected")
		} else if chat.editing != nil {
			String(localized: "New text of your line")
		} else if chat.isPublic {
			String(localized: "Message to everyone")
		} else {
			message(to: chat.names(in: session))
		}
	}

	private func message(to names: String) -> String {
		names.isEmpty ? String(localized: "Message to nobody") : String(localized: "Message to \(names)")
	}

	// MARK: - Actions

	/// What can be done with the selected user.
	@ViewBuilder
	private var personButtons: some View {
		let person = chat.selectedPerson

		Button("Send Message", systemImage: "envelope") {
			if let person {
				session.showConversation(with: person)
			}
		}
		.help("Send a private message to the selected user")
		.disabled(person.map(session.canWrite) != true)

		Button("Get Info", systemImage: "info.circle") { session.inspect(person) }
			.help("Show the details of the selected user")
			.disabled(person == nil || !session.canInspect)
	}

	@ToolbarContentBuilder
	private var publicActions: some ToolbarContent {
		ToolbarItemGroup {
			personButtons

			Menu("More", systemImage: "ellipsis") {
				if let person = chat.selectedPerson {
					Section(person.nick) {
						PersonActions(model: model, session: session, person: person)
					}
				}

				Button("Topic…") { model.sheet = .topic(session, chat) }
				Button("Server Info") { model.sheet = .serverInfo(session) }
				Button("Save Chat…") { chat.save(named: session.name, settings: session.settings) }
			}
			.menuIndicator(.hidden)
			.accessibilityLabel("More")
		}
	}

	@ToolbarContentBuilder
	private var privateActions: some ToolbarContent {
		ToolbarItemGroup {
			personButtons

			InviteMenu(session: session, chat: chat)
				.labelStyle(.titleAndIcon)

			Button(chat.hasEnded ? "Close" : "Leave") { model.leave(chat, of: session) }

			Menu("More", systemImage: "ellipsis") {
				Button("Topic…") { model.sheet = .topic(session, chat) }
				Button("Save Chat…") { chat.save(named: session.name, settings: session.settings) }
			}
			.menuIndicator(.hidden)
			.accessibilityLabel("More")
		}
	}

	/// What the user may do with a line, for its menu. The view of the text belongs to the chat, so it must not hold the chat.
	private static func lineActions(_ model: AppModel, _ session: Session, _ chat: Chat) -> (Transcript.Entry.ID) -> [TranscriptAction] {
		{ [weak model, weak session, weak chat] id in
			guard let model, let session, let chat, session.hasChangeableLines(chat),
				let line = chat.transcript.entries.first(where: { $0.id == id }) else { return [] }

			var actions: [TranscriptAction] = []

			if session.canEdit(line, in: chat) {
				actions.append(TranscriptAction(title: String(localized: "Edit Line")) { chat.edit(line) })
			}

			if session.canDelete(line, in: chat) {
				actions.append(TranscriptAction(title: String(localized: "Delete Line…")) { model.question = .deleteLine(line, session) })
			}

			return actions
		}
	}

	private func receive(_ key: InputField.Key) -> Bool {
		if chat.editing != nil {
			switch key {
			case .send, .sendAction: session.submit(chat.draft, in: chat)
			case .clear: chat.endEditing()
			case .complete, .previous, .next: return false
			case .scroll(let action): chat.transcriptController.perform(action)
			}

			return true
		}

		switch key {
		case .send:
			session.submit(chat.draft, in: chat)

		case .sendAction:
			if !chat.draft.isEmpty {
				session.submit("/me " + chat.draft, in: chat)
			}

		case .clear:
			chat.clearDraft()

		case .complete:
			guard let completion = ChatInput.completion(of: chat.draft.string, nicks: chat.people.map(\.nick)) else { return false }

			chat.draft = FormattedText(completion)

		case .previous:
			return chat.showHistory(isForward: false)

		case .next:
			return chat.showHistory(isForward: true)

		case .scroll(let action):
			chat.transcriptController.perform(action)
		}

		return true
	}
}

/// Says that the field has a line that was already sent.
private struct EditingBar: View {
	let chat: Chat

	var body: some View {
		HStack {
			Label("Editing your line", systemImage: "pencil")
				.foregroundStyle(.secondary)

			Spacer()

			Button("Cancel") { chat.endEditing() }
				.buttonStyle(.link)
				.help("Keep the line as it is")
		}
		.font(.callout)
		.padding(.horizontal, 20)
		.padding(.top, 10)
	}
}

/// The commands for lines of a chat that the server lets users change.
struct LineCommands: View {
	let model: AppModel
	let session: Session
	let chat: Chat

	var body: some View {
		let line = chat.selectedLine

		Section {
			Button("Edit Last Line") { session.lastEditableLine(in: chat).map(chat.edit) }
				.keyboardShortcut("e", modifiers: [.command, .shift])
				.disabled(session.lastEditableLine(in: chat) == nil)
			Button("Edit Selected Line") { line.map(chat.edit) }
				.disabled(line.map { session.canEdit($0, in: chat) } != true)
			Button("Delete Selected Line…") { model.question = line.map { .deleteLine($0, session) } }
				.disabled(line.map { session.canDelete($0, in: chat) } != true)
		}
	}
}

/// Invites users of the public chat to a private one.
struct InviteMenu: View {
	let session: Session
	let chat: Chat

	var body: some View {
		Menu("Invite", systemImage: "plus") {
			ForEach(session.publicChat.people.filter { !chat.contains($0) }) { person in
				Button(person.nick) { session.invite(person, to: chat) }
			}
		}
		.disabled(chat.hasEnded || !session.isConnected)
	}
}

extension Chat {
	/// Saves the text to a file that the user chooses.
	func save(named name: String, settings: Settings) {
		let panel = NSSavePanel()

		panel.title = String(localized: "Save Chat")
		panel.nameFieldStringValue = name
		panel.allowedContentTypes = [settings.savesRichText ? .rtf : .plainText]
		panel.accessoryView = NSHostingView(rootView: ChatFormatPicker(settings: settings) { [weak panel] in
			panel?.allowedContentTypes = [$0]
		})

		guard panel.runModal() == .OK, let url = panel.url else { return }

		do {
			let data = settings.savesRichText ? try transcript.richText(with: settings.chatLook) : Data(transcript.plainText.utf8)

			try data.write(to: url, options: .atomic)
		} catch {
			NSAlert(error: error).runModal()
		}
	}
}

private struct ChatFormatPicker: View {
	@Bindable var settings: Settings
	let choose: (UTType) -> Void

	var body: some View {
		Picker("Format", selection: $settings.savesRichText) {
			Text("Plain Text").tag(false)
			Text("Rich Text (RTF)").tag(true)
		}
		.fixedSize()
		.padding(12)
		.onChange(of: settings.savesRichText) { choose(settings.savesRichText ? .rtf : .plainText) }
	}
}

extension FocusedValues {
	@Entry var transcript: TranscriptController?
}
