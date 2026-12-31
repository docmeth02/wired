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
					actions: Self.lineActions(model, session, chat), reactions: Self.reactions(session, chat), pictures: Self.pictures(session),
					icon: { [weak session] in session?.icon(of: $0) }, iconRevision: session.iconRevision, controller: chat.transcriptController)
					.overlay(alignment: .bottom) { newLinesButton }
					.overlay(alignment: .top) { searchNote }
				Divider()

				if chat.editing != nil {
					EditingBar(chat: chat)
				} else if let answered = shownAnswered {
					ReplyBar(title: answered.quote.replyTitle, text: answered.quote.text, help: "Send the text without a relation to that line", cancel: chat.endAnswering)
				}

				PictureComposer(session: session, draft: chat.pictures, audience: pictureAudience, isOff: takesNoPictures, hasEnded: chat.hasEnded) {
					InputField(text: $chat.draft, prompt: prompt, note: chat.refusal ?? session.formattingProblem(of: chat.draft),
						takesFormatting: chat.takesFormatting, lineFormats: lineFormats, characterLimit: ChatInput.characterLimit,
						editedID: chat.editing?.number ?? shownAnswered?.number, takesLines: session.takesLinesInChat, onKey: receive)
						.disabled(chat.hasEnded)
				}
			}
			.takesPictures(session, chat.pictures, isOff: takesNoPictures || chat.hasEnded)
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

	/// It can take a while until an older line is there.
	@ViewBuilder
	private var searchNote: some View {
		if chat.isSearchingLine {
			HStack(spacing: 8) {
				ProgressView()
					.controlSize(.small)
				Text("Loading older lines…")
			}
			.padding(.horizontal, 14)
			.padding(.vertical, 7)
			.background(.regularMaterial, in: .capsule)
			.padding(.top, 10)
			.accessibilityElement(children: .combine)
		}
	}

	/// The line that the next one answers, if the server takes that at the moment.
	private var shownAnswered: Chat.Answered? {
		session.canAnswerLines(of: chat) ? chat.answered : nil
	}

	/// An old line keeps the pictures that it has.
	private var takesNoPictures: Bool {
		chat.editing != nil
	}

	private var pictureAudience: PictureAudience {
		chat.isPublic ? .everybody : .some(missing: chat.people.filter { $0.isExtended == false }.map(\.nick))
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
			guard let model, let session, let chat, let line = chat.transcript.entries.first(where: { $0.id == id }) else { return [] }

			let profile = line.person.flatMap { person in
				session.hasProfile(isMember: person.isMember) ? TranscriptAction(title: String(localized: "Show Profile")) { [weak model, weak session] in
					session.map { model?.sheet = .profile($0, login: person.login, nick: person.nick) }
				} : nil
			}
			var actions: [TranscriptAction] = []

			guard session.hasChangeableLines(chat) else { return [profile].compactMap(\.self) }

			if session.canAnswer(line, in: chat) {
				actions.append(TranscriptAction(title: String(localized: "Reply"), symbol: "arrowshape.turn.up.left") { [weak chat] in chat?.answer(line) })
			}

			if let number = line.number {
				actions += reactionActions(session, chat, line, number)
			}

			if let number = line.answeredNumber, line.quote?.canBeShown == true {
				actions.append(TranscriptAction(title: String(localized: "Show Answered Line")) { chat.showStoredLine(number) })
			}

			if session.canEdit(line, in: chat) {
				actions.append(TranscriptAction(title: String(localized: "Edit Line")) { chat.edit(line) })
			}

			if session.canDelete(line, in: chat) {
				actions.append(TranscriptAction(title: String(localized: "Delete Line…")) { model.question = .deleteLine(line, session) })
			}

			return actions + [profile].compactMap(\.self)
		}
	}

	private static func reactionActions(_ session: Session, _ chat: Chat, _ line: Transcript.Entry, _ number: EntryID) -> [TranscriptAction] {
		let showPanel = { @MainActor [weak chat] in chat?.transcriptController.showReactions(to: line.id) ?? () }
		var actions: [TranscriptAction] = []

		if session.canReact(to: number) {
			let hasRoom = session.hasRoomForReaction(to: number)
			let common = CommonEmoji.all(with: line.reactions).compactMap { emoji -> TranscriptAction? in
				let reaction = line.reactions.first { $0.emoji == emoji }

				return hasRoom || reaction != nil ? TranscriptAction(title: emoji, isOn: reaction?.isOwn == true) { [weak session] in session?.react(with: emoji, to: number) } : nil
			}
			let more = TranscriptAction(title: String(localized: "More Emoji…")) { [weak chat] in chat?.transcriptController.pickEmoji(for: line.id) }

			actions.append(TranscriptAction(title: String(localized: "React"), symbol: "face.smiling", children: common + (hasRoom ? [more] : []), perform: showPanel))
		}

		if session.hasReactions, !line.reactions.isEmpty {
			actions.append(TranscriptAction(title: String(localized: "Show Reactions"), perform: showPanel))
		}

		return actions
	}

	private static func reactions(_ session: Session, _ chat: Chat) -> TranscriptReactions {
		func number(_ id: Transcript.Entry.ID, _ chat: Chat?) -> EntryID? {
			chat?.transcript.entries.first { $0.id == id }?.number
		}

		return TranscriptReactions { [weak session, weak chat] id in
			number(id, chat).map { session?.canReact(to: $0) == true } == true
		} react: { [weak session, weak chat] emoji, id in
			if let number = number(id, chat) {
				session?.react(with: emoji, to: number)
			}
		} panel: { [weak session, weak chat] id, isHint, close in
			guard let session, let number = number(id, chat) else { return AnyView(EmptyView()) }

			return AnyView(ReactionPanel(session: session, number: number, isHint: isHint, close: close))
		}
	}

	private static func pictures(_ session: Session) -> TranscriptPictures {
		TranscriptPictures { [weak session] picture, entry, didTurn in
			session.map { AnyView(PictureView(session: $0, picture: picture, entry: entry, hasMenu: false, didTurn: didTurn)) } ?? AnyView(EmptyView())
		} dimensions: { [weak session] picture, entry in
			session?.pictures.picture(picture, of: entry).dimensions ?? picture.dimensions
		} actions: { [weak session] picture, entry in
			session.map { PictureActions(session: $0, picture: $0.pictures.picture(picture, of: entry)).all } ?? []
		} state: { [weak session] picture, entry in
			session?.pictures.picture(picture, of: entry).stateDescription ?? ""
		}
	}

	private func receive(_ key: InputField.Key) -> Bool {
		if chat.editing != nil {
			switch key {
			case .send, .sendAction: session.submit(chat.draft, in: chat)
			case .clear: chat.endEditing()
			case .previous: return editNextLine(isForward: false)
			case .next: return editNextLine(isForward: true)
			case .complete, .previousSent, .nextSent: return false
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

		case .clear where shownAnswered != nil:
			chat.endAnswering()

		case .clear:
			chat.clearDraft()

		case .complete:
			guard let completion = ChatInput.completion(of: chat.draft.string, nicks: chat.people.map(\.nick)) else { return false }

			chat.draft = FormattedText(completion)

		case .previous where chat.draft.isEmpty:
			if let line = session.lastEditableLine(in: chat) {
				chat.edit(line)
			} else if session.isLastLineTooOld(in: chat) {
				chat.refuseEditing()
			} else {
				return chat.showHistory(isForward: false)
			}

		case .previous:
			return chat.showHistory(isForward: false)

		case .next:
			return chat.showHistory(isForward: true)

		// Anywhere else, these keys move through the paragraphs.
		case .previousSent, .nextSent:
			guard chat.hasOnlyHistory else { return false }

			if case .nextSent = key {
				return chat.showHistory(isForward: true)
			} else {
				return chat.showHistory(isForward: false)
			}

		case .scroll(let action):
			chat.transcriptController.perform(action)
		}

		return true
	}

	/// Goes on to another line of the user, unless this one was changed. After the last one, the field is as it was before.
	private func editNextLine(isForward: Bool) -> Bool {
		guard chat.draft == chat.editing?.text else { return false }

		if let line = session.nextEditableLine(in: chat, isForward: isForward) {
			chat.edit(line)
		} else if isForward {
			chat.endEditing()
		} else {
			return false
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

private extension Transcript.Quote {
	/// What is said about a line above the field for its answer.
	var replyTitle: String {
		switch self {
		case .text(_, by: let nick?, _): String(localized: "Reply to \(nick)")
		case .text: String(localized: "Reply to a note")
		case .deleted, .notLoaded, .missing: String(localized: "Reply to a deleted line")
		}
	}

	var text: String {
		if case .text(let text, _, _) = self { text } else { "" }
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
			if session.canAnswerLines(of: chat) {
				let answerable = line.flatMap { session.canAnswer($0, in: chat) ? $0 : nil } ?? session.lastAnswerableLine(in: chat)

				Button(line == nil ? "Reply to Last Line" : "Reply to Selected Line") { answerable.map(chat.answer) }
					.keyboardShortcut("r", modifiers: [.command, .shift])
					.disabled(answerable == nil)
				Button(line == nil ? "React to Last Line…" : "React to Selected Line…") { answerable.map { chat.transcriptController.showReactions(to: $0.id) } }
					.keyboardShortcut("a", modifiers: [.command, .shift])
					.disabled(answerable?.number.map(session.canReact) != true)
			}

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
