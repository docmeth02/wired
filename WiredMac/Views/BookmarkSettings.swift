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
		HStack(alignment: .top, spacing: 20) {
			VStack(alignment: .leading, spacing: 6) {
				List(items, selection: $selection) { item in
					Text(name(item))
						.lineLimit(1)
				}
				.listStyle(.bordered)
				.accessibilityLabel(title)

				HStack(spacing: 4) {
					Button("Add", systemImage: "plus", action: add)
						.help("Add")
					Button("Remove", systemImage: "trash") { selected.map(remove) }
						.help("Remove")
						.disabled(selected == nil)
				}
				.labelStyle(.iconOnly)
				.buttonStyle(.borderless)
			}
			.frame(width: 150)

			if let selected {
				detail(selected)
					.id(selected.id)
			}
		}
		.onAppear { selection = selection ?? items.first?.id }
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

private extension Array where Element: Identifiable {
	/// The element with the same ID. A view may still read or change it once after it was removed.
	subscript(like element: Element) -> Element {
		get { first { $0.id == element.id } ?? element }
		set {
			if let index = firstIndex(where: { $0.id == element.id }) {
				self[index] = newValue
			}
		}
	}
}

private extension View {
	/// Calls `action` when the user is done with a field: with the Return key, in another field, page or window.
	func onEditingEnd(isFocused: Bool, perform action: @escaping () -> Void) -> some View {
		modifier(EditingEnd(isFocused: isFocused, action: action))
	}
}

private struct EditingEnd: ViewModifier {
	let isFocused: Bool
	let action: () -> Void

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
			.onDisappear(perform: action)
	}
}

private struct BookmarkForm: View {
	let model: AppModel
	@Binding var bookmark: Bookmark

	@State private var passwordChange = AccountEditor.PasswordChange.unchanged
	@State private var hasPassword = false
	@FocusState private var isEditingPassword

	var body: some View {
		VStack(alignment: .leading, spacing: 11) {
			LabeledField("Name") {
				TextField("Name", text: $bookmark.name)
			}

			AddressField(address: $bookmark.address, service: .server)

			HStack(spacing: 12) {
				LabeledField("Login") {
					TextField("Login", text: $bookmark.login, prompt: Text(verbatim: Credentials.guest))
				}

				LabeledField("Password") {
					PasswordField(change: $passwordChange, isSet: hasPassword)
						.focused($isEditingPassword)
						.onEditingEnd(isFocused: isEditingPassword, perform: savePassword)
				}
			}

			Toggle("Connect when Wired starts", isOn: $bookmark.connectsAtStart)
			Toggle("Connect again after a lost connection", isOn: $bookmark.reconnectsAutomatically)

			HStack(spacing: 12) {
				LabeledField("Nick") {
					TextField("Nick", text: $bookmark.nick, prompt: Text(verbatim: model.settings.profile.nick))
				}

				LabeledField("Status") {
					TextField("Status", text: $bookmark.status, prompt: Text(verbatim: model.settings.profile.status))
				}
			}
		}
		.textFieldStyle(.roundedBorder)
		.task { hasPassword = await model.hasPassword(for: bookmark) }
		.onChange(of: passwordChange) {
			if passwordChange == .removed {
				savePassword()
			}
		}
	}

	/// The keychain gets a password when it is complete.
	private func savePassword() {
		switch passwordChange {
		case .unchanged:
			return
		case .removed:
			model.save("", for: bookmark)
			hasPassword = false
		case .new(let password):
			model.save(password, for: bookmark)
			hasPassword = true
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

			VStack(alignment: .leading, spacing: 11) {
				LabeledField("Name") {
					TextField("Name", text: tracker.name)
				}

				AddressField(address: tracker.address, service: .tracker)
			}
			.textFieldStyle(.roundedBorder)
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

	@State private var text: String
	@FocusState private var isFocused

	init(address: Binding<ServerAddress>, service: ServerAddress.Service) {
		_address = address
		self.service = service
		text = address.wrappedValue.displayName(of: service)
	}

	var body: some View {
		LabeledField("Address") {
			TextField("Address", text: $text)
				.focused($isFocused)
				.onEditingEnd(isFocused: isFocused, perform: save)

			if ServerAddress(text, of: service) == nil {
				Text("This is not a valid address. The last one is kept.")
					.font(.callout)
					.foregroundStyle(.red)
			}
		}
	}

	private func save() {
		if let newAddress = ServerAddress(text, of: service), newAddress != address {
			address = newAddress
		}
	}
}
