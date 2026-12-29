import SwiftUI

/// The menus of the application.
struct WiredCommands: Commands {
	let model: AppModel

	@FocusedValue(\.transcript) private var transcript
	@FocusedValue(\.searchFocus) private var searchFocus
	@Environment(\.openWindow) private var openWindow

	private var session: Session? { model.shownSession?.session }

	private var isConnected: Bool { session?.isConnected == true }

	var body: some Commands {
		CommandGroup(replacing: .newItem) {
			Button("Connect…") { model.show(.start) }
				.keyboardShortcut("k")
			Button("Add Tracker…") { model.sheet = .newTracker(address: "") }
			Button("Add Bookmark", action: model.addShownBookmark)
				.disabled(!model.canAddShownBookmark)

			Divider()

			Button("Trackers", action: model.showTrackers)
				.keyboardShortcut("r")
		}

		CommandGroup(after: .appSettings) {
			Button("Import from Wired Classic 1.4…") {
				model.askForImport()
				model.openWindow()
			}
		}

		CommandGroup(after: .textEditing) {
			Section {
				Button("Find…", action: find)
					.keyboardShortcut("f")
					.disabled(transcript == nil && !showsFiles)
				Button("Find Next") { transcript?.find(.nextMatch) }
					.keyboardShortcut("g")
					.disabled(transcript == nil)
				Button("Find Previous") { transcript?.find(.previousMatch) }
					.keyboardShortcut("g", modifiers: [.command, .shift])
					.disabled(transcript == nil)
			}
		}

		CommandGroup(before: .sidebar) {
			Button("Reload", action: model.reload)
				.keyboardShortcut("l")
				.disabled(!model.canReload)

			Picker("Show Files As", selection: Bindable(model.settings).filesStyle) {
				Text("List").tag(FilesStyle.list)
					.keyboardShortcut("1", modifiers: [.command, .option])
				Text("Columns").tag(FilesStyle.columns)
					.keyboardShortcut("2", modifiers: [.command, .option])
			}
			.pickerStyle(.inline)

			Divider()
		}

		// There is no help book.
		CommandGroup(replacing: .help) {}

		CommandGroup(before: .windowList) {
			Button("Main Window") { openWindow(id: "main") }
				.keyboardShortcut("0")
		}

		CommandMenu("Format") {
			FormatMenu(formatter: model.formatting.formatter)
		}

		CommandMenu("Server") {
			Button("Chat") { show(.chat) }
				.keyboardShortcut("t")
				.disabled(session == nil)
			Button("Messages") { show(.messages) }
				.keyboardShortcut("e")
				.disabled(session == nil)

			if session?.usesBoards == true {
				Button("Boards") { show(.boards) }
					.keyboardShortcut("n")
			}

			if session?.hasNews != false {
				Button("News") { show(.news) }
					.keyboardShortcut(session?.usesBoards == true ? nil : KeyboardShortcut("n"))
					.disabled(session == nil)
			}

			Button("Files") { show(.files) }
				.keyboardShortcut("f", modifiers: [.command, .option])
				.disabled(session == nil)
			Button("Search") { show(.search) }
				.keyboardShortcut("f", modifiers: [.command, .shift])
				.disabled(session == nil)
			// Where this key saves an account or the details of a file, it must not lead away when there is nothing to save.
			Button("Transfers") { show(.transfers) }
				.keyboardShortcut([.accounts, .serverSettings].contains(model.shownSession?.page) || showsFiles ? nil : KeyboardShortcut("s"))
				.disabled(session == nil)
			Button("Accounts") { show(.accounts) }
				.keyboardShortcut("u")
				.disabled(session?.canManageAccounts != true)

			if session?.has(.newFiles) == true {
				Button("New Files") { show(.newFiles) }
			}

			if session?.has(.connects) == true {
				Button("Last Connects") { show(.connects) }
			}

			if session?.has(.codes) == true {
				Button("Invitation Codes") { show(.codes) }
			}

			if session?.has(.applications) == true {
				Button("Applications") { show(.applications) }
			}

			if session?.has(.pages) == true {
				Button("Sysop Pages") { show(.pages) }
			}

			if session?.has(.monitor) == true {
				Button("Monitor") { show(.monitor) }
			}

			if session?.has(.eventLog) == true {
				Button("Event Log") { show(.eventLog) }
			}

			if session?.has(.serverSettings) == true {
				Button("Server Settings") { show(.serverSettings) }
			}

			Divider()

			if let session, session.usesBoards {
				Button("New Topic…") { model.sheet = session.boards.selectedBoard.map { .newTopic(session, $0) } }
					.keyboardShortcut("p")
					.disabled(!isConnected || model.shownSession?.page != .boards || session.boards.selectedBoard?.board.canStartTopics != true)
			}

			if session?.hasNews != false {
				Button("Post News…") { model.sheet = session.map(AppModel.Sheet.newsPost) }
					.keyboardShortcut(session?.usesBoards == true ? nil : KeyboardShortcut("p"))
					.disabled(!isConnected || session?.privileges.postNews != true)
			}

			Button("Broadcast…") { model.sheet = session.map(AppModel.Sheet.broadcast) }
				.keyboardShortcut("b", modifiers: [.command, .shift])
				.disabled(!isConnected || session?.privileges.broadcast != true)
			Button("New Account") {
				show(.accounts)
				session?.accounts.go(to: .create)
			}
			.disabled(session?.accounts.canCreate != true)
			ClearMessagesButton(model: model, session: session)

			if session?.hasNews != false {
				ClearNewsButton(model: model, session: session)
			}

			Divider()

			Button("Next Server") { model.showOtherSession(forward: true) }
				.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
				.disabled(model.sessions.count < 2)
			Button("Previous Server") { model.showOtherSession(forward: false) }
				.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
				.disabled(model.sessions.count < 2)

			Divider()

			Button("Server Info") { model.sheet = session.map(AppModel.Sheet.serverInfo) }
				.keyboardShortcut("i", modifiers: [.command, .shift])
				.disabled(session == nil)

			if let session {
				OwnAccountActions(model: model, session: session)
			}

			ReconnectToggle(settings: model.settings, bookmarkID: session?.bookmarkID)
			Button("Connect Again") { session?.reconnect() }
				.keyboardShortcut("k", modifiers: [.command, .shift])
				.disabled(session == nil || isConnected)
			Button(session == nil || isConnected ? "Disconnect" : "Close") {
				session.map(model.disconnect)
			}
			.keyboardShortcut("d")
			.disabled(session == nil)
		}

		CommandMenu("Bookmarks") {
			if model.settings.bookmarks.isEmpty {
				Text("No Bookmarks")
			}

			ForEach(Array(model.settings.bookmarks.enumerated()), id: \.element.id) { index, bookmark in
				Button(bookmark.label) { model.open(bookmark) }
					.keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil)
					.disabled(!model.canOpen(bookmark))
			}
		}

		CommandMenu("Chat") {
			Button("Get Info") { session?.inspect(model.shownChat?.selectedPerson) }
			// While the user writes, this key makes the text italic.
			.keyboardShortcut(showsFiles || model.formatting.formatter != nil ? nil : KeyboardShortcut("i"))
			.disabled(model.shownChat?.selectedPerson == nil || session?.canInspect != true)
			Button("Topic…") {
				if let session, let chat = model.shownChat {
					model.sheet = .topic(session, chat)
				}
			}
			.keyboardShortcut("t", modifiers: [.command, .shift])
			.disabled(model.shownChat == nil)
			Button("Save Chat…") {
				if let session {
					model.shownChat?.save(named: session.name, settings: session.settings)
				}
			}
			.keyboardShortcut("s", modifiers: [.command, .shift])
			.disabled(model.shownChat == nil)

			if let session {
				chatActions(of: session)
			}
		}

		fileCommands

		CommandMenu("Transfers") {
			let transfer = model.shownSession?.page == .transfers ? session?.transfers.selected : nil

			if let session, let transfer {
				TransferActions(model: model, session: session, transfer: transfer)
				Divider()
			}

			Button("Move Up") { transfer.map { session?.transfers.move($0, up: true) } }
				.keyboardShortcut(.upArrow, modifiers: [.command, .option])
				.disabled(transfer.map { session?.transfers.canMove($0, up: true) } != true)
			Button("Move Down") { transfer.map { session?.transfers.move($0, up: false) } }
				.keyboardShortcut(.downArrow, modifiers: [.command, .option])
				.disabled(transfer.map { session?.transfers.canMove($0, up: false) } != true)
			Button("Clear Finished") { session?.transfers.removeFinished() }
				.disabled(session?.transfers.transfers.contains { $0.state == .finished } != true)
		}
	}

	/// What can be done with the selected user, a private chat and an invitation.
	@ViewBuilder
	private func chatActions(of session: Session) -> some View {
		if let chat = model.shownChat, session.hasChangeableLines(chat) {
			LineCommands(model: model, session: session, chat: chat)
		}

		if let person = model.shownChat?.selectedPerson {
			Section(person.nick) {
				PersonActions(model: model, session: session, person: person, showsInfo: false)
			}
		}

		if let chat = model.shownChat, !chat.isPublic {
			Section("Private Chat") {
				InviteMenu(session: session, chat: chat)
				Button(chat.hasEnded ? "Close" : "Leave") { model.leave(chat, of: session) }
			}
		}

		InvitationSections(session: session, invitations: session.invitations)
	}

	@CommandsBuilder
	private var fileCommands: some Commands {
		let actions = session.map { FileActions(model: model, session: $0) }
		let page = model.shownSession?.page
		let files = (page == .files ? session?.files.selectedFiles : page == .search ? session?.search.selectedFiles : nil) ?? []
		let details = page == .search ? session?.search.details : session?.files.details

		CommandMenu("Files") {
			Button("Back") { session?.files.goBack() }
				.keyboardShortcut("[")
				.disabled(page != .files || session?.files.canGoBack != true)
			Button("Forward") { session?.files.goForward() }
				.keyboardShortcut("]")
				.disabled(page != .files || session?.files.canGoForward != true)

			Divider()

			Button("New Folder…") { model.sheet = session.map { .newFolder($0, folder: $0.files.folder) } }
				.keyboardShortcut("n", modifiers: [.command, .shift])
				.disabled(page != .files || actions?.canCreateFolder != true)
			Button("Upload…") {
				show(.files)
				actions?.chooseUploads()
			}
			.keyboardShortcut("u", modifiers: [.command, .shift])
			.disabled(page != .files || actions?.canUpload != true)

			Divider()

			Button("Open") { files.first.map { actions?.open($0) } }
				.keyboardShortcut("o")
				.disabled(actions?.canOpen(files) != true)
			Button("Show in Files") { files.first.map { actions?.showInFiles($0.path) } }
				.disabled(page != .search || files.count != 1)
			Button("Copy Name") { actions?.copyNames(of: files) }
				.disabled(files.isEmpty)
			Button("Download") { actions?.download(files) }
				.keyboardShortcut("d", modifiers: [.command, .shift])
				.disabled(actions?.canDownload(files) != true)
			Button("Preview") { actions?.preview(files) }
				.keyboardShortcut("y")
				.disabled(actions?.canPreview(files) != true)
			Button(details?.isShown == true && showsFiles ? "Hide Info" : "Get Info") {
				details?.isShown.toggle()
				model.openWindow()
			}
			.keyboardShortcut(showsFiles ? KeyboardShortcut("i") : nil)
			.disabled(!showsFiles)
			Button("Delete…") {
				// The menu gets the key before a field where it deletes text.
				if NSApp.isDeleting, let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
					textView.deleteToBeginningOfLine(nil)
				} else {
					actions?.delete(files)
				}
			}
			.keyboardShortcut(.delete)
			.disabled(actions?.canDelete(files) != true)
		}
	}

	/// Finds text in a chat, or files on the server.
	private func find() {
		if let transcript {
			transcript.find(.showFindInterface)
		} else {
			show(.search)
			searchFocus?.wrappedValue = true
		}
	}

	private var showsFiles: Bool {
		[.files, .search].contains(model.shownSession?.page)
	}

	private func show(_ page: SessionPage) {
		if let session {
			model.show(page, of: session)
		}
	}
}

private extension NSApplication {
	/// Whether the user has pressed the shortcut for deleting, and not chosen it in the menu.
	var isDeleting: Bool {
		currentEvent?.type == .keyDown && currentEvent?.specialKey == .delete
	}
}
