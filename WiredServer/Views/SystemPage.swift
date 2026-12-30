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

/// Goes back to a new server, wholly or in part.
struct ResetSection: View {
	let model: ServerModel

	var body: some View {
		Section {
			row("Restore Default Settings…", note: "For settings that are mixed up. The port and the folders stay as they are, and so does how long the server keeps chat, pictures and events.",
				.settings)
			row("Reset Accounts and Permissions…", note: "If nobody can log in as administrator any more, or if the privileges are mixed up. You choose a new password for “admin”.",
				.accounts)
			row("Reset Server…", note: "Also removes chat, boards, news, pictures and bans from the server. The port and the certificate stay as they are.", .server)
		} header: {
			Text("Reset")
		} footer: {
			SettingsNote("The shared files are never touched. Nothing is deleted: what is replaced goes to a folder in the data folder.")
		}
	}

	private func row(_ title: LocalizedStringKey, note: LocalizedStringKey, _ kind: ServerReset.Kind) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			// The dialogs would keep the button pressed.
			Button(title) { Task { model.reset(kind) } }
			SettingsNote(note)
		}
	}
}
