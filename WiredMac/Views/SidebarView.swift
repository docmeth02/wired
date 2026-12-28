import SwiftUI

struct SidebarView: View {
	static let minimumWidth = 180.0

	@Bindable var model: AppModel

	/// The server or bookmark whose name is being edited.
	@State private var renamed: UUID?
	/// The row that the list has selected.
	@State private var selectedRow: Row?
	@Environment(\.openSettings) private var openSettings

	var body: some View {
		VStack(spacing: 0) {
			list
			ProfileView(profile: model.settings.profile) {
				model.settingsPage = .profile
				openSettings()
			}
		}
		// Otherwise macOS 14 starts with the width that the profile needs, and the rows of the list keep it.
		.frame(minWidth: Self.minimumWidth)
	}

	private var list: some View {
		List(selection: selection) {
			sessions("sidebar.connected", model.sessions.filter(\.isConnected))
			sessions("Not Connected", model.sessions.filter { !$0.isConnected })

			if !model.availableBookmarks.isEmpty {
				Section("Bookmarks") {
					ForEach(model.availableBookmarks) { bookmark in
						Label {
							if renamed == bookmark.id {
								NameField(text: bookmark.name.isEmpty ? bookmark.label : bookmark.name) { name in
									renamed = nil
									name.map { model.rename(bookmark, to: $0) }
								}
							} else {
								NameText(name: bookmark.label, distinction: model.distinction(of: bookmark))
							}
						} icon: {
							StatusDot(status: model.refusal(of: bookmark) == nil ? .none : .lost)
						}
						.help(bookmark.names.description)
						.tag(Page.bookmark(bookmark.id))
					}
				}
			}

			Section("Trackers") {
				ForEach(model.settings.trackers) { tracker in
					Label(tracker.name, systemImage: "globe")
						.help(tracker.address.displayName(of: .tracker))
						.tag(Page.tracker(tracker.id))
				}

				Label("On This Network", systemImage: "bonjour")
					.tag(Page.localServers)
			}
		}
		.listStyle(.sidebar)
		.task(id: row) { selectedRow = row }
		.contextMenu(forSelectionType: Page.self) { pages in
			menu(for: pages)
		} primaryAction: { pages in
			if let bookmark = bookmark(in: pages) {
				model.connect(to: bookmark)
			}
		}
	}

	/// Where the page is in the list.
	private struct Row: Hashable {
		let page: Page
		let isConnected: Bool
	}

	/// The row of the page that is shown, unless its server is collapsed.
	private var row: Row? {
		guard let (session, page) = model.shownSession else { return Row(page: model.page, isConnected: false) }

		let isListed = !session.display.isCollapsed && (!page.needsPermission || session.has(page))

		return !isListed ? nil : Row(page: model.page, isConnected: session.isConnected)
	}

	/// A list can have no selection, but there is always a page. It also stays when its server is collapsed.
	///
	/// A row is only selected once the list has it: one that is already selected when it is added, or moved to another
	/// section, leaves a copy behind that stays marked.
	private var selection: Binding<Page?> {
		Binding(get: { selectedRow == row ? row?.page : nil }, set: { page in
			if let page {
				model.page = page
				selectedRow = row
			} else if selectedRow == row, model.shownSession?.session.display.isCollapsed != true {
				model.page = .start
			}
		})
	}

	@ViewBuilder
	private func sessions(_ title: LocalizedStringKey, _ sessions: [Session]) -> some View {
		if !sessions.isEmpty {
			Section(title) {
				ForEach(sessions.map(ListedSession.init)) { listed in
					DisclosureGroup(isExpanded: listed.isExpanded) {
						SessionPages(listed: listed)
					} label: {
						SessionRow(model: model, listed: listed, renamed: $renamed)
							.selectionDisabled()
					}
				}
			}
		}
	}

	@ViewBuilder
	private func menu(for pages: Set<Page>) -> some View {
		if let bookmark = bookmark(in: pages) {
			Button("Connect") { model.connect(to: bookmark) }
				.disabled(model.isConnecting)
			ReconnectToggle(settings: model.settings, bookmarkID: bookmark.id)
			Divider()
			NamePicker(names: bookmark.names, selection: Bindable(model.settings).bookmarks[like: bookmark].display.name)
			Button("Rename…") { renamed = bookmark.id }
			Divider()
			Button("Remove Bookmark…", role: .destructive) { model.question = .remove(model.removal(of: bookmark)) }
		} else if case .tracker(let id) = pages.first, let tracker = model.settings.trackers.first(where: { $0.id == id }) {
			Button("Reload") { model.tracker(for: tracker).load() }
			Divider()
			Button("Remove Tracker…", role: .destructive) { model.question = .remove(model.removal(of: tracker)) }
		} else if case .session(let id, .privateChat(let chatID)) = pages.first,
			let session = model.sessions.first(where: { $0.id == id }),
			let chat = session.privateChats.first(where: { $0.id == chatID }) {
			// The system can keep the menu as well.
			Button(chat.hasEnded ? "Close" : "Leave") { [weak session, weak chat] in
				if let session, let chat {
					model.leave(chat, of: session)
				}
			}
		}
	}

	private func bookmark(in pages: Set<Page>) -> Bookmark? {
		model.availableBookmarks.first { pages.contains(.bookmark($0.id)) }
	}
}

/// Whether to connect to a bookmark again when the connection is lost.
struct ReconnectToggle: View {
	@Bindable var settings: Settings
	let bookmarkID: Bookmark.ID?

	var body: some View {
		if let bookmark = settings.bookmarks.first(where: { $0.id == bookmarkID }) {
			Toggle("Reconnect Automatically", isOn: $settings.bookmarks[like: bookmark].reconnectsAutomatically)
		}
	}
}

/// A session in the list. SwiftUI keeps rows that are gone for a long time, on macOS 14 forever, so nothing in them may
/// own the session with its chats: neither the views nor their actions.
private struct ListedSession: Identifiable {
	let id: Session.ID
	private(set) weak var session: Session?

	init(_ session: Session) {
		id = session.id
		self.session = session
	}

	@MainActor
	var isExpanded: Binding<Bool> {
		Binding(get: { session?.display.isCollapsed == false }, set: { session?.display.isCollapsed = !$0 })
	}
}

/// The name of a server, with what tells it from another one with the same name.
private struct NameText: View {
	let name: String
	let distinction: String?

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			Text(name)

			if let distinction {
				Text(distinction)
					.font(.caption)
					.fontWeight(.regular)
					.foregroundStyle(.secondary)
			}
		}
		.lineLimit(1)
	}
}

/// Edits a name in its place. The Return key or a click elsewhere takes the new one, and Escape keeps the old one.
struct NameField: View {
	@State private var text: String
	private let original: String
	/// Gets the name, or `nil` if it stays.
	private let end: (String?) -> Void

	@State private var hasEnded = false
	@FocusState private var isFocused: Bool

	init(text: String, end: @escaping (String?) -> Void) {
		_text = State(initialValue: text)
		original = text
		self.end = end
	}

	var body: some View {
		TextField("Name", text: $text, prompt: Text("Automatic"))
			.textFieldStyle(.roundedBorder)
			.accessibilityLabel("Name")
			.focused($isFocused)
			.onAppear { isFocused = true }
			.onSubmit(save)
			.onExitCommand { finish(nil) }
			.onChange(of: isFocused) {
				guard !isFocused else { return }

				// On macOS 14, the Escape key only takes the focus away.
				if let event = NSApp.currentEvent, event.type == .keyDown, event.specialKey == nil, event.characters == "\u{1B}" {
					finish(nil)
				} else {
					save()
				}
			}
	}

	/// An automatic name that nobody has changed stays automatic.
	private func save() {
		let name = text.trimmingCharacters(in: .whitespaces)

		finish(name == original ? nil : name)
	}

	private func finish(_ name: String?) {
		guard !hasEnded else { return }

		hasEnded = true
		end(name)
	}
}

/// Chooses which name of a server is shown.
private struct NamePicker: View {
	let names: ServerNames
	@Binding var selection: ServerNames.Kind?

	var body: some View {
		Picker("Show As", selection: Binding(get: { names.shown }, set: { selection = $0 })) {
			ForEach(names.kinds, id: \.self) { kind in
				Text(names.description(of: kind)).tag(kind)
			}
		}
		.pickerStyle(.menu)
	}
}

private struct SessionRow: View {
	let model: AppModel
	let listed: ListedSession
	@Binding var renamed: UUID?

	var body: some View {
		if let session = listed.session {
			row(of: session)
		}
	}

	private func row(of session: Session) -> some View {
		HStack {
			Label {
				name(of: session)
					.fontWeight(.semibold)
			} icon: {
				StatusDot(status: session.isConnected ? .connected : .lost)
			}

			Spacer(minLength: 0)

			if session.display.isCollapsed, session.unreadCount > 0 {
				CountBadge(count: session.unreadCount)
					.accessibilityLabel("\(session.unreadCount) unread")
			}

			Button(title(of: session), systemImage: "eject.fill", action: disconnect)
				.labelStyle(.iconOnly)
				.buttonStyle(.borderless)
				.help(title(of: session))
		}
		.help(session.names.description)
		.contextMenu { menu }
	}

	@ViewBuilder
	private var menu: some View {
		if let session = listed.session {
			Button("Server Info") { listed.session.map { model.sheet = .serverInfo($0) } }
			NamePicker(names: session.names, selection: Binding(get: { listed.session?.display.name }, set: { listed.session?.display.name = $0 }))
			Button("Rename…") { renamed = listed.id }

			if model.canAddBookmark(for: session) {
				Button("Add Bookmark") { listed.session.map(model.addBookmark) }
			}

			ReconnectToggle(settings: model.settings, bookmarkID: session.bookmarkID)
			OwnAccountActions(model: model, session: session)
			Divider()

			if !session.isConnected {
				Button("Connect Again") { listed.session?.reconnect() }
			}

			Button(title(of: session), action: disconnect)
		}
	}

	private func disconnect() {
		listed.session.map(model.disconnect)
	}

	@ViewBuilder
	private func name(of session: Session) -> some View {
		let text = NameText(name: session.name, distinction: model.distinction(of: session))

		if renamed == session.id {
			NameField(text: session.bookmark.flatMap { $0.name.isEmpty ? nil : $0.name } ?? session.name) { name in
				renamed = nil

				if let session = listed.session, let name {
					model.rename(session, to: name)
				}
			}
		} else if session.names.kinds.count > 1 {
			Button { listed.session.map { $0.display.name = $0.names.next } } label: { text }
				.buttonStyle(.plain)
				.accessibilityHint("Shows another name of the server")
		} else {
			text
		}
	}

	private func title(of session: Session) -> LocalizedStringKey {
		session.isConnected ? "Disconnect" : "Close"
	}
}

private struct SessionPages: View {
	let listed: ListedSession

	var body: some View {
		if let session = listed.session {
			rows(of: session)
		}
	}

	@ViewBuilder
	private func rows(of session: Session) -> some View {
		let invitationCount = session.invitations.count
		let unfinishedCount = session.transfers.unfinished.count

		row("Chat", "bubble.left", .chat, count: invitationCount, countLabel: Text("\(invitationCount) invitations"),
			quietCount: session.publicChat.unreadCount)

		ForEach(session.privateChats) { chat in
			let names = listed.session.map(chat.names) ?? ""

			row(names.isEmpty ? "Private: nobody" : "Private: \(names)", "lock", .privateChat(chat.id), count: chat.unreadCount)
				.dropDestination(for: DraggedPerson.self) { [weak chat] people, _ in
					chat.map { invite(people, to: $0) } ?? false
				}
		}

		row("Messages", "envelope", .messages, count: session.messages.unreadCount)

		if session.usesBoards {
			row("Boards", "text.bubble", .boards, count: session.boards.unreadCount)
		}

		if session.hasNews {
			row("News", "newspaper", .news, count: session.news.unreadCount)
		}

		row("Files", "folder", .files)

		if session.has(.newFiles) {
			let count = session.newFiles.unseenCount

			row("New Files", "sparkles", .newFiles, quietCount: count, quietLabel: Text("\(count) new files"))
		}

		row("Search", "magnifyingglass", .search)
		row("Transfers", "arrow.up.arrow.down", .transfers, quietCount: unfinishedCount,
			quietLabel: Text("\(unfinishedCount) unfinished"))

		if session.has(.connects) {
			row("Last Connects", "clock.arrow.circlepath", .connects)
		}

		if session.has(.accounts) {
			row("Accounts", "person.2", .accounts)
		}

		if session.has(.codes) {
			row("Invitation Codes", "ticket", .codes)
		}

		if session.has(.applications) {
			let count = session.applications.list.count

			row("Applications", "person.badge.clock", .applications, count: count, countLabel: Text("\(count) applications"))
		}

		if session.has(.pages) {
			row("Sysop Pages", "bell", .pages, count: session.pages.unreadCount)
		}

		if session.has(.monitor) {
			row("Monitor", "waveform.path.ecg", .monitor)
		}

		if session.has(.eventLog) {
			row("Event Log", "list.bullet.rectangle", .eventLog)
		}

		if session.has(.serverSettings) {
			row("Server Settings", "gearshape", .serverSettings)
		}
	}

	private func row(_ title: LocalizedStringKey, _ image: String, _ page: SessionPage, count: Int = 0, countLabel: Text? = nil,
		quietCount: Int = 0, quietLabel: Text? = nil) -> some View {
		let labels = [
			count > 0 ? countLabel ?? Text("\(count) unread") : nil,
			quietCount > 0 ? quietLabel ?? Text("\(quietCount) unread") : nil,
		].compactMap { $0 }

		return HStack {
			Label(title, systemImage: image)
			Spacer(minLength: 0)

			// Two numbers would not tell what they count.
			if count > 0 {
				CountBadge(count: count)
			} else if quietCount > 0 {
				Text(quietCount, format: .number)
					.foregroundStyle(.secondary)
			}
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(title)
		.accessibilityValue(labels.count == 2 ? labels[0] + Text(", ") + labels[1] : labels.first ?? Text(verbatim: ""))
		.accessibilityAddTraits(.isStaticText)
		.tag(Page.session(listed.id, page))
	}

	private func invite(_ people: [DraggedPerson], to chat: Chat) -> Bool {
		guard let session = listed.session else { return false }

		let invited = session.publicChat.people.filter { person in
			people.contains { $0.session == session.id && $0.user == person.id }
		}

		for person in invited {
			session.invite(person, to: chat)
		}

		return !invited.isEmpty
	}
}

private struct StatusDot: View {
	enum Status {
		case connected, lost, none
	}

	let status: Status

	var body: some View {
		Image(systemName: symbolName)
			.font(.system(size: status == .lost ? 10 : 7))
			.foregroundStyle(color)
			.accessibilityLabel(status == .connected ? "Connected" : "Not connected")
	}

	/// Different shapes, for those who can't tell the colors apart.
	private var symbolName: String {
		switch status {
		case .connected: "circle.fill"
		case .lost: "exclamationmark.triangle.fill"
		case .none: "circle"
		}
	}

	private var color: Color {
		switch status {
		case .connected: .green
		case .lost: .orange
		case .none: .secondary
		}
	}
}

private struct ProfileView: View {
	let profile: Profile
	let edit: () -> Void

	var body: some View {
		Button(action: edit) {
			content
		}
		.buttonStyle(.plain)
		.help("Edit the profile")
		.accessibilityHint("Your nick and status")
	}

	private var content: some View {
		HStack(spacing: 10) {
			AvatarView(nick: profile.nick, icon: profile.image.flatMap(Icon.init), size: 28)

			VStack(alignment: .leading, spacing: 0) {
				Text(profile.nick)
					.fontWeight(.semibold)

				if !profile.status.isEmpty {
					Text(profile.status)
						.font(.callout)
						.foregroundStyle(.secondary)
				}
			}
			.lineLimit(1)

			Spacer(minLength: 0)
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 12)
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
	}
}
