import SwiftUI

/// The trackers, how files are searched and shown, and the news.
struct AdvancedPage: View {
	@Bindable var config: ConfigModel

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

				ForEach(config.trackers) { tracker in
					let binding = $config.trackers[like: tracker]

					HStack {
						TextField("Tracker", text: binding.host, prompt: Text(verbatim: "tracker.example.com"))
							.labelsHidden()
							.accessibilityLabel("Tracker")
						CategoryBox(text: binding.category)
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

			Section("News") {
				SettingsToggle("Limit the number of entries", isOn: $config.limitsNews)
				SettingsField("Entries", text: $config.newsLimit)
					.disabled(!config.limitsNews)
			}
		}
		.formStyle(.grouped)
		.disabled(!config.isRead)
	}
}
