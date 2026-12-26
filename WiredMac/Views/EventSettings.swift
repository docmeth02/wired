import SwiftUI

/// What happens at which event.
struct EventSettings: View {
	private static let soundFolders = [URL(filePath: "/System/Library/Sounds"), URL.libraryDirectory.appending(path: "Sounds")]

	@Bindable var settings: Settings

	/// The names of the sounds that `NSSound` finds.
	@State private var sounds: [String] = []

	var body: some View {
		Form {
			Section {
				Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
					GridRow {
						Text("Event")
						Text("Notify")
						Text("Dock")
							.help("Bounce the icon in the Dock")
						Text("Chat")
							.help("Show it in the chat")
						Text("Sound")
							.gridColumnAlignment(.trailing)
					}
					.fixedSize()
					.font(.callout)
					.foregroundStyle(.secondary)
					.accessibilityHidden(true)

					ForEach(EventKind.allCases, id: \.self) { event in
						Divider()
						row(event)
					}
				}
				.toggleStyle(.checkbox)
			} footer: {
				SettingsNote("There is no notification for what you are looking at.")
			}

			Section {
				SettingsToggle("Show new messages and broadcasts at once", isOn: $settings.opensMessages)
			}
		}
		.onAppear {
			sounds = Set(Self.soundFolders.flatMap { folder in
				(try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
			}.map { $0.deletingPathExtension().lastPathComponent }).sorted(using: .localizedStandard)
		}
	}

	private func row(_ event: EventKind) -> some View {
		GridRow {
			Text(event.title)
				.fixedSize()
				.frame(maxWidth: .infinity, alignment: .leading)
			Toggle("\(event.title): notify", isOn: $settings[event].notifies)
			Toggle("\(event.title): bounce in the Dock", isOn: $settings[event].bouncesInDock)

			if event.canBeShownInChat {
				Toggle("\(event.title): show in the chat", isOn: $settings[event].isShownInChat)
			} else {
				Color.clear
					.gridCellUnsizedAxes([.horizontal, .vertical])
			}

			Picker("\(event.title): sound", selection: sound(of: event)) {
				Text("No Sound").tag(String?.none)

				ForEach(names(with: settings[event].sound), id: \.self) { name in
					Text(name).tag(Optional(name))
				}
			}
			.frame(width: 130, alignment: .trailing)
		}
		.labelsHidden()
	}

	/// Lets the user hear the sound that was chosen.
	private func sound(of event: EventKind) -> Binding<String?> {
		Binding(get: { settings[event].sound }, set: { name in
			settings[event].sound = name
			name.flatMap { NSSound(named: $0) }?.play()
		})
	}

	private func names(with name: String?) -> [String] {
		sounds + [name].compactMap { $0 }.filter { !sounds.contains($0) }
	}
}
