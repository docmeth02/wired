import SwiftUI

struct SidebarView: View {
	let model: AppModel

	@State private var selection: Bookmark.ID?

	var body: some View {
		List(selection: $selection) {
			if !model.connections.isEmpty {
				Section("Connected") {
					ForEach(model.connections) { connection in
						ConnectedRow(session: connection.session)
							.selectionDisabled()
					}
				}
			}

			if !model.availableBookmarks.isEmpty {
				Section("Bookmarks") {
					ForEach(model.availableBookmarks) { bookmark in
						Label {
							Text(bookmark.name)
						} icon: {
							StatusDot(isConnected: false)
						}
						.help(bookmark.address.displayName)
					}
				}
			}
		}
		.listStyle(.sidebar)
		.contextMenu(forSelectionType: Bookmark.ID.self) { identifiers in
			if let bookmark = bookmark(in: identifiers) {
				Button("Connect") { model.connect(to: bookmark) }
					.disabled(model.isConnecting)
				Divider()
				Button("Remove Bookmark", role: .destructive) { model.remove(bookmark) }
			}
		} primaryAction: { identifiers in
			if let bookmark = bookmark(in: identifiers) {
				model.connect(to: bookmark)
			}
		}
		.safeAreaInset(edge: .bottom, spacing: 0) {
			ProfileView(profile: model.settings.profile)
		}
	}

	private func bookmark(in identifiers: Set<Bookmark.ID>) -> Bookmark? {
		model.availableBookmarks.first { identifiers.contains($0.id) }
	}
}

private struct ConnectedRow: View {
	let session: Session

	var body: some View {
		HStack {
			Label {
				Text(session.name)
					.fontWeight(.semibold)
			} icon: {
				StatusDot(isConnected: true)
			}

			Spacer()

			Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right") {
				session.disconnect()
			}
			.labelStyle(.iconOnly)
			.buttonStyle(.borderless)
			.help("Disconnect")
		}
		.help(session.address.displayName)
	}
}

private struct StatusDot: View {
	let isConnected: Bool

	var body: some View {
		Image(systemName: isConnected ? "circle.fill" : "circle")
			.font(.system(size: 7))
			.foregroundStyle(isConnected ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
			.accessibilityLabel(isConnected ? "Connected" : "Not connected")
	}
}

private struct ProfileView: View {
	let profile: Profile

	var body: some View {
		HStack(spacing: 10) {
			AvatarView(nick: profile.nick, size: 28)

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
