import SwiftUI
import WiredServerModel

/// Starting at login, the data folder, the log, old clients, backups and resets.
struct SystemPage: View {
	let model: ServerModel
	@Bindable var config: ConfigModel

	var body: some View {
		Form {
			Group {
				Section {
					SettingsToggle("Start automatically at login",
						isOn: Binding(get: { config.startsAtLogin }, set: { value in Task { config.setStartsAtLogin(value) } }))
				} footer: {
					SettingsNote("The server keeps running when you quit this application. It runs with your rights: it can only share files that you can open yourself.")
				}

				Section {
					let folder = (WCDataPath() as NSString).abbreviatingWithTildeInPath

					LabeledContent("Data folder") {
						Text(folder)
							.textSelection(.enabled)
					}
					.accessibilityElement(children: .combine)
					// On macOS 14, text that can be selected would leave the element without any.
					.accessibilityLabel(Text("Data folder") + Text(verbatim: ", \(folder)"))
					Button("Show in Finder") { model.showDataFolder() }
				}

				Section("Log") {
					PathField("Log file", label: String(localized: "Log file"), path: $config.logFile)
					Button("Select…", action: chooseLogFile)
						.accessibilityLabel("Select Log File…")
					SettingsToggle("Limit the number of lines", isOn: $config.limitsLog)
					SettingsField("Lines", text: $config.logLines)
						.disabled(!config.limitsLog)
				}

				Section("Old Clients") {
					SettingsToggle("Let old clients connect (TLS 1.0 and 1.1)", isOn: $config.allowsLegacyTLS)
					SettingsNote("For clients that know nothing newer, such as those from 2011. Their encryption is outdated and they don't check the certificate, so somebody between client and server can steal logins, also those of administrators, and then control the server. Use it only for people who can't use a newer client.")
				}
			}
			.disabled(!config.isRead)

			// Also for settings that can't be read.
			BackupSection(model: model)
			ResetSection(model: model)
		}
		.formStyle(.grouped)
	}

	private func chooseLogFile() {
		let panel = NSSavePanel()
		let url = URL(filePath: WCExpandWiredPath(config.logFile))

		panel.directoryURL = url.deletingLastPathComponent()
		panel.nameFieldStringValue = url.lastPathComponent
		choose(panel) { config.logFile = $0.path }
	}
}
