import SwiftUI
import UniformTypeIdentifiers

/// The settings of a server for those who may change them, in the groups and with the names of Wired Server.
struct ServerSettingsView: View {
	private typealias Key = ServerSetting.Key

	private static let connectsTimes = ["0", "24", "48", "168", "720", "unlimited"]
	private static let indexTimes = ["0", "3600", "86400"]
	private static let registrations = ["invite", "approval", "open", "off"]

	let session: Session
	@Bindable var configuration: ServerConfiguration

	var body: some View {
		Group {
			if configuration.settings.isEmpty {
				if configuration.isLoading {
					LoadingView()
				} else {
					Text(session.isConnected ? "The server has sent no settings." : "Nothing is shown while you are not connected.")
						.foregroundStyle(.secondary)
				}
			} else {
				page
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.toolbar {
			ToolbarItem {
				Button("Reload", systemImage: "arrow.clockwise") { configuration.load() }
					.help("Load the settings again. Your changes stay.")
					.disabled(!configuration.canLoad)
			}
		}
		.onChange(of: configuration.canLoad, initial: true) { _, canLoad in
			if canLoad {
				configuration.load()
				session.loadBanner()
			}
		}
		.onChange(of: session.accounts.canList, initial: true) { session.accounts.loadIfNeeded() }
		.alert("Do you want to save these settings?", isPresented: isAsking, presenting: configuration.question) { _ in
			Button("Save", role: .destructive, action: configuration.saveAnyway)
			Button("Cancel", role: .cancel) {}
		} message: { consequences in
			Text(verbatim: consequences.joined(separator: "\n"))
		}
	}

	private var isAsking: Binding<Bool> {
		Binding(get: { configuration.question != nil }, set: { newValue in
			if !newValue {
				configuration.question = nil
			}
		})
	}

	private var page: some View {
		VStack(spacing: 0) {
			Form {
				general
				limits
				files
				users
				chat
				pictures
				news
				others
			}
			.formStyle(.grouped)
			.disabled(!configuration.canLoad || configuration.isSaving || configuration.isLocked)

			Divider()
			notice
			buttons
		}
	}

	/// Beside the buttons that don't work then, because the form can be scrolled to any place.
	@ViewBuilder
	private var notice: some View {
		if configuration.isLocked {
			HStack(spacing: 20) {
				ProblemText(configuration.file == .unwritable
					? String(localized: "The server can't write its file wired.conf, so nothing can be changed here. Whoever runs the server has to allow it to write this file and its folder.")
					: String(localized: "The file wired.conf was changed on the server and is not loaded yet, or it has an error. Until then, nothing can be changed here. Whoever runs the server has to check the file and reload it, for example with “wiredctl reload”."))
					// Or the height that it needs in the narrowest column would enlarge the window.
					.frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
				Button("Check Again", action: configuration.load)
					.disabled(!configuration.canLoad || configuration.isLoading)
					.fixedSize()
			}
			.padding(.horizontal, 24)
			.padding(.top, 12)
		}
	}

	private var buttons: some View {
		HStack {
			Spacer()

			if configuration.isSaving {
				LoadingView()
					.controlSize(.small)
			}

			Button("Cancel", role: .cancel, action: configuration.revert)
				.keyboardShortcut(.cancelAction)
				.help("Discard your changes")
				.disabled(configuration.isSaving || !configuration.hasChanges)
			Button("Save", action: configuration.save)
				.buttonStyle(.borderedProminent)
				.keyboardShortcut("s", modifiers: .command)
				.disabled(!configuration.canSave)
		}
		.padding(.horizontal, 24)
		.padding(.vertical, 12)
	}

	// MARK: - Sections

	@ViewBuilder
	private var general: some View {
		section(nil, [.name, .description]) {
			field("Name", .name)
			field("Description", .description)
		}

		if configuration.setting(.banner) != nil {
			Section {
				LabeledContent("Banner") {
					BannerEditor(session: session, configuration: configuration)
				}
				.modifier(Remarks(configuration: configuration, key: .banner))
			} footer: {
				SettingsNote("Drop any image, max size 200x32")
			}
		}
	}

	@ViewBuilder
	private var limits: some View {
		section("Download Limits", [.totalDownloads, .clientDownloads, .downloadSpeed]) {
			field("Downloads in total", .totalDownloads, prompt: "No limit")
			field("Downloads per client", .clientDownloads, prompt: "No limit")
			field("Total download speed in KB/s", .downloadSpeed, prompt: "No limit")
		}

		section("Upload Limits", [.totalUploads, .clientUploads, .uploadSpeed]) {
			field("Uploads in total", .totalUploads, prompt: "No limit")
			field("Uploads per client", .clientUploads, prompt: "No limit")
			field("Total upload speed in KB/s", .uploadSpeed, prompt: "No limit")
		}
	}

	private var files: some View {
		section("Files", [.indexTime]) {
			picker("Index", .indexTime, choices: Self.indexTimes) { time in
				switch time {
				case "0": String(localized: "manually")
				case "3600": String(localized: "every hour")
				case "86400": String(localized: "every day")
				default: ServerSetting.duration(ofSeconds: time)
				}
			}
		}
	}

	@ViewBuilder
	private var users: some View {
		section("Users", [.idleTime, .banTime, .connectsTime]) {
			field("Minutes until users are idle", .idleTime)
			field("Minutes that a ban lasts", .banTime)
			picker("Keep logins", .connectsTime, choices: Self.connectsTimes, name: ServerSetting.duration(ofHours:))

			if configuration.setting(.connectsTime) != nil {
				SettingsNote("New clients show who has logged in and when, without addresses. Members can hide themselves.")
			}
		}

		section("New Accounts", [.newAccountsGroup, .newAccounts]) {
			if session.accounts.canList {
				picker("Group", .newAccountsGroup, choices: [""] + session.accounts.groups) { group in
					group.isEmpty ? String(localized: "None") : group.printableLine
				}
			} else {
				field("Group", .newAccountsGroup, prompt: "None")
			}

			picker("Users can create an account", .newAccounts, choices: Self.registrations, isUsed: hasNewAccountsGroup) { mode in
				switch mode {
				case "invite": String(localized: "With an invitation code")
				case "approval": String(localized: "With an approval or a code")
				case "open": String(localized: "Without a code")
				case "off": String(localized: "Never")
				default: mode.printableLine
				}
			}
			SettingsNote("Users of new clients can create an account, which gets the privileges and rights of this group. Without a group, nobody can.")
		}
	}

	private var hasNewAccountsGroup: Bool {
		configuration.setting(.newAccountsGroup) == nil || !configuration.text(.newAccountsGroup).isEmpty
	}

	private var chat: some View {
		section("Chat", [.historyTime, .historySize]) {
			toggle("Store the public chat", .historyTime)

			field("Days", .historyTime, isUsed: configuration.isOn(.historyTime))
			field("Size in MB", .historySize, isUsed: configuration.isOn(.historyTime))

			SettingsNote("New clients can show what was said before the login. What users of older clients say is stored as well, so tell everybody about it.")
		}
	}

	private var pictures: some View {
		section("Pictures", [.pictures, .pictureSize, .messagePictures, .pictureSpace, .attachments]) {
			toggle("Users of new clients can send pictures", .pictures)

			field("Size of a picture in MB", .pictureSize, isUsed: configuration.isOn(.pictures))
			field("Pictures in a message", .messagePictures, isUsed: configuration.isOn(.pictures))
			toggle("Limit the size of all pictures", .pictureSpace)
				.disabled(!configuration.isOn(.pictures))
			field("Size of all pictures in MB", .pictureSpace, isUsed: configuration.isOn(.pictures) && configuration.isOn(.pictureSpace))
			SettingsNote("When they need more space, the oldest pictures are deleted. The messages stay.")
			toggle("Put public pictures into the files folder", .attachments)
			SettingsNote("Users of older clients can download them there. Everybody who can see the files can see these pictures.")
		}
	}

	private var news: some View {
		section("News", [.newsLimit]) {
			toggle("Limit the number of entries", .newsLimit)
			field("Entries", .newsLimit, isUsed: configuration.isOn(.newsLimit))
		}
	}

	@ViewBuilder
	private var others: some View {
		if !configuration.others.isEmpty {
			Section("Only on the Server") {
				SettingsNote("These settings can only be changed in the file wired.conf or in Wired Server. A wrong value could lock out everybody, show something that is hidden, or weaken the encryption.")

				ForEach(configuration.others, id: \.name) { setting in
					LabeledContent {
						Text(verbatim: setting.valueDescription)
							.multilineTextAlignment(.trailing)
							.lineLimit(4)
							.help(setting.valueDescription)
					} label: {
						Text(verbatim: setting.title)
					}
					.accessibilityElement(children: .combine)
				}
			}
		}
	}

	// MARK: - Controls

	@ViewBuilder
	private func section<Content: View>(_ title: LocalizedStringKey?, _ keys: [Key], @ViewBuilder content: () -> Content) -> some View {
		if keys.contains(where: { configuration.setting($0) != nil }) {
			Section {
				content()
			} header: {
				title.map { Text($0) }
			}
		}
	}

	/// Without a use at the moment, only the text can't be edited, but what is said about it can still be used.
	@ViewBuilder
	private func field(_ title: LocalizedStringKey, _ key: Key, prompt: LocalizedStringKey? = nil, isUsed: Bool = true) -> some View {
		if configuration.setting(key) != nil {
			SettingsField(title, text: Binding(get: { configuration.text(key) }, set: { configuration.setText($0, for: key) }), prompt: prompt)
				.disabled(!isUsed)
				.modifier(Remarks(configuration: configuration, key: key))
		}
	}

	/// Switches a setting on that is shown in a field below, or one that is only on or off.
	@ViewBuilder
	private func toggle(_ title: LocalizedStringKey, _ key: Key) -> some View {
		if let setting = configuration.setting(key) {
			let toggle = SettingsToggle(title, isOn: Binding(get: { configuration.isOn(key) }, set: { configuration.setOn($0, for: key) }))

			if case .flag = setting.key?.format {
				toggle.modifier(Remarks(configuration: configuration, key: key))
			} else {
				toggle.disabled(setting.isFixed)
			}
		}
	}

	/// Shows the value of the server and that of the user as well if they are none of the usual ones.
	@ViewBuilder
	private func picker(_ title: LocalizedStringKey, _ key: Key, choices: [String], isUsed: Bool = true, name: @escaping (String) -> String) -> some View {
		if let setting = configuration.setting(key) {
			let text = configuration.text(key)
			let others = Set([setting.value, text]).subtracting(choices).sorted()

			Picker(title, selection: Binding(get: { text }, set: { configuration.setText($0, for: key) })) {
				ForEach(others + choices, id: \.self) { choice in
					Text(verbatim: name(choice)).tag(choice)
				}
			}
			.accessibilityLabel(title)
			.disabled(!isUsed)
			.modifier(Remarks(configuration: configuration, key: key))
		}
	}
}

/// What is to be said about a single setting, below it: why the server doesn't take it, or that somebody else has changed it.
private struct Remarks: ViewModifier {
	let configuration: ServerConfiguration
	let key: ServerSetting.Key

	func body(content: Content) -> some View {
		let isFixed = configuration.setting(key)?.isFixed == true

		content
			.disabled(isFixed)
			.accessibilityHint(Text(verbatim: remark ?? ""))

		if isFixed {
			SettingsNote("This can only be changed on the server itself.")
		}

		ProblemText(configuration.problem(key))

		if configuration.changedByOthers.contains(key) {
			HStack {
				ProblemText(String(localized: "Somebody else has changed this meanwhile."))
				Spacer()
				Button("Use the Other Value") { configuration.revert(key) }
			}
		}
	}

	private var remark: String? {
		configuration.problem(key) ?? (configuration.changedByOthers.contains(key) ? String(localized: "Somebody else has changed this meanwhile.") : nil)
	}
}

/// Shows the banner of the server, or the one that the user has chosen instead.
private struct BannerEditor: View {
	let session: Session
	let configuration: ServerConfiguration

	var body: some View {
		VStack(alignment: .trailing) {
			ImageWell(image: image) { image in
				if let image {
					configuration.setBanner(image)
				} else {
					configuration.removeBanner()
				}
			}
			.frame(width: 208, height: 40)

			HStack {
				Button("Set…", action: choose)
					.accessibilityLabel("Set Banner…")
				Button("Clear", action: configuration.removeBanner)
					.accessibilityLabel("Clear Banner")
			}
		}
	}

	private var image: NSImage? {
		switch configuration.bannerChange {
		case .unchanged: session.banner.map { NSImage(cgImage: $0, size: .zero) }
		case .new(let data): NSImage(data: data)
		case .removed: nil
		}
	}

	private func choose() {
		guard let window = NSApp.keyWindow else { return }

		let panel = NSOpenPanel()

		panel.allowedContentTypes = [.image]
		panel.beginSheetModal(for: window) { response in
			if response == .OK, let image = panel.url.flatMap(NSImage.init(contentsOf:)) {
				configuration.setBanner(image)
			}
		}
	}
}
