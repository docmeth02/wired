import SwiftUI

/// Who has logged in to a server lately.
struct ConnectsView: View {
	let model: AppModel
	let session: Session
	@Bindable var connects: Connects

	var body: some View {
		List(connects.canList ? connects.found : [], selection: Binding(in: connects, \.selection, none: nil)) { row in
			ConnectRow(connect: row.connect, icon: session.icon(ofAuthor: row.connect.nick, login: row.connect.login, isMember: row.connect.isMember))
				.typeSelectEquivalent(Text(verbatim: row.connect.nick))
		}
		.listStyle(.inset)
		.accessibilityLabel("Last Connects")
		.focusedOnOpening()
		.overlay { placeholder }
		.contextMenu(forSelectionType: Connects.Row.ID.self) { selection in
			if let connect = connects.list.first(where: { selection.contains($0.id) })?.connect {
				ProfileButton(model: model, session: session, nick: connect.nick, login: connect.login, isMember: connect.isMember)
				Button("Copy") { copy([connect.nick]) }
			}
		} primaryAction: { selection in
			connects.list.first { selection.contains($0.id) }.map { showProfile(of: $0.connect) }
		}
		.searchable(text: $connects.searchText, prompt: Text("Search users"))
		.navigationSubtitle(connects.canList && !connects.found.isEmpty ? String(localized: "\(connects.found.count) logins") : "")
		.toolbar {
			ToolbarItemGroup {
				Button("Reload", systemImage: "arrow.clockwise") { connects.load() }
					.help("Load the list again")
					.disabled(!connects.canList)
				Button("Show Profile", systemImage: "person.crop.circle") { connects.selected.map(showProfile) }
					.help("Show the profile of the selected member")
					.disabled(!session.hasProfile(isMember: connects.selected?.isMember))
			}
		}
		.onAppear(perform: connects.load)
		// After another connection. Whoever is idle stays idle, and gets the list later.
		.onChange(of: connects.canList && !session.isIdle) { _, isReady in
			if isReady, !connects.isLoading {
				connects.load()
			}
		}
	}

	private func showProfile(of connect: Connect) {
		if session.hasProfile(isMember: connect.isMember) {
			model.sheet = .profile(session, login: connect.login, nick: connect.nick)
		}
	}

	@ViewBuilder
	private var placeholder: some View {
		if !connects.canList {
			if session.isConnected {
				Text("You may not see the last connects of this server.")
					.foregroundStyle(.secondary)
			}
		} else if connects.list.isEmpty {
			if connects.isLoading {
				LoadingView()
			} else {
				ContentUnavailableView("Nobody Is Listed", systemImage: "clock.arrow.circlepath")
			}
		} else if connects.found.isEmpty {
			ContentUnavailableView.search(text: connects.searchText)
		}
	}
}

private struct ConnectRow: View {
	let connect: Connect
	let icon: Icon?

	var body: some View {
		HStack(spacing: 10) {
			AvatarView(nick: connect.nick, icon: icon, size: 28)

			VStack(alignment: .leading, spacing: 0) {
				Text(connect.nick)
					.fontWeight(.semibold)

				// Apart from the nick, which could say the same.
				Text([connect.isMember == true ? connect.login : nil, connect.isMember.map(Person.description)].compactMap(\.self).joinedPhrases)
					.font(.callout)
					.foregroundStyle(.secondary)
			}

			Spacer(minLength: 0)
			Text(connect.date.relativeDescription)
				.foregroundStyle(.secondary)
				.fixedSize()
		}
		.lineLimit(1)
		.padding(.vertical, 3)
		.accessibilityElement(children: .combine)
	}
}
