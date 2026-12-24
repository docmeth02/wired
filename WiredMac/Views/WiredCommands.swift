import SwiftUI

/// The menus of the application.
struct WiredCommands: Commands {
	let model: AppModel

	@FocusedValue(\.transcript) private var transcript
	@Environment(\.openWindow) private var openWindow

	private var session: Session? { model.shownSession?.session }

	private var isConnected: Bool { session?.isConnected == true }

	var body: some Commands {
		CommandGroup(replacing: .newItem) {
			Button("Connect…") {
				showWindow { model.page = .start }
			}
			.keyboardShortcut("k")
			Button("Add Tracker…") {
				showWindow { model.sheet = .newTracker(address: "") }
			}
		}

		CommandGroup(after: .appSettings) {
			Button("Import from Wired Client…") { showWindow(model.askForImport) }
		}

		CommandGroup(after: .textEditing) {
			Section {
				Button("Find…") { transcript?.find(.showFindInterface) }
					.keyboardShortcut("f")
				Button("Find Next") { transcript?.find(.nextMatch) }
					.keyboardShortcut("g")
				Button("Find Previous") { transcript?.find(.previousMatch) }
					.keyboardShortcut("g", modifiers: [.command, .shift])
			}
			.disabled(transcript == nil)
		}

		CommandGroup(before: .windowList) {
			Button("Main Window") { openWindow(id: "main") }
				.keyboardShortcut("0")
		}

		CommandMenu("Server") {
			Button("Chat") { show(.chat) }
				.keyboardShortcut("t")
				.disabled(session == nil)
			Button("Messages") { show(.messages) }
				.keyboardShortcut("e")
				.disabled(session == nil)
			Button("News") { show(.news) }
				.keyboardShortcut("n")
				.disabled(session == nil)
			Button("Files") { show(.files) }
				.keyboardShortcut("f", modifiers: [.command, .option])
				.disabled(session == nil)
			Button("Search") { show(.search) }
				.keyboardShortcut("f", modifiers: [.command, .shift])
				.disabled(session == nil)
			Button("Transfers") { show(.transfers) }
				.keyboardShortcut("s")
				.disabled(session == nil)
			Button("Accounts") { show(.accounts) }
				.disabled(session?.canManageAccounts != true)

			Divider()

			Button("Post News…") { showWindow { model.sheet = session.map(AppModel.Sheet.newsPost) } }
				.keyboardShortcut("p")
				.disabled(!isConnected || session?.privileges.postNews != true)
			Button("Broadcast…") { showWindow { model.sheet = session.map(AppModel.Sheet.broadcast) } }
				.keyboardShortcut("b", modifiers: [.command, .shift])
				.disabled(!isConnected || session?.privileges.broadcast != true)

			Divider()

			Button("Server Info") { showWindow { model.sheet = session.map(AppModel.Sheet.serverInfo) } }
				.keyboardShortcut("i", modifiers: [.command, .shift])
				.disabled(session == nil)
			Button("Connect Again") { session?.reconnect() }
				.keyboardShortcut("k", modifiers: [.command, .shift])
				.disabled(session == nil || isConnected)
			Button(session == nil || isConnected ? "Disconnect" : "Close") {
				if let session {
					showWindow { model.disconnect(from: session) }
				}
			}
			.keyboardShortcut("d")
			.disabled(session == nil)
		}

		CommandMenu("Chat") {
			Button("Get Info") { showWindow { session?.inspect(model.shownChat?.selectedPerson) } }
				.keyboardShortcut(showsFiles ? nil : KeyboardShortcut("i"))
				.disabled(model.shownSession?.page != .chat || model.shownChat?.selectedPerson == nil || session?.canInspect != true)
			Button("Topic…") {
				if let session, let chat = model.shownChat {
					showWindow { model.sheet = .topic(session, chat) }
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
		}

		fileCommands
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
			Button("Reload") { session?.files.reload() }
				.keyboardShortcut("l")
				.disabled(page != .files || !isConnected)

			Divider()

			Button("New Folder…") { showWindow { model.sheet = session.map(AppModel.Sheet.newFolder) } }
				.keyboardShortcut("n", modifiers: [.command, .shift])
				.disabled(page != .files || actions?.canCreateFolder != true)
			Button("Upload…") { showWindow { actions?.chooseUploads() } }
				.keyboardShortcut("u")
				.disabled(page != .files || actions?.canUpload != true)

			Divider()

			Button("Download") { actions?.download(files) }
				.keyboardShortcut("d", modifiers: [.command, .shift])
				.disabled(actions?.canDownload(files) != true)
			Button("Preview") { actions?.preview(files) }
				.keyboardShortcut("y")
				.disabled(actions?.canPreview(files) != true)
			Button(details?.isShown == true && showsFiles ? "Hide Info" : "Get Info") { details?.isShown.toggle() }
				.keyboardShortcut(showsFiles ? KeyboardShortcut("i") : nil)
				.disabled(!showsFiles)
			Button("Delete…") {
				// The menu gets the key before a field where it deletes text.
				if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
					textView.deleteToBeginningOfLine(nil)
				} else {
					showWindow { actions?.delete(files) }
				}
			}
				.keyboardShortcut(.delete)
				.disabled(actions?.canDelete(files) != true)
		}
	}

	private var showsFiles: Bool {
		[.files, .search].contains(model.shownSession?.page)
	}

	private func show(_ page: SessionPage) {
		if let session {
			showWindow { model.show(page, of: session) }
		}
	}

	/// Does something that can only be seen in the window, which may be closed.
	private func showWindow(_ action: () -> Void) {
		action()
		openWindow(id: "main")
	}
}
