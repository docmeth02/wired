import SwiftUI
import UniformTypeIdentifiers

/// The name, port, banner, files, certificate and limits of the server.
struct GeneralPage: View {
	let model: ServerModel
	@Bindable var config: ConfigModel

	var body: some View {
		Form {
			LanguageSection(language: model.language)

			Group {
				Section {
					SettingsField("Name", text: $config.name)
					SettingsField("Description", text: $config.serverDescription)
					SettingsField("Port", text: $config.port)
					LabeledContent("Transfer port") {
						Text(config.transferPort)
							.monospacedDigit()
					}
					.accessibilityElement(children: .combine)
				}

				// The server only does that on the Mac and on Windows.
				#if !os(Linux)
				Section {
					SettingsToggle("Use Bonjour", isOn: $config.usesBonjour)
				} footer: {
					SettingsNote("Bonjour enabled servers automatically appear in all clients on the local network.")
				}
				#endif

				Section {
					LabeledContent("Banner") {
						VStack(alignment: .trailing) {
							ImageWell(image: config.banner) { image in
								if let image {
									config.setBanner(image)
								} else {
									config.clearBanner()
								}
							}
							.frame(width: 208, height: 40)

							HStack {
								Button("Set…", action: chooseBanner)
									.accessibilityLabel("Set Banner…")
								Button("Clear") { config.clearBanner() }
									.accessibilityLabel("Clear Banner")
							}
						}
					}
				} footer: {
					SettingsNote("Drop any image, max size 200x32")
				}

				Section("Files") {
					PathField("Files folder", label: String(localized: "Files folder"), path: $config.files)
					Button("Select…", action: chooseFiles)
						.accessibilityLabel("Select Files Folder…")
				}

				Section("Certificate") {
					certificate
					Button("Create") { config.replaceCertificate() }
						.accessibilityLabel("Create Certificate")
				}

				Section("Download Limits") {
					SettingsField("Downloads in total", text: $config.totalDownloads)
					SettingsField("Downloads per client", text: $config.clientDownloads)
					SettingsField("Total download speed in KB/s", text: $config.downloadSpeed, prompt: "No limit")
				}

				Section("Upload Limits") {
					SettingsField("Uploads in total", text: $config.totalUploads)
					SettingsField("Uploads per client", text: $config.clientUploads)
					SettingsField("Total upload speed in KB/s", text: $config.uploadSpeed, prompt: "No limit")
				}
			}
			.disabled(!config.isRead)
		}
		.formStyle(.grouped)
	}

	@ViewBuilder
	private var certificate: some View {
		switch config.certificate {
		case .valid(let description, let fingerprint):
			VStack(alignment: .leading, spacing: 4) {
				Label {
					Text(description)
				} icon: {
					Image(systemName: "checkmark.seal")
						.foregroundStyle(.green)
						.accessibilityHidden(true)
				}
				Text(fingerprint)
					.font(.caption.monospaced())
					.foregroundStyle(.secondary)
			}
			.textSelection(.enabled)
		case .unreadable:
			Label {
				Text("The certificate cannot be read")
			} icon: {
				Image(systemName: "exclamationmark.triangle")
					.foregroundStyle(.red)
					.accessibilityHidden(true)
			}
		case .missing:
			Label {
				Text("The server creates it when it starts")
			} icon: {
				Image(systemName: "info.circle")
					.accessibilityHidden(true)
			}
		}
	}

	private func chooseBanner() {
		let panel = NSOpenPanel()

		panel.allowedContentTypes = [.image]
		choose(panel) { url in
			NSImage(contentsOf: url).map(config.setBanner)
		}
	}

	private func chooseFiles() {
		let panel = NSOpenPanel()

		panel.canChooseDirectories = true
		panel.canChooseFiles = false
		panel.canCreateDirectories = true
		panel.directoryURL = URL(filePath: config.files)
		choose(panel) { config.files = $0.path }
	}
}
