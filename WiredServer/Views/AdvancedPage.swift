import SwiftUI

/// The trackers, how files are searched and shown, the addresses of users, new accounts, the stored chat, pictures, and the news.
struct AdvancedPage: View {
	@Bindable var config: ConfigModel
	let accounts: AccountsModel

	var body: some View {
		Form {
			Section {
				SettingsToggle("Register with trackers", isOn: $config.registersWithTrackers)
				SettingsField("Server URL", text: $config.url)
				Picker("Bandwidth", selection: $config.bandwidth) {
					// Another program may have set a value that is not in the list.
					if config.bandwidth == nil {
						Text(verbatim: "").tag(Int?.none)
					}

					ForEach(ConfigModel.bandwidths, id: \.value) { bandwidth in
						Text(bandwidth.name).tag(Int?.some(bandwidth.value))
					}
				}
				.accessibilityLabel("Bandwidth")
			} footer: {
				SettingsNote("Server URL should be your real, external address. Needed for trackers.")
			}

			Section("Trackers") {
				if config.trackers.isEmpty {
					Text("No trackers")
						.foregroundStyle(.secondary)
				}

				ForEach($config.trackers) { $tracker in
					HStack {
						TextField("Tracker", text: $tracker.host, prompt: Text(verbatim: "tracker.example.com"))
							.labelsHidden()
							.accessibilityLabel("Tracker")
						CategoryBox(text: $tracker.category)
							.frame(width: 190)
						Button("Remove Tracker", systemImage: "minus.circle") {
							config.trackers.removeAll { $0.id == tracker.id }
						}
						.labelStyle(.iconOnly)
						.buttonStyle(.borderless)
						.help("Remove Tracker")
					}
				}

				Button("Add Tracker") { config.trackers.append(ConfigModel.Tracker(url: "wiredtracker:///")) }
			}

			Section {
				Picker("Search", selection: $config.searchesIndex) {
					Text("Live").tag(false)
					Text("Indexed").tag(true)
				}
				.pickerStyle(.segmented)
				.accessibilityLabel("Search")
				Picker("Index", selection: $config.index) {
					Text("disabled").tag(ConfigModel.IndexSchedule.disabled)
					Text("manually").tag(ConfigModel.IndexSchedule.manually)
					Text("every hour").tag(ConfigModel.IndexSchedule.hourly)
					Text("every day").tag(ConfigModel.IndexSchedule.daily)
				}
				.accessibilityLabel("Index")
				SettingsToggle("Show invisible files", isOn: $config.showsInvisibleFiles)
				SettingsToggle("Show dot files", isOn: $config.showsDotFiles)
			} header: {
				Text("Files")
			} footer: {
				SettingsNote("Indexed searches are faster than live, but the index must be kept updated. Depending on the number of files, an update can be resource intensive.")
			}

			Section("Users") {
				SettingsToggle("Everybody can see the addresses of others", isOn: $config.showsAddresses)
				SettingsNote("Otherwise only accounts with the privilege to get info about users see IP addresses and host names. Clients from 2011 need them to recognize users that they ignore.")
				Picker("Keep logins", selection: $config.connectsTime) {
					Text("Never").tag(ConfigModel.ConnectsTime.off)

					ForEach(connectsTimes, id: \.self) { time in
						name(of: time).tag(time)
					}
				}
				.accessibilityLabel("Keep logins")
				SettingsNote("New clients show who has logged in and when, without addresses. Members can hide themselves.")
			}

			Section("New Accounts") {
				Picker("Group", selection: $config.newAccountsGroup) {
					Text("None").tag("")

					ForEach(groups, id: \.self) { group in
						Text(group).tag(group)
					}
				}
				.accessibilityLabel("Group")

				if !hasNewAccountsGroup {
					if config.newAccountsGroup.isEmpty {
						SettingsNote("Without a group, nobody can create an account or an invitation code.")
					} else {
						SettingsNote("The group “\(config.newAccountsGroup)” doesn't exist. Without it, nobody can create an account or an invitation code.")
					}

					Button(accounts.groupNames.contains(AccountsModel.membersGroup) ? "Use “\(AccountsModel.membersGroup)” Group"
						: "Create “\(AccountsModel.membersGroup)” Group") { accounts.useMembersGroup() }
				}

				Picker("Users can create an account", selection: $config.registration) {
					Text("With an invitation code").tag(ConfigModel.Registration.invite)
					Text("With an approval or a code").tag(ConfigModel.Registration.approval)
					Text("Without a code").tag(ConfigModel.Registration.open)
					Text("Never").tag(ConfigModel.Registration.off)
				}
				.accessibilityLabel("Users can create an account")
				.disabled(!hasNewAccountsGroup)
				SettingsNote("Users of new clients can create an account, which gets the privileges and rights of this group.")
			}

			Section("Chat") {
				SettingsToggle("Store the public chat", isOn: $config.storesChat)
				SettingsField("Days", text: $config.chatDays)
					.disabled(!config.storesChat)
				SettingsField("Size in MB", text: $config.chatSize)
					.disabled(!config.storesChat)
				SettingsNote("New clients can show what was said before the login. What users of older clients say is stored as well, so tell everybody about it.")
			}

			PicturesSection(config: config)

			Section("News") {
				SettingsToggle("Limit the number of entries", isOn: $config.limitsNews)
				SettingsField("Entries", text: $config.newsLimit)
					.disabled(!config.limitsNews)
			}
		}
		.formStyle(.grouped)
		.disabled(!config.isRead)
	}

	/// Another program may have set one that is not in the list.
	private var connectsTimes: [ConfigModel.ConnectsTime] {
		let choices = ConfigModel.ConnectsTime.choices

		return config.connectsTime == .off || choices.contains(config.connectsTime) ? choices : [config.connectsTime] + choices
	}

	private func name(of time: ConfigModel.ConnectsTime) -> Text {
		guard case .hours(let hours) = time else { return Text("Forever") }

		let units: Set<Duration.UnitsFormatStyle.Unit> = hours < 72 ? [.hours] : [.days, .hours]

		return Text(Duration.seconds(hours * 3600), format: .units(allowed: units, width: .wide))
	}

	private var hasNewAccountsGroup: Bool {
		accounts.groupNames.contains(config.newAccountsGroup)
	}

	/// The one that is set may be missing.
	private var groups: [String] {
		config.newAccountsGroup.isEmpty || hasNewAccountsGroup ? accounts.groupNames : accounts.groupNames + [config.newAccountsGroup]
	}
}

/// Who can send pictures, and how much space they get.
struct PicturesSection: View {
	@Bindable var config: ConfigModel

	var body: some View {
		Section("Pictures") {
			SettingsToggle("Users of new clients can send pictures", isOn: $config.allowsPictures)

			Group {
				SettingsField("Size of a picture in MB", text: $config.pictureSize)
				SettingsField("Pictures in a message", text: $config.messagePictures)
				SettingsToggle("Limit the size of all pictures", isOn: $config.limitsPictures)
				SettingsField("Size of all pictures in MB", text: $config.pictureSpace)
					.disabled(!config.limitsPictures)
			}
			.disabled(!config.allowsPictures)
			SettingsNote("When they need more space, the oldest pictures are deleted. The messages stay.")
			SettingsToggle("Put public pictures into the files folder", isOn: $config.addsPicturesToFiles)
			SettingsNote("Users of older clients can download them there. Everybody who can see the files can see these pictures.")
		}
	}
}
