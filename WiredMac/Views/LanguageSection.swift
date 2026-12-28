import SwiftUI

// Shared with Wired Classic Server, so it must not use the model.

/// The language of the application, in its settings.
struct LanguageSection: View {
	let language: AppLanguage

	var body: some View {
		Section {
			Picker("Application Language", selection: Binding(get: { language.selection }, set: language.select)) {
				Text("System").tag(String?.none)
				Divider()

				ForEach(language.languages, id: \.self) {
					Text(verbatim: AppLanguage.name(of: $0)).tag(String?.some($0))
				}
			}
			.accessibilityLabel("Application Language")

			if language.needsRestart {
				LabeledContent {
					Button("Restart Application") { AppRestart.begin() }
				} label: {
					SettingsNote("The language changes when the application starts again.")
				}
			}
		}
		.onAppear(perform: language.reload)
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in language.reload() }
	}
}
