import SwiftUI

struct ChatSettings: View {
	@Bindable var settings: Settings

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
					Stepper("Text size", value: $settings.chatAppearance.textSize, in: 9...36)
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
					Text("With pictures").tag(false)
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

				Stepper(value: Binding(get: { settings.chatOptions.pauseMinutes ?? 5 }, set: { settings.chatOptions.pauseMinutes = $0 }), in: 1...120) {
					Text("\(settings.chatOptions.pauseMinutes ?? 5) minutes")
						.monospacedDigit()
				}
				.disabled(settings.chatOptions.pauseMinutes == nil)
			}
		}
	}

	private var highlights: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Highlighted words")
				.fontWeight(.semibold)

			ForEach($settings.chatOptions.highlights) { $highlight in
				HStack {
					TextField("Word", text: $highlight.text, prompt: Text("Word"))
						.textFieldStyle(.roundedBorder)
						.frame(width: 220)
					ColorPicker("Color", selection: $highlight.color.cgColor, supportsOpacity: false)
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
			Text("Ignored users")
				.fontWeight(.semibold)

			ForEach(Array(settings.ignoredUsers.enumerated()), id: \.offset) { index, user in
				HStack {
					Text(user.description)
						.lineLimit(1)
					Spacer()
					Button("Stop Ignoring") {
						if settings.ignoredUsers.indices.contains(index) {
							settings.ignoredUsers.remove(at: index)
						}
					}
				}
			}

			SettingsNote("Choose Ignore in the menu of a user to add someone. Their chat and messages are not shown.")
		}
	}
}

private extension IgnoredUser {
	var description: String {
		[nick, login, address].filter { !$0.isEmpty }.map(\.printableLine).joined(separator: " · ")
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
				Text("Like the system").tag(false)
				Text("Own color").tag(true)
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

		self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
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
