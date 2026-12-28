import SwiftUI

struct ChatSettings: View {
	@Bindable var settings: Settings
	let edits: UnfinishedEdits

	@State private var editedRule: IgnoreRule?

	var body: some View {
		Form {
			look
			times
			highlights
			pictures
			ignoredUsers
		}
	}

	private var look: some View {
		Section {
			Picker("Font", selection: $settings.chatAppearance.fontName) {
				Text("System").tag(String?.none)
				Divider()

				ForEach(fontNames, id: \.self) { name in
					Text(NSFont(name: name, size: 12)?.displayName ?? name).tag(Optional(name))
				}
			}
			.accessibilityLabel("Font")

			LabeledContent("Text size") {
				HStack {
					Text("\(settings.chatAppearance.textSize.formatted()) pt")
						.monospacedDigit()
						.accessibilityHidden(true)
					Stepper("Text size", value: $settings.chatAppearance.textSize, in: ChatAppearance.textSizes)
						.labelsHidden()
						.accessibilityLabel("Text size")
						.accessibilityValue("\(settings.chatAppearance.textSize.formatted()) pt")
				}
			}

			OptionalColor(color: $settings.chatAppearance.textColor, title: "Text color", initial: .textColor)
			OptionalColor(color: $settings.chatAppearance.backgroundColor, title: "Background", initial: .textBackgroundColor)

			Picker("Layout", selection: $settings.chatAppearance.isCompact) {
				Text("With Pictures").tag(false)
				Text("Compact").tag(true)
			}
			.accessibilityLabel("Layout")
		}
	}

	/// The families, and the font in use if it is another one.
	private var fontNames: [String] {
		let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

		return families + [settings.chatAppearance.fontName].compactMap { $0 }.filter { !families.contains($0) }
	}

	private var times: some View {
		Section {
			SettingsToggle("Show the time of each line in the compact layout", isOn: $settings.chatOptions.showsTimes)
				.disabled(!settings.chatAppearance.isCompact)

			LabeledContent("Show the time after a pause of") {
				HStack {
					if let minutes = settings.chatOptions.pauseMinutes {
						Text("\(minutes) minutes")
							.monospacedDigit()
							.accessibilityHidden(true)
						Stepper("Show the time after a pause of", value: Binding(get: { minutes }, set: { settings.chatOptions.pauseMinutes = $0 }),
							in: ChatOptions.pauses)
							.accessibilityLabel("Show the time after a pause of")
							.accessibilityValue("\(minutes) minutes")
					}

					Toggle("Show the time after a pause of", isOn: Binding(
						get: { settings.chatOptions.pauseMinutes != nil }, set: { settings.chatOptions.pauseMinutes = $0 ? 5 : nil }))
						.toggleStyle(.switch)
						.accessibilityLabel("Show the time after a pause of")
						.controlSize(.mini)
				}
				.labelsHidden()
			}

			SettingsToggle("Show smileys as pictures", isOn: $settings.chatOptions.showsSmileys)
			SettingsToggle("Replace emoji names such as :smile:", isOn: $settings.replacesEmojiNames)
		}
	}

	private var pictures: some View {
		Section {
			Picker("Load pictures", selection: $settings.pictureOptions.loading) {
				Text("After a Click").tag(PictureOptions.Loading.onClick)
				Text("Up to \(PictureOptions.Loading.maximumBytes.formatted(.byteCount(style: .file)))").tag(PictureOptions.Loading.small)
				Text("Always").tag(PictureOptions.Loading.always)
			}
			.accessibilityLabel("Load pictures")

			Picker("Play animated pictures", selection: $settings.pictureOptions.motion) {
				Text("Always").tag(PictureOptions.Motion.always)
				Text("Once").tag(PictureOptions.Motion.once)
				Text("Under the Pointer").tag(PictureOptions.Motion.onHover)
				Text("After a Click").tag(PictureOptions.Motion.onClick)
			}
			.accessibilityLabel("Play animated pictures")

			SettingsToggle("Remove place, time, camera and file name from pictures that you send", isOn: $settings.pictureOptions.removesDetails)
		} header: {
			Text("Pictures")
		} footer: {
			SettingsNote("If the system reduces motion, animated pictures only play when you want it.")
		}
	}

	private var highlights: some View {
		Section {
			ForEach(settings.chatOptions.highlights) { highlight in
				let binding = $settings.chatOptions.highlights[like: highlight]

				HStack {
					DeferredField(title: "Word", value: binding.text, prompt: Text("Word"), edits: edits)
						.textFieldStyle(.roundedBorder)
					ColorPicker("Color", selection: binding.color.cgColor, supportsOpacity: false)
						.accessibilityLabel("Color")
					Button("Remove", systemImage: "minus.circle") {
						settings.chatOptions.highlights.removeAll { $0.id == highlight.id }
					}
					.labelStyle(.iconOnly)
					.buttonStyle(.borderless)
					.help("Remove")
				}
				.labelsHidden()
			}

			Button("Add Word") {
				settings.chatOptions.highlights.append(Highlight(text: "", color: ChatAppearance.Color(red: 0.85, green: 0.35, blue: 0)))
			}
		} header: {
			Text("Highlighted Words")
		} footer: {
			SettingsNote("Chat with these words can have a notification and a sound of its own.")
		}
	}

	private var ignoredUsers: some View {
		Section {
			ForEach(Array(settings.ignoredUsers.enumerated()), id: \.offset) { _, user in
				HStack {
					Text(user.description)
						.lineLimit(4)
						.help(user.description)
					Spacer()
					Button("Edit…") { editedRule = IgnoreRule(original: user) }
						.fixedSize()
					Button("Stop Ignoring") { settings.replace(user, with: nil) }
						.fixedSize()
				}
			}

			Button("Ignore User…") { editedRule = IgnoreRule(original: nil) }
		} header: {
			Text("Ignored Users")
		} footer: {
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
		SheetFrame(original == nil ? "Ignore User" : "Edit Ignored User") {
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
		} buttons: {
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
		LabeledContent(title) {
			HStack {
				if color != nil {
					ColorPicker(title, selection: Binding(get: { (color ?? ChatAppearance.Color(initial)).cgColor }, set: { color?.cgColor = $0 }),
						supportsOpacity: false)
						.accessibilityLabel(title)
				}

				Picker(title, selection: Binding(get: { color != nil }, set: { color = $0 ? ChatAppearance.Color(initial) : nil })) {
					Text("Like the System").tag(false)
					Text("Own Color").tag(true)
				}
				.fixedSize()
				.accessibilityLabel(title)
			}
			.labelsHidden()
		}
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
