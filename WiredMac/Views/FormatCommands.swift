import SwiftUI

extension CharacterFormat {
	var title: String {
		switch self {
		case .bold: String(localized: "Bold")
		case .italic: String(localized: "Italic")
		case .strike: String(localized: "Strikethrough")
		case .code: String(localized: "Code")
		}
	}

	/// Those that other applications have for it as well.
	fileprivate var shortcut: KeyboardShortcut {
		switch self {
		case .bold: KeyboardShortcut("b")
		case .italic: KeyboardShortcut("i")
		case .strike: KeyboardShortcut("x", modifiers: [.command, .shift])
		case .code: KeyboardShortcut("c", modifiers: [.command, .shift])
		}
	}
}

extension LineFormat {
	var title: String {
		switch self {
		case .quote: String(localized: "Quotation")
		case .bullets: String(localized: "Bulleted List")
		case .numbers: String(localized: "Numbered List")
		case .fixedWidth: String(localized: "Lines of Code")
		}
	}

	fileprivate var shortcut: KeyboardShortcut? {
		switch self {
		case .quote: KeyboardShortcut("9", modifiers: [.command, .shift])
		case .bullets: KeyboardShortcut("8", modifiers: [.command, .shift])
		case .numbers: KeyboardShortcut("7", modifiers: [.command, .shift])
		case .fixedWidth: nil
		}
	}
}

extension TextColor {
	var title: String {
		switch self {
		case .black: String(localized: "Black")
		case .red: String(localized: "Red")
		case .green: String(localized: "Green")
		case .yellow: String(localized: "Yellow")
		case .blue: String(localized: "Blue")
		case .magenta: String(localized: "Magenta")
		case .cyan: String(localized: "Cyan")
		case .white: String(localized: "White")
		case .brightBlack: String(localized: "Bright Black")
		case .brightRed: String(localized: "Bright Red")
		case .brightGreen: String(localized: "Bright Green")
		case .brightYellow: String(localized: "Bright Yellow")
		case .brightBlue: String(localized: "Bright Blue")
		case .brightMagenta: String(localized: "Bright Magenta")
		case .brightCyan: String(localized: "Bright Cyan")
		case .brightWhite: String(localized: "Bright White")
		}
	}

	/// A dot in this color for a menu.
	var image: NSImage {
		let shade = shade(on: .textBackgroundColor)

		return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
			shade.setFill()
			NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()

			return true
		}
	}
}

/// The formats of the text in the field that has the focus. Without such a field, they can't be chosen.
struct FormatMenu: View {
	let formatter: TextFormatter?

	var body: some View {
		let canFormat = formatter?.canFormatCharacters == true

		// Keys that do nothing now can have another meaning.
		ForEach(CharacterFormat.allCases, id: \.self) { format in
			Toggle(format.title, isOn: isOn { $0.has(format) } toggle: { $0.toggle(format) })
				.keyboardShortcut(formatter == nil ? nil : format.shortcut)
		}
		.disabled(!canFormat)

		Menu("Color") {
			ForEach(TextColor.allCases, id: \.self) { color in
				Toggle(isOn: isOn { $0.style.color == color } toggle: { $0.setColor($0.style.color == color ? nil : color) }) {
					Label { Text(color.title) } icon: { Image(nsImage: color.image) }
				}
			}

			Divider()
			Button("No Color") { formatter?.setColor(nil) }
				.disabled(formatter?.style.color == nil)
		}
		.disabled(!canFormat)

		Button("Link…") { formatter?.isEditingLink = true }
			.keyboardShortcut(formatter == nil ? nil : KeyboardShortcut("l", modifiers: [.command, .shift]))
			.disabled(!canFormat)

		Divider()

		ForEach(LineFormat.allCases, id: \.self) { format in
			Toggle(format.title, isOn: isOn { $0.has(format) } toggle: { $0.toggle(format) })
				.keyboardShortcut(formatter == nil ? nil : format.shortcut)
				.disabled(formatter?.lineFormats.contains(format) != true)
		}

		Divider()

		Button("Remove Formatting") { formatter?.removeFormatting() }
			.disabled(formatter == nil)
	}

	private func isOn(_ value: @escaping (TextFormatter) -> Bool, toggle: @escaping (TextFormatter) -> Void) -> Binding<Bool> {
		Binding(get: { formatter.map(value) == true }, set: { _ in formatter.map(toggle) })
	}
}

/// Asks for the address of a link.
struct LinkEditor: View {
	let formatter: TextFormatter

	@State private var text: String
	@Environment(\.dismiss) private var dismiss

	private let hasLink: Bool

	init(formatter: TextFormatter) {
		self.formatter = formatter
		hasLink = formatter.style.link != nil
		text = formatter.proposedAddress
	}

	var body: some View {
		let address = LinkAddress(typed: text)

		SheetFrame("Link") {
			TextField("Address", text: $text, prompt: Text(verbatim: "https://www.example.com"))
				.accessibilityLabel("Address")
				.focusedOnOpening()

			Text(text.isEmpty || address != nil ? "Links can lead to web pages and Wired servers." : "This is not an address of a web page or a Wired server.")
				.font(.callout)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
		} buttons: {
			if hasLink {
				Button("Remove Link") { set(nil) }
			}

			Button("Cancel", role: .cancel) { dismiss() }
				.keyboardShortcut(.cancelAction)
			Button("Set Link") { set(address) }
				.keyboardShortcut(.defaultAction)
				.disabled(address == nil)
		}
	}

	private func set(_ address: LinkAddress?) {
		formatter.setLink(address)
		dismiss()
	}
}
