import SwiftUI

/// A list of names with buttons below, and what belongs to the selected one beside it.
private struct SettingsList<Item: Identifiable, Detail: View>: View {
	let title: LocalizedStringKey
	let items: [Item]
	let name: (Item) -> String
	@Binding var selection: Item.ID?
	let add: () -> Void
	let remove: (Item) -> Void
	@ViewBuilder let detail: (Item) -> Detail

	private var selected: Item? {
		items.first { $0.id == selection }
	}

	var body: some View {
		HStack(alignment: .top, spacing: 0) {
			VStack(alignment: .leading, spacing: 6) {
				List(items, selection: $selection) { item in
					Text(name(item))
						.lineLimit(1)
				}
				.listStyle(.bordered)
				.accessibilityLabel(title)

				HStack(spacing: 0) {
					button("Add", systemImage: "plus", action: add)
					button("Remove", systemImage: "minus") { selected.map(remove) }
						.disabled(selected == nil)
				}
				.labelStyle(.iconOnly)
				.buttonStyle(.borderless)
			}
			.frame(width: 160)
			.padding(.leading, 20)
			.padding(.vertical, 20)

			if let selected {
				detail(selected)
					.id(selected.id)
			}
		}
		.onAppear { selection = selection ?? items.first?.id }
	}

	/// All buttons have the same area, as a minus sign alone is hard to hit.
	private func button(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Label(title, systemImage: systemImage)
				.frame(width: 24, height: 20)
				.contentShape(.rect)
		}
		.help(title)
	}
}

struct BookmarkSettings: View {
	let model: AppModel
	@Bindable var settings: Settings

	@State private var selection: Bookmark.ID?

	var body: some View {
		SettingsList(title: "Bookmarks", items: settings.bookmarks, name: \.name, selection: $selection, add: add, remove: remove) { bookmark in
			BookmarkForm(model: model, bookmark: $settings.bookmarks[like: bookmark])
		}
	}

	private func add() {
		let bookmark = Bookmark(name: String(localized: "New Bookmark"), address: ServerAddress(host: "localhost"), login: Credentials.guest)

		settings.bookmarks.append(bookmark)
		selection = bookmark.id
	}

	private func remove(_ bookmark: Bookmark) {
		model.remove(bookmark)
		selection = nil
	}
}

private extension View {
	/// Calls `action` when the user is done with a field: with the Return key, in another field, page or window.
	/// `edits` also calls it when the application ends.
	func onEditingEnd(isFocused: Bool, in edits: UnfinishedEdits, perform action: @escaping () -> Void) -> some View {
		modifier(EditingEnd(isFocused: isFocused, edits: edits, action: action))
	}
}

private struct EditingEnd: ViewModifier {
	let isFocused: Bool
	let edits: UnfinishedEdits
	let action: () -> Void

	@State private var id = UUID()
	@Environment(\.controlActiveState) private var windowState

	func body(content: Content) -> some View {
		content
			.onSubmit(action)
			.onChange(of: isFocused) {
				if !isFocused { action() }
			}
			.onChange(of: windowState) {
				if windowState == .inactive { action() }
			}
			.onAppear { edits.add(id, save: action) }
			.onDisappear {
				edits.remove(id)
				action()
			}
	}
}

private struct BookmarkForm: View {
	let model: AppModel
	@Binding var bookmark: Bookmark

	/// The keychain is only asked again when the user has stopped typing.
	private static let typingDelay = Duration.milliseconds(500)

	@State private var passwordChange = AccountEditor.PasswordChange.unchanged
	/// The bookmark with the server and login for which the password was typed.
	@State private var changedBookmark: Bookmark?
	@State private var hasPassword = false
	/// The server and login for which `hasPassword` is known.
	@State private var knownOwner: String?
	@FocusState private var isEditingPassword

	var body: some View {
		Form {
			Section {
				TextField("Name", text: $bookmark.name)
					.accessibilityLabel("Name")
				AddressField(address: $bookmark.address, service: .server, edits: model.unfinishedEdits)
				TextField("Login", text: $bookmark.login, prompt: Text(verbatim: Credentials.guest))
					.accessibilityLabel("Login")

				LabeledContent("Password") {
					PasswordField(change: Binding(get: { passwordChange }, set: { change in
						passwordChange = change
						changedBookmark = bookmark
					}), isSet: hasPassword)
						.labelsHidden()
						.focused($isEditingPassword)
						.onEditingEnd(isFocused: isEditingPassword, in: model.unfinishedEdits, perform: savePassword)
				}
			}

			Section {
				SettingsToggle("Connect when Wired starts", isOn: $bookmark.connectsAtStart)
				SettingsToggle("Connect again after a lost connection", isOn: $bookmark.reconnectsAutomatically)
			}

			Section {
				TextField("Nick", text: $bookmark.nick, prompt: Text(verbatim: model.settings.profile.nick))
					.accessibilityLabel("Nick")
				TextField("Status", text: $bookmark.status, prompt: Text(verbatim: model.settings.profile.status))
					.accessibilityLabel("Status")
			}
		}
		.task(id: bookmark.passwordOwner) { await checkPassword() }
		.onChange(of: passwordChange) {
			if passwordChange == .removed {
				savePassword()
			}
		}
	}

	/// A password is only for one server and login.
	private func checkPassword() async {
		if knownOwner != nil {
			try? await Task.sleep(for: Self.typingDelay)
		}

		guard !Task.isCancelled else { return }

		let bookmark = bookmark
		let hasPassword = await model.hasPassword(for: bookmark)

		if !Task.isCancelled {
			self.hasPassword = hasPassword
			knownOwner = bookmark.passwordOwner
		}
	}

	/// The keychain gets a password when it is complete.
	private func savePassword() {
		let changedBookmark = changedBookmark ?? bookmark
		let isCurrent = changedBookmark.passwordOwner == bookmark.passwordOwner

		switch passwordChange {
		case .unchanged:
			return
		case .removed:
			model.save("", for: changedBookmark)
			hasPassword = false
		case .new(let password):
			model.save(password, for: changedBookmark)
			hasPassword = isCurrent
		}

		passwordChange = .unchanged
	}
}

struct TrackerSettings: View {
	let model: AppModel
	@Bindable var settings: Settings

	@State private var selection: TrackerBookmark.ID?

	var body: some View {
		SettingsList(title: "Trackers", items: settings.trackers, name: \.name, selection: $selection, add: add, remove: remove) { tracker in
			let tracker = $settings.trackers[like: tracker]

			Form {
				TextField("Name", text: tracker.name)
					.accessibilityLabel("Name")
				AddressField(address: tracker.address, service: .tracker, edits: model.unfinishedEdits)
			}
		}
	}

	private func add() {
		let tracker = TrackerBookmark(name: String(localized: "New Tracker"),
			address: ServerAddress(host: "localhost", port: ServerAddress.Service.tracker.defaultPort))

		settings.trackers.append(tracker)
		selection = tracker.id
	}

	private func remove(_ tracker: TrackerBookmark) {
		model.remove(tracker)
		selection = nil
	}
}

/// An address, which changes when the user is done and the text is a valid one. A part of it could be another host.
struct AddressField: View {
	@Binding var address: ServerAddress
	let service: ServerAddress.Service
	let edits: UnfinishedEdits

	@State private var text: String
	@FocusState private var isFocused

	init(address: Binding<ServerAddress>, service: ServerAddress.Service, edits: UnfinishedEdits) {
		_address = address
		self.service = service
		self.edits = edits
		text = address.wrappedValue.displayName(of: service)
	}

	var body: some View {
		TextField("Address", text: $text)
			.accessibilityLabel("Address")
			.focused($isFocused)
			.onEditingEnd(isFocused: isFocused, in: edits, perform: save)

		if ServerAddress(text, of: service) == nil {
			Text("This is not a valid address. The last one is kept.")
				.font(.callout)
				.foregroundStyle(.red)
		}
	}

	private func save() {
		if let newAddress = ServerAddress(text, of: service), newAddress != address {
			address = newAddress
		}
	}
}
