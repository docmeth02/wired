import SwiftUI

/// Asks for a new topic. What was typed stays until it is sent.
struct NewTopicView: View {
	let session: Session
	let board: BoardContents

	private var boards: Boards { session.boards }

	var body: some View {
		EntryEditor(session: session, title: "New Topic", action: "Post", canSend: session.isConnected && boards.board(board.id)?.board.canStartTopics == true,
			draft: Binding(get: { boards.topicDrafts[board.id] ?? Boards.Draft() }, set: { boards.setDraft($0, for: board) }),
			pictures: (boards.pictures(for: board), (boards.board(board.id) ?? board).board.isPublic ? .everybody : .readers)) {
			try await boards.post(in: board)
		}
	}
}

/// Changes an entry of the user.
struct EditedEntryView: View {
	let session: Session
	let entry: StoredEntry

	@State private var draft: Boards.Draft

	init(session: Session, entry: StoredEntry) {
		self.session = session
		self.entry = entry
		draft = Boards.Draft(title: entry.title, text: entry.text)
	}

	var body: some View {
		EntryEditor(session: session, title: isTopic ? "Edit Topic" : "Edit Reply", action: "Save", canSend: session.isConnected && hasChanges, replyID: isTopic ? nil : entry.id,
			draft: $draft, canBeEmpty: !entry.pictures.isEmpty) {
			try await session.boards.save(draft, of: entry)

			return true
		}
	}

	private var isTopic: Bool {
		if case .board = entry.place { true } else { false }
	}

	private var hasChanges: Bool {
		draft != Boards.Draft(title: entry.title, text: entry.text)
	}
}

private struct EntryEditor: View {
	private static let maximumTitleLength = 200

	let session: Session
	let title: LocalizedStringKey
	let action: LocalizedStringKey
	let canSend: Bool
	/// The reply that is changed. Only topics have a title.
	var replyID: EntryID?
	@Binding var draft: Boards.Draft
	/// The pictures of a new topic. An old one keeps those that it has.
	var pictures: (draft: PictureDraft, audience: PictureAudience)?
	/// Whether the pictures are enough.
	var canBeEmpty = false
	/// Returns `false` if the pictures say what has failed.
	let send: () async throws -> Bool

	@State private var isSending = false
	@State private var failure: String?
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetFrame(title, width: .text) {
			Group {
				if replyID == nil {
					LabeledField("Title") {
						TextField("Title", text: $draft.title, prompt: Text("Can be left empty"))
							.accessibilityLabel("Title")
							.focusedOnOpening()
					}
				}

				LabeledField("Text") {
					InputField(text: $draft.text, prompt: String(localized: "Text"), note: session.formattingProblem(of: draft.text), takesFormatting: session.takesFormatting,
						insets: EdgeInsets(), editedID: replyID, heights: 180...320, sendsWithReturn: false) { key in
						guard case .clear = key else { return false }

						// The Escape key must not remove the text.
						if !isSending {
							dismiss()
						}

						return true
					}
					.environment(\.pictureTarget, pictureTarget)
				}
			}
			.disabled(isSending)

			if let pictures {
				// Without the right to send them, the user can still take them away.
				if !pictures.draft.isEmpty {
					PictureStrip(session: session, draft: pictures.draft, audience: pictures.audience, margin: 0)
				}

				if session.canSendPictures {
					PictureButton(session: session, draft: pictures.draft)
						.labelStyle(.titleAndIcon)
				}
			}

			ProblemText(isTooLong ? String(localized: "The text is too long.") : failure)
		} buttons: {
			if isSending {
				LoadingView()
					.controlSize(.small)
			}

			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
				.disabled(isSending)
			Button(action, action: perform)
				.keyboardShortcut(.return, modifiers: .command)
				.buttonStyle(.borderedProminent)
				.disabled(isSending || !canSend || isTooLong || !hasContent || session.formattingProblem(of: draft.text) != nil)
		}
		.interactiveDismissDisabled(isSending)
		.onChange(of: draft) { failure = nil }
	}

	private var pictureTarget: PictureTarget? {
		pictures.flatMap { session.canSendPictures ? PictureTarget(draft: $0.draft, maximumCount: session.maximumPictureCount) : nil }
	}

	private var hasContent: Bool {
		!draft.text.string.allSatisfy(\.isWhitespace) || canBeEmpty || session.canSendPictures && pictures?.draft.hasPictures == true
	}

	private var isTooLong: Bool {
		draft.title.plainLine.utf8.count > Self.maximumTitleLength || session.boards.isTooLong(draft.text)
	}

	private func perform() {
		isSending = true
		failure = nil

		Task {
			do {
				if try await send() {
					dismiss()
				}
			} catch {
				failure = error.fullDescription
			}

			isSending = false
		}
	}
}

/// Creates a board, or changes one and who can use it.
struct BoardEditorView: View {
	@State private var editor: BoardEditor

	let session: Session

	@State private var newKind = AccountID.Kind.group
	@State private var newName = ""
	@Environment(\.dismiss) private var dismiss

	init(session: Session, contents: BoardContents?) {
		self.session = session
		editor = BoardEditor(session: session, contents: contents)
	}

	var body: some View {
		SheetFrame(editor.contents == nil ? "New Board" : "Edit Board", width: .table) {
			Group {
				LabeledField("Name") {
					TextField("Name", text: $editor.name, prompt: Text(verbatim: ""))
						.accessibilityLabel("Name")
						.focusedOnOpening()
				}

				LabeledField("Description") {
					TextField("Description", text: $editor.about, prompt: Text("Can be left empty"))
						.accessibilityLabel("Description")
				}

				VStack(alignment: .leading, spacing: 6) {
					option("Bulletin", "New topics are pointed out to everybody after the login.", $editor.isBulletin)
					option("News", "Older clients show the topics of this board as their news. Everybody can read it, and new topics need the privilege Post News.", $editor.isNews)
					option("Closed", "Only those who are allowed below can use this board.", $editor.isClosed)
				}

				access
			}
			.disabled(editor.isSaving)

			ProblemText(editor.problem)
		} buttons: {
			if editor.isSaving || editor.isLoading {
				LoadingView()
					.controlSize(.small)
			}

			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
				.disabled(editor.isSaving)
			Button(editor.contents == nil ? "Create" : "Save") {
				Task {
					if await editor.save() {
						dismiss()
					}
				}
			}
			.keyboardShortcut(.defaultAction)
			.disabled(!editor.canSave)
		}
		.interactiveDismissDisabled(editor.isSaving)
		.task {
			session.accounts.loadIfNeeded()
			await editor.load()
		}
	}

	private func option(_ title: LocalizedStringKey, _ explanation: LocalizedStringKey, _ value: Binding<Bool>) -> some View {
		Toggle(isOn: value) {
			Text(title)
			Text(explanation)
		}
		.fixedSize(horizontal: false, vertical: true)
	}

	private var access: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Access")
				.fontWeight(.semibold)
				.accessibilityAddTraits(.isHeader)
			Text("What is set for an account counts before what is set for its group. Where nothing is set, the rights of the account count, or nothing is allowed if the board is closed.")
				.font(.callout)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)

			if !editor.accounts.isEmpty {
				table
			}

			addition

			if editor.canExamine {
				examination
			}
		}
		.disabled(editor.isLoading)
	}

	private var table: some View {
		ScrollView {
			Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
				GridRow {
					Text("Account or Group")
						.lineLimit(1)
						.frame(maxWidth: .infinity, alignment: .leading)
					Text("Read")
					Text("Topics")
					Text("Replies")
					Color.clear
						.frame(width: 1, height: 1)
				}
				.font(.callout)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)

				ForEach(editor.accounts, id: \.self) { id in
					GridRow {
						Label(id.name.printableLine, systemImage: id.kind == .group ? "person.2" : "person")
							.lineLimit(1)
							.truncationMode(.middle)
							.help(id.name.printableLine)
							.accessibilityLabel(id.name.printableLine)
						SettingMenu(title: "Read", name: id.name, setting: binding(\.canRead, id))
						SettingMenu(title: "Topics", name: id.name, setting: binding(\.canStartTopics, id))
						SettingMenu(title: "Replies", name: id.name, setting: binding(\.canReply, id))
						Button("Remove", systemImage: "minus.circle") { editor.remove(id) }
							.labelStyle(.iconOnly)
							.buttonStyle(.plain)
							.foregroundStyle(.secondary)
							.help("Remove what is set for “\(id.name.printableLine)”")
							.accessibilityLabel("Remove what is set for “\(id.name.printableLine)”")
					}
				}
			}
			.padding(10)
		}
		.scrollBounceBehavior(.basedOnSize)
		.frame(height: min(CGFloat(editor.accounts.count) * 28 + 42, 180))
		.overlay {
			RoundedRectangle(cornerRadius: 8)
				.strokeBorder(.separator)
		}
	}

	private func binding(_ value: WritableKeyPath<Board.Access, Bool?>, _ id: AccountID) -> Binding<RightSetting> {
		Binding(get: { editor.value(value, of: id) }, set: { editor.set(value, of: id, to: $0) })
	}

	/// Those who can't see the accounts type the name.
	@ViewBuilder
	private var addition: some View {
		if editor.canExamine {
			Menu("Add Account or Group") {
				Section("Groups") { additions(.group) }
				Section("Users") { additions(.user) }
			}
			.fixedSize()
		} else {
			HStack {
				Picker("Type", selection: $newKind) {
					Text("Group").tag(AccountID.Kind.group)
					Text("User").tag(AccountID.Kind.user)
				}
				.labelsHidden()
				.fixedSize()
				.accessibilityLabel("Type")

				TextField("Name", text: $newName, prompt: Text("Name"))
					.accessibilityLabel("Name")
					.onSubmit(add)
				Button("Add", action: add)
					.disabled(newName.isEmpty)
			}
		}
	}

	private func additions(_ kind: AccountID.Kind) -> some View {
		ForEach(session.accounts.list.filter { $0.kind == kind && !editor.accounts.contains($0) }, id: \.self) { id in
			Button(id.name.printableLine) { editor.add(id) }
		}
	}

	private func add() {
		editor.add(AccountID(kind: newKind, name: newName))
		newName = ""
	}

	/// What all of this means for somebody.
	private var examination: some View {
		HStack(spacing: 8) {
			Text("Result for")
				.accessibilityHidden(true)

			Picker("Result for", selection: $editor.examined) {
				Text("Nobody").tag(String?.none)

				ForEach(session.accounts.list.filter { $0.kind == .user }, id: \.self) { id in
					Text(id.name.printableLine).tag(Optional(id.name))
				}
			}
			.labelsHidden()
			.fixedSize()
			.accessibilityLabel("Result for")

			if let permissions = editor.permissions {
				PermissionsText(permissions: permissions)
			} else if editor.examined != nil, editor.problem == nil {
				LoadingView()
					.controlSize(.small)
			}
		}
	}
}

/// Chooses whether something is allowed, forbidden or not set for an account.
private struct SettingMenu: View {
	let title: LocalizedStringKey
	let name: String
	@Binding var setting: RightSetting

	var body: some View {
		Picker(title, selection: $setting) {
			ForEach(RightSetting.allCases, id: \.self) { setting in
				Text(setting.title).tag(setting)
			}
		}
		.labelsHidden()
		.fixedSize()
		.accessibilityLabel(Text(title) + Text(verbatim: ", \(name.printableLine)"))
	}
}

private extension RightSetting {
	/// As it is called for a single board.
	var title: String {
		switch self {
		case .derived: String(localized: "Not Set")
		case .given: String(localized: "right.yes")
		case .denied: String(localized: "right.no")
		}
	}
}

/// What somebody can do on a board, in a few words.
struct PermissionsText: View {
	let permissions: BoardPermissions

	var body: some View {
		Text(description)
			.font(.callout)
			.foregroundStyle(.secondary)
	}

	private var description: String {
		guard permissions.canRead else { return String(localized: "Can't see the board") }

		return switch (permissions.canStartTopics, permissions.canReply) {
		case (true, true): String(localized: "Can read, start topics and reply")
		case (true, false): String(localized: "Can read and start topics")
		case (false, true): String(localized: "Can read and reply")
		case (false, false): String(localized: "Can only read")
		}
	}
}

/// What the boards say about the account in the editor.
struct AccountBoardsView: View {
	let editor: AccountEditor
	let boards: [Board]
	let power: Power

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			VStack(alignment: .leading, spacing: 4) {
				Text("Single Boards")
					.font(.title3.weight(.semibold))
					.accessibilityAddTraits(.isHeader)

				Text(editor.id.kind == .group ? "What is set here counts for all accounts of the group, unless something else is set for one of them." :
					"What is set here counts before the rights, and in every group.")
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

			ForEach(boards) { board in
				VStack(alignment: .leading, spacing: 4) {
					HStack(alignment: .firstTextBaseline) {
						Label(board.name, systemImage: board.symbol)
							.lineLimit(1)
						Spacer(minLength: 0)

						if let permissions = editor.permissions(on: board, with: power) {
							PermissionsText(permissions: permissions)
						}
					}

					// In a small window they are below each other.
					ViewThatFits(in: .horizontal) {
						HStack(spacing: 14) { settings(on: board) }
						VStack(alignment: .leading, spacing: 4) { settings(on: board) }
					}
				}
				.padding(.vertical, 3)
			}
		}
		.frame(maxWidth: 480, alignment: .leading)
	}

	@ViewBuilder
	private func settings(on board: Board) -> some View {
		setting("Read", \.canRead, on: board)
		setting("Topics", \.canStartTopics, on: board)
		setting("Replies", \.canReply, on: board)
	}

	private func setting(_ title: LocalizedStringKey, _ value: WritableKeyPath<Board.Access, Bool?>, on board: Board) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			Text(title)
				.font(.callout)
				.foregroundStyle(.secondary)
				.fixedSize()
				.accessibilityHidden(true)
			SettingMenu(title: title, name: board.name, setting: Binding(get: { RightSetting(editor.access(to: board)[keyPath: value]) }, set: { setting in
				var access = editor.access(to: board)

				access[keyPath: value] = setting.isGiven
				editor.set(access, on: board)
			}))
		}
	}
}
