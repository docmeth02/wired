import SwiftUI

/// Asks what to import from Wired Classic.
struct ImportView: View {
	let model: AppModel
	let old: OldSettings

	@State private var parts: Set<OldSettings.Part>
	@State private var isImporting = false
	@Environment(\.dismiss) private var dismiss

	init(model: AppModel, old: OldSettings) {
		self.model = model
		self.old = old
		parts = Set(OldSettings.Part.allCases).subtracting([.passwords])
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text("Import from Wired Classic")
				.font(.headline)
			SettingsNote("Wired Classic keeps its settings. The bookmarks and trackers that you already have here stay, too.")

			VStack(alignment: .leading, spacing: 8) {
				toggle("Nick, picture and other settings", .settings)
				toggle("\(old.bookmarks.count) bookmarks", .bookmarks, isEmpty: old.bookmarks.isEmpty)
				toggle("Passwords of the bookmarks", .passwords, isEmpty: old.bookmarks.isEmpty || !parts.contains(.bookmarks))
					.padding(.leading, 20)
				SettingsNote("The passwords belong to Wired Classic, so macOS asks you to allow each of them.")
					.padding(.leading, 40)
				toggle("\(old.trackers.count) trackers", .trackers, isEmpty: old.trackers.isEmpty)
				toggle("\(old.certificates.count) trusted certificates", .certificates, isEmpty: old.certificates.isEmpty)
			}
			.disabled(isImporting)

			HStack {
				Spacer()

				if isImporting {
					LoadingView()
						.controlSize(.small)
				}

				Button("Don't Import", role: .cancel) { dismiss() }
					.keyboardShortcut(.cancelAction)
				Button("Import", action: startImport)
					.keyboardShortcut(.defaultAction)
					.disabled(parts.isEmpty)
			}
			.disabled(isImporting)
		}
		.padding(20)
		.frame(width: 440)
		.interactiveDismissDisabled(isImporting)
	}

	private func toggle(_ title: LocalizedStringKey, _ part: OldSettings.Part, isEmpty: Bool = false) -> some View {
		Toggle(title, isOn: Binding(get: { !isEmpty && parts.contains(part) }, set: { isOn in
			if isOn {
				parts.insert(part)
			} else {
				parts.remove(part)
			}
		}))
		.disabled(isEmpty)
	}

	private func startImport() {
		isImporting = true

		Task {
			await model.importSettings(old, parts: parts)
			dismiss()
		}
	}
}
