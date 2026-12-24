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
				.keyboardShortcut("i")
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
					model.shownChat?.save(named: session.name)
				}
			}
			.keyboardShortcut("s", modifiers: [.command, .shift])
			.disabled(model.shownChat == nil)
		}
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
