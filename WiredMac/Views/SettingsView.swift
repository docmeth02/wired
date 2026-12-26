import SwiftUI
import UniformTypeIdentifiers

/// The window with the settings, which are saved at once.
struct SettingsView: View {
	enum Page: CaseIterable, Identifiable {
		case profile, bookmarks, connections, chat, notifications, files, trackers

		var id: Self { self }

		var title: LocalizedStringKey {
			switch self {
			case .profile: "Profile"
			case .bookmarks: "Bookmarks"
			case .connections: "Connections"
			case .chat: "Chat"
			case .notifications: "Notifications"
			case .files: "Files"
			case .trackers: "Trackers"
			}
		}

		var symbolName: String {
			switch self {
			case .profile: "person.crop.circle"
			case .bookmarks: "bookmark"
			case .connections: "cable.connector"
			case .chat: "bubble.left"
			case .notifications: "bell"
			case .files: "folder"
			case .trackers: "globe"
			}
		}
	}

	let model: AppModel

	private var page: Page { model.settingsPage }

	var body: some View {
		HStack(spacing: 0) {
			List(Page.allCases, selection: Binding(get: { page }, set: { model.settingsPage = $0 ?? page })) { page in
				Label(page.title, systemImage: page.symbolName)
			}
			.listStyle(.sidebar)
			.frame(width: 170)

			Divider()

			VStack(alignment: .leading, spacing: 18) {
				Text(page.title)
					.font(.title2.bold())
					.accessibilityAddTraits(.isHeader)

				content
			}
			.padding(.horizontal, 24)
			.padding(.vertical, 18)
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
		}
		.frame(width: 790, height: 520)
	}

	@ViewBuilder
	private var content: some View {
		switch page {
		case .profile: ProfileSettings(settings: model.settings)
		case .bookmarks: BookmarkSettings(model: model, settings: model.settings)
		case .connections: ConnectionSettings(settings: model.settings)
		case .chat: ChatSettings(settings: model.settings)
		case .notifications: EventSettings(settings: model.settings)
		case .files: FileSettings(settings: model.settings)
		case .trackers: TrackerSettings(model: model, settings: model.settings)
		}
	}
}

/// Explains a setting.
struct SettingsNote: View {
	private let text: LocalizedStringKey

	init(_ text: LocalizedStringKey) {
		self.text = text
	}

	var body: some View {
		Text(text)
			.font(.callout)
			.foregroundStyle(.secondary)
			.fixedSize(horizontal: false, vertical: true)
	}
}

private struct ProfileSettings: View {
	@Bindable var settings: Settings

	@State private var choosesPicture = false
	@State private var isUnreadable = false
	@State private var reading: Task<Void, Never>?

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			HStack(spacing: 14) {
				AvatarView(nick: settings.profile.nick, icon: settings.profile.image.flatMap(Icon.init), size: 64)

				Button("Choose Picture…") { choosesPicture = true }

				if settings.profile.image != nil {
					Button("Remove Picture") {
						reading?.cancel()
						settings.profile.image = nil
					}
				}
			}

			LabeledField("Nick") {
				TextField("Nick", text: $settings.profile.nick, prompt: Text(verbatim: NSUserName()))
					.accessibilityLabel("Nick")
			}

			LabeledField("Status") {
				TextField("Status", text: $settings.profile.status, prompt: Text(verbatim: ""))
					.accessibilityLabel("Status")
			}

			SettingsNote("Everyone on the server sees these. A bookmark can have its own nick and status.")
		}
		.textFieldStyle(.roundedBorder)
		.fileImporter(isPresented: $choosesPicture, allowedContentTypes: [.image]) { result in
			guard let url = try? result.get() else { return }

			reading?.cancel()
			reading = Task {
				let data = await Icon.data(from: url)

				guard !Task.isCancelled else { return }

				if let data {
					settings.profile.image = data
				} else {
					isUnreadable = true
				}
			}
		}
		.alert("The picture can't be read", isPresented: $isUnreadable) {}
	}
}

private struct ConnectionSettings: View {
	@Bindable var settings: Settings

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Toggle("Connect again after a lost connection", isOn: $settings.reconnectsAutomatically)
			SettingsNote("This is for all servers. Without it, a bookmark can still have this setting for itself.")

			Toggle("Ask before disconnecting", isOn: $settings.confirmsDisconnect)
		}
	}
}

private struct FileSettings: View {
	@Bindable var settings: Settings

	@State private var choosesFolder = false

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			LabeledField("Download folder") {
				HStack {
					Image(nsImage: NSWorkspace.shared.icon(forFile: settings.downloadFolder.path))
						.resizable()
						.frame(width: 18, height: 18)
						.accessibilityHidden(true)
					Text(settings.downloadFolder.path(percentEncoded: false))
						.lineLimit(1)
						.truncationMode(.middle)
					Spacer()
					Button("Choose…") { choosesFolder = true }
				}
			}

			Toggle("Load one file after the other", isOn: $settings.queuesTransfers)
			Toggle("Remove finished transfers from the list", isOn: $settings.removesFinishedTransfers)
			Toggle("Warn before uploading files with resource forks", isOn: $settings.checksResourceForks)
			SettingsNote("Resource forks contain a part of some old files, which gets lost.")

			Picker("Show files as", selection: $settings.filesStyle) {
				Text("List").tag(FilesStyle.list)
				Text("Columns").tag(FilesStyle.columns)
			}
			.accessibilityLabel("Show files as")
			.fixedSize()
		}
		.fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
			if let url = try? result.get() {
				settings.downloadFolder = url
			}
		}
	}
}
