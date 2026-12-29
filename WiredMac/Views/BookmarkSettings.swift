import SwiftUI

/// A list of names with buttons below, and what belongs to the selected one beside it.
private struct SettingsList<Item: Identifiable, Detail: View>: View {
	let title: LocalizedStringKey
	let items: [Item]
	let name: (Item) -> String
	@Binding var selection: Item.ID?
	let add: () -> Void
	let removal: (Item) -> AppModel.Removal
	let move: (IndexSet, Int) -> Void
	@ViewBuilder let detail: (Item) -> Detail

	/// What the user has to confirm.
	@State private var question: AppModel.Removal?

	private var selected: Item? {
		items.first { $0.id == selection }
	}

	var body: some View {
		HStack(alignment: .top, spacing: 0) {
			VStack(alignment: .leading, spacing: 6) {
				List(selection: $selection) {
					ForEach(items) { item in
						Text(name(item))
							.lineLimit(1)
					}
					.onMove(perform: move)
				}
				.listStyle(.bordered)
				.accessibilityLabel(title)

				HStack(spacing: 0) {
					button("Add", systemImage: "plus", action: add)
					button("Remove", systemImage: "minus") { question = selected.map(removal) }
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
		.onAppear { selection = selected?.id ?? items.first?.id }
		.onChange(of: items.map(\.id)) { oldIDs, _ in selectNeighbor(in: oldIDs) }
		.alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { question in
			Button("Remove", role: .destructive, action: question.perform)
			Button("Cancel", role: .cancel) {}
		} message: { question in
			Text(question.message)
		}
	}

	/// Selects what has taken the place of a removed item, or the last one.
	private func selectNeighbor(in oldIDs: [Item.ID]) {
		if selected == nil, let index = oldIDs.firstIndex(where: { $0 == selection }) {
			selection = items.isEmpty ? nil : items[min(index, items.count - 1)].id
		}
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

	var body: some View {
		SettingsList(title: "Bookmarks", items: settings.bookmarks, name: \.label, selection: Bindable(model).settingsBookmark, add: add,
			removal: model.removal, move: { settings.bookmarks.move(fromOffsets: $0, toOffset: $1) }) { bookmark in
			BookmarkForm(model: model, bookmark: $settings.bookmarks[like: bookmark])
		}
	}

	private func add() {
		let bookmark = Bookmark(name: "", address: ServerAddress(host: "localhost"), login: Credentials.guest)

		settings.bookmarks.append(bookmark)
		model.settingsBookmark = bookmark.id
	}
}

private extension View {
	/// Calls `action` when the user is done with a field: with the Return key, in another field, page or window.
	/// `edits` also calls it when the application ends.
	///
	/// With `saveEarly`, the user is not done in another window, but only when this one closes. `edits` calls `saveEarly`
	/// then, after which the user can go on typing.
	func onEditingEnd(isFocused: Bool, in edits: UnfinishedEdits, saveEarly: (() -> Void)? = nil,
		perform action: @escaping () -> Void) -> some View {
		modifier(EditingEnd(isFocused: isFocused, edits: edits, saveEarly: saveEarly, action: action))
	}
}

private struct EditingEnd: ViewModifier {
	let isFocused: Bool
	let edits: UnfinishedEdits
	let saveEarly: (() -> Void)?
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
				if windowState == .inactive, saveEarly == nil { action() }
			}
			.background {
				if saveEarly != nil {
					ClosingObserver(action: action)
				}
			}
			.onAppear { edits.add(id, save: saveEarly ?? action) }
			.onDisappear {
				edits.remove(id)
				action()
			}
	}
}

/// Calls `action` when the window closes that it is in.
private struct ClosingObserver: NSViewRepresentable {
	let action: () -> Void

	func makeNSView(context: Context) -> ObserverView {
		ObserverView()
	}

	func updateNSView(_ view: ObserverView, context: Context) {
		view.action = action
	}

	final class ObserverView: NSView {
		var action: () -> Void = {}

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			NotificationCenter.default.removeObserver(self)

			if let window {
				NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification,
					object: window)
			}
		}

		@objc private func windowWillClose(_ notification: Notification) {
			action()
		}
	}
}

private struct BookmarkForm: View {
	let model: AppModel
	@Binding var bookmark: Bookmark

	@State private var passwordChange = AccountEditor.PasswordChange.unchanged
	/// What was saved of it while the user was perhaps still typing.
	@State private var savedChange: AccountEditor.PasswordChange?
	/// The bookmark with the server and login for which the password was typed.
	@State private var changedBookmark: Bookmark?
	@State private var hasPassword = false
	@FocusState private var isEditingPassword

	var body: some View {
		Form {
			Section {
				TextField("Name", text: $bookmark.name, prompt: Text(verbatim: bookmark.names.automaticLabel))
					.accessibilityLabel("Name")
				AddressField(address: $bookmark.address, service: .server, edits: model.unfinishedEdits)
				DeferredField(title: "Login", value: $bookmark.login, prompt: Text(verbatim: Credentials.guest), edits: model.unfinishedEdits)

				LabeledContent("Password") {
					PasswordField(change: Binding(get: { passwordChange }, set: { change in
						passwordChange = change
						changedBookmark = bookmark
					}), isSet: hasPassword && passwordChange != savedChange)
						.labelsHidden()
						.focused($isEditingPassword)
						.onEditingEnd(isFocused: isEditingPassword, in: model.unfinishedEdits, saveEarly: savePassword, perform: finishPassword)
				}
			}

			Section {
				SettingsToggle("Connect when Wired Classic starts", isOn: $bookmark.connectsAtStart)
				SettingsToggle("Connect again after a lost connection", isOn: $bookmark.reconnectsAutomatically)
			}

			Section {
				DeferredField(title: "Nick", value: $bookmark.nick, prompt: Text(verbatim: model.settings.profile.nick), edits: model.unfinishedEdits)
				DeferredField(title: "Status", value: $bookmark.status, prompt: Text(verbatim: model.settings.profile.status), edits: model.unfinishedEdits)
			}
		}
		.task(id: bookmark.passwordOwner) { await checkPassword() }
		.onChange(of: passwordChange) {
			if passwordChange == .removed {
				finishPassword()
			}
		}
	}

	/// A password is only for one server and login.
	private func checkPassword() async {
		let hasPassword = await model.hasPassword(for: bookmark)

		if !Task.isCancelled {
			self.hasPassword = hasPassword
		}
	}

	/// The keychain gets a password when it is complete.
	private func finishPassword() {
		savePassword()
		passwordChange = .unchanged
		savedChange = nil
	}

	/// The text stays in the field, so that it is saved as a whole if the user goes on typing.
	private func savePassword() {
		// Another one may have been saved since then, after the server has refused this one.
		guard passwordChange != savedChange else { return }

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

		savedChange = passwordChange
	}
}

struct TrackerSettings: View {
	let model: AppModel
	@Bindable var settings: Settings

	@State private var selection: TrackerBookmark.ID?

	var body: some View {
		SettingsList(title: "Trackers", items: settings.trackers, name: \.name, selection: $selection, add: add, removal: model.removal,
			move: { settings.trackers.move(fromOffsets: $0, toOffset: $1) }) { tracker in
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

/// A text that changes when the user is done, where the parts of it would already have an effect.
struct DeferredField: View {
	let title: LocalizedStringKey
	@Binding var value: String
	let prompt: Text
	let edits: UnfinishedEdits

	/// What the user has typed, as long as it is not saved.
	@State private var text: String?
	@FocusState private var isFocused

	var body: some View {
		TextField(title, text: Binding(get: { text ?? value }, set: { text = $0 == value ? nil : $0 }), prompt: prompt)
			.accessibilityLabel(title)
			.focused($isFocused)
			.onEditingEnd(isFocused: isFocused, in: edits, perform: save)
	}

	private func save() {
		if let text {
			value = text
		}

		text = nil
	}
}
