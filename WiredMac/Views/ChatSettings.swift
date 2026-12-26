import SwiftUI

struct ChatSettings: View {
	@Bindable var settings: Settings

	@State private var editedRule: IgnoreRule?

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 14) {
				look
				Divider()
				times
				Toggle("Show smileys as pictures", isOn: $settings.chatOptions.showsSmileys)
				Divider()
				highlights
				Divider()
				ignoredUsers
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(.trailing, 4)
		}
		.scrollBounceBehavior(.basedOnSize)
	}

	private var look: some View {
		Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
			GridRow {
				Text("Font")

				HStack {
					Picker("Font", selection: $settings.chatAppearance.fontName) {
						Text("System").tag(String?.none)
						Divider()

						ForEach(fontNames, id: \.self) { name in
							Text(NSFont(name: name, size: 12)?.displayName ?? name).tag(Optional(name))
						}
					}
					.frame(width: 200)

					Text("\(settings.chatAppearance.textSize.formatted()) pt")
						.monospacedDigit()
						.fixedSize()
						.accessibilityHidden(true)
					Stepper("Text size", value: $settings.chatAppearance.textSize, in: ChatAppearance.textSizes)
						.accessibilityValue("\(settings.chatAppearance.textSize.formatted()) pt")
				}
			}

			GridRow {
				Text("Text color")
				OptionalColor(color: $settings.chatAppearance.textColor, title: "Text color", initial: .textColor)
			}

			GridRow {
				Text("Background")
				OptionalColor(color: $settings.chatAppearance.backgroundColor, title: "Background", initial: .textBackgroundColor)
			}

			GridRow {
				Text("Layout")

				Picker("Layout", selection: $settings.chatAppearance.isCompact) {
					Text("With Pictures").tag(false)
					Text("Compact").tag(true)
				}
				.fixedSize()
			}
		}
		.labelsHidden()
	}

	/// The families, and the font in use if it is another one.
	private var fontNames: [String] {
		let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

		return families + [settings.chatAppearance.fontName].compactMap { $0 }.filter { !families.contains($0) }
	}

	private var times: some View {
		VStack(alignment: .leading, spacing: 10) {
			Toggle("Show the time of each line in the compact layout", isOn: $settings.chatOptions.showsTimes)
				.disabled(!settings.chatAppearance.isCompact)

			HStack {
				Toggle("Show the time after a pause of", isOn: Binding(
					get: { settings.chatOptions.pauseMinutes != nil }, set: { settings.chatOptions.pauseMinutes = $0 ? 5 : nil }))

				Stepper(value: Binding(get: { settings.chatOptions.pauseMinutes ?? 5 }, set: { settings.chatOptions.pauseMinutes = $0 }), in: ChatOptions.pauses) {
					Text("\(settings.chatOptions.pauseMinutes ?? 5) minutes")
						.monospacedDigit()
				}
				.accessibilityLabel("Show the time after a pause of")
				.accessibilityValue("\(settings.chatOptions.pauseMinutes ?? 5) minutes")
				.disabled(settings.chatOptions.pauseMinutes == nil)
			}
		}
	}

	private var highlights: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Highlighted Words")
				.fontWeight(.semibold)

			ForEach(settings.chatOptions.highlights) { highlight in
				let binding = $settings.chatOptions.highlights[like: highlight]

				HStack {
					TextField("Word", text: binding.text, prompt: Text("Word"))
						.accessibilityLabel("Word")
						.textFieldStyle(.roundedBorder)
						.frame(width: 220)
					ColorPicker("Color", selection: binding.color.cgColor, supportsOpacity: false)
						.labelsHidden()
					Button("Remove", systemImage: "minus.circle") {
						settings.chatOptions.highlights.removeAll { $0.id == highlight.id }
					}
					.labelStyle(.iconOnly)
					.buttonStyle(.borderless)
					.help("Remove")
				}
			}

			Button("Add Word") {
				settings.chatOptions.highlights.append(Highlight(text: "", color: ChatAppearance.Color(red: 0.85, green: 0.35, blue: 0)))
			}
			SettingsNote("Chat with these words can have a notification and a sound of its own.")
		}
	}

	private var ignoredUsers: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Ignored Users")
				.fontWeight(.semibold)

			ForEach(Array(settings.ignoredUsers.enumerated()), id: \.offset) { _, user in
				HStack {
					Text(user.description)
						.lineLimit(1)
					Spacer()
					Button("Edit…") { editedRule = IgnoreRule(original: user) }
					Button("Stop Ignoring") { settings.replace(user, with: nil) }
				}
			}

			Button("Ignore User…") { editedRule = IgnoreRule(original: nil) }
			SettingsNote("You can also choose Ignore in the menu of a user. Their chat and messages are not shown.")
		}
		.sheet(item: $editedRule) { IgnoreRuleForm(settings: settings, rule: $0) }
	}
}

private struct IgnoreRule: Identifiable {
	let id = UUID()
	/// `nil` for a new one.
	var original: IgnoredUser?
}

/// Edits whom to ignore. Nothing changes before the user is done, as a part of a name can fit others.
struct IgnoreRuleForm: View {
	private let settings: Settings
	private let original: IgnoredUser?

	@State private var user: IgnoredUser
	@Environment(\.dismiss) private var dismiss

	fileprivate init(settings: Settings, rule: IgnoreRule) {
		self.init(settings: settings, original: rule.original)
	}

	init(settings: Settings, original: IgnoredUser?) {
		self.settings = settings
		self.original = original
		user = original ?? IgnoredUser(nick: "", login: "", address: "")
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text(original == nil ? "Ignore User" : "Edit Ignored User")
				.font(.headline)

			LabeledField("Nick") {
				TextField("Nick", text: $user.nick, prompt: Text("Any"))
					.accessibilityLabel("Nick")
					.focusedOnOpening()
			}

			LabeledField("Login") {
				TextField("Login", text: $user.login, prompt: Text("Any"))
					.accessibilityLabel("Login")
			}

			LabeledField("Address") {
				TextField("Address", text: $user.address, prompt: Text("Any"))
					.accessibilityLabel("Address")
			}
			SettingsNote("A user is ignored if all fields fit that are not empty.")

			HStack {
				Spacer()
				Button("Cancel", role: .cancel) { dismiss() }
					.keyboardShortcut(.cancelAction)
				Button("Save") {
					settings.replace(original, with: user.trimmed)
					dismiss()
				}
				.keyboardShortcut(.defaultAction)
				.disabled(user.trimmed.isEmpty)
			}
		}
		.textFieldStyle(.roundedBorder)
		.padding(20)
		.frame(width: 340)
	}
}

extension Settings {
	/// Changes, adds or removes a rule. The list may have changed since it was shown.
	func replace(_ old: IgnoredUser?, with new: IgnoredUser?) {
		var users = ignoredUsers
		let index = old.flatMap(users.firstIndex) ?? users.endIndex

		if index < users.endIndex {
			users.remove(at: index)
		}

		if let new, !new.isEmpty, !users.contains(new) {
			users.insert(new, at: index)
		}

		ignoredUsers = users
	}
}

private extension IgnoredUser {
	var description: String {
		let fields = [(nick, String(localized: "Nick")), (login, String(localized: "Login")), (address, String(localized: "Address"))]

		return fields.filter { !$0.0.isEmpty }.map { String(localized: "\($0.1): \($0.0.printableLine)") }.joined(separator: " · ")
	}

	var trimmed: Self {
		func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

		return Self(nick: trim(nick), login: trim(login), address: trim(address))
	}
}

/// A colour that can follow the system.
private struct OptionalColor: View {
	@Binding var color: ChatAppearance.Color?
	let title: LocalizedStringKey
	/// The colour with which the choice begins.
	let initial: NSColor

	var body: some View {
		HStack {
			Picker(title, selection: Binding(get: { color != nil }, set: { color = $0 ? ChatAppearance.Color(initial) : nil })) {
				Text("Like the System").tag(false)
				Text("Own Color").tag(true)
			}
			.fixedSize()

			if color != nil {
				ColorPicker(title, selection: Binding(get: { (color ?? ChatAppearance.Color(initial)).cgColor }, set: { color?.cgColor = $0 }),
					supportsOpacity: false)
			}
		}
		.labelsHidden()
	}
}

extension ChatAppearance.Color {
	init(_ color: NSColor) {
		let color = color.usingColorSpace(.sRGB) ?? .black

		self = Self(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent).valid
	}

	var cgColor: CGColor {
		get { NSColor(self).cgColor }
		set {
			if let color = NSColor(cgColor: newValue) {
				self = Self(color)
			}
		}
	}
}
