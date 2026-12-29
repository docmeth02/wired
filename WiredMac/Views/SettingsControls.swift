import SwiftUI

// Shared with Wired Classic Server, so it must not use the model.

/// A setting that is on or off. VoiceOver doesn't get the title from the switches of a grouped form.
struct SettingsToggle: View {
	private let title: LocalizedStringKey
	@Binding private var isOn: Bool

	init(_ title: LocalizedStringKey, isOn: Binding<Bool>) {
		self.title = title
		_isOn = isOn
	}

	var body: some View {
		Toggle(title, isOn: $isOn)
			.accessibilityLabel(title)
	}
}

/// A text setting in a form.
struct SettingsField: View {
	private let title: LocalizedStringKey
	@Binding private var text: String
	private let prompt: LocalizedStringKey?

	init(_ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey? = nil) {
		self.title = title
		_text = text
		self.prompt = prompt
	}

	var body: some View {
		TextField(title, text: $text, prompt: prompt.map { Text($0) } ?? Text(verbatim: ""))
			.accessibilityLabel(title)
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
			.multilineTextAlignment(.leading)
	}
}
