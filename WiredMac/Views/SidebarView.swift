import SwiftUI

struct SidebarView: View {
	@Bindable var model: AppModel

	var body: some View {
		List(selection: selection) {
			sessions("Connected", model.sessions.filter(\.isConnected))
			sessions("Not Connected", model.sessions.filter { !$0.isConnected })

			if !model.availableBookmarks.isEmpty {
				Section("Bookmarks") {
					ForEach(model.availableBookmarks) { bookmark in
						Label {
							Text(bookmark.name)
						} icon: {
							StatusDot(status: .none)
						}
						.help(bookmark.address.displayName)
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

				Label("On This Network", systemImage: "network")
					.tag(Page.localServers)
			}
		}
		.listStyle(.sidebar)
		.contextMenu(forSelectionType: Page.self) { pages in
			menu(for: pages)
		} primaryAction: { pages in
			if let bookmark = bookmark(in: pages) {
				model.connect(to: bookmark)
			}
		}
		.safeAreaInset(edge: .bottom, spacing: 0) {
			ProfileView(profile: model.settings.profile)
		}
	}

	/// A list can have no selection, but there is always a page.
	private var selection: Binding<Page?> {
		Binding(get: { model.page }, set: { model.page = $0 ?? .start })
	}

	@ViewBuilder
	private func sessions(_ title: LocalizedStringKey, _ sessions: [Session]) -> some View {
		if !sessions.isEmpty {
			Section(title) {
				ForEach(sessions) { session in
					SessionRow(model: model, session: session)
						.selectionDisabled()
					SessionPages(session: session)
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
			Button("Remove Bookmark", role: .destructive) { model.remove(bookmark) }
		} else if case .tracker(let id) = pages.first, let tracker = model.settings.trackers.first(where: { $0.id == id }) {
			Button("Reload") { model.tracker(for: tracker).load() }
			Divider()
			Button("Remove Tracker", role: .destructive) { model.remove(tracker) }
		} else if case .session(let id, .privateChat(let chatID)) = pages.first,
			let session = model.sessions.first(where: { $0.id == id }),
			let chat = session.privateChats.first(where: { $0.id == chatID }) {
			Button(chat.hasEnded ? "Close" : "Leave") { model.leave(chat, of: session) }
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
		if let index = settings.bookmarks.firstIndex(where: { $0.id == bookmarkID }) {
			Toggle("Reconnect Automatically", isOn: $settings.bookmarks[index].reconnectsAutomatically)
		}
	}
}

private struct SessionRow: View {
	let model: AppModel
	let session: Session

	var body: some View {
		HStack {
			Label {
				Text(session.name)
					.fontWeight(.semibold)
			} icon: {
				StatusDot(status: session.isConnected ? .connected : .lost)
			}

			Spacer()

			Button(title, systemImage: "rectangle.portrait.and.arrow.right") { model.disconnect(from: session) }
				.labelStyle(.iconOnly)
				.buttonStyle(.borderless)
				.help(title)
		}
		.help(session.address.displayName)
		.contextMenu {
			Button("Server Info") { model.sheet = .serverInfo(session) }
			ReconnectToggle(settings: model.settings, bookmarkID: session.bookmarkID)
			Divider()

			if !session.isConnected {
				Button("Connect Again") { session.reconnect() }
			}

			Button(title) { model.disconnect(from: session) }
		}
	}

	private var title: LocalizedStringKey {
		session.isConnected ? "Disconnect" : "Close"
	}
}

private struct SessionPages: View {
	let session: Session

	var body: some View {
		row("Chat", "bubble.left", .chat, count: session.invitations.count, quietCount: session.publicChat.unreadCount)

		ForEach(session.privateChats) { chat in
			row("Private: \(chat.names(in: session))", "lock", .privateChat(chat.id), count: chat.unreadCount)
				.dropDestination(for: DraggedPerson.self) { people, _ in
					invite(people, to: chat)
				}
		}

		row("Messages", "envelope", .messages, count: session.messages.unreadCount)
		row("News", "newspaper", .news, count: session.news.unreadCount)
		row("Files", "folder", .files)
		row("Search", "magnifyingglass", .search)
		row("Transfers", "arrow.up.arrow.down", .transfers, quietCount: session.transfers.unfinished.count, quietLabel: "unfinished")

		if session.canManageAccounts {
			row("Accounts", "person.2", .accounts)
		}
	}

	private func row(_ title: LocalizedStringKey, _ image: String, _ page: SessionPage, count: Int = 0, quietCount: Int = 0,
		quietLabel: LocalizedStringKey = "unread") -> some View {
		HStack {
			Label(title, systemImage: image)

			if quietCount > 0 {
				Spacer()
				Text(quietCount, format: .number)
					.foregroundStyle(.secondary)
					.accessibilityLabel(Text(quietCount, format: .number) + Text(verbatim: " ") + Text(quietLabel))
			}
		}
		.badge(count)
		.padding(.leading, 12)
		.tag(Page.session(session.id, page))
	}

	private func invite(_ people: [DraggedPerson], to chat: Chat) -> Bool {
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
		Image(systemName: status == .none ? "circle" : "circle.fill")
			.font(.system(size: 7))
			.foregroundStyle(color)
			.accessibilityLabel(status == .connected ? "Connected" : "Not connected")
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

	var body: some View {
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
	}
}
