import AppKit

/// Text with formatting on a pasteboard. Another application can have written it, so it is read like text from a server.
struct PastedText: Codable {
	private var text: String
	private var style: String

	init(_ text: FormattedText) {
		self.text = text.string
		style = text.attribute
	}

	var formattedText: FormattedText {
		FormattedText(received: text, style: style)
	}
}

extension FormattedText {
	/// Keeps of a text from another application what Wired knows.
	init(_ text: NSAttributedString) {
		let string = text.string
		let whole = NSRange(location: 0, length: text.length)
		var fonts: [NSFont?] = []

		text.enumerateAttribute(.font, in: whole) { font, _, _ in fonts.append(font as? NSFont) }

		// In a text that only has such characters, they are nothing special.
		let hasCode = fonts.contains { $0?.isFixedPitch != true }
		var parts: [(Range<Int>, CharacterStyle)] = []
		var position = string.startIndex, length = 0

		text.enumerateAttributes(in: whole) { attributes, range, _ in
			guard let characters = Range(range, in: string) else { return }

			let start = length + string.utf8.distance(from: position, to: characters.lowerBound)

			length = start + string.utf8.distance(from: characters.lowerBound, to: characters.upperBound)
			position = characters.upperBound
			parts.append((start..<length, CharacterStyle(attributes, hasCode: hasCode)))
		}

		self.init(string, parts: parts, blocks: [])
	}
}

private extension CharacterStyle {
	init(_ attributes: [NSAttributedString.Key: Any], hasCode: Bool) {
		self.init()

		let font = attributes[.font] as? NSFont
		let traits = font?.fontDescriptor.symbolicTraits ?? []

		link = ((attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String).flatMap { LinkAddress($0) }

		guard !hasCode || font?.isFixedPitch != true else {
			isCode = true
			return
		}

		isBold = traits.contains(.bold)
		isItalic = traits.contains(.italic) || (attributes[.obliqueness] as? Double ?? 0) > 0
		isStruck = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
		// The color of a link says nothing.
		color = attributes[.link] == nil ? (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB).flatMap(TextColor.init(nearestTo:)) : nil
	}
}

private extension TextColor {
	/// Returns `nil` for a gray, which is usually the normal color of a text.
	init?(nearestTo color: NSColor) {
		guard color.saturationComponent > 0.3, color.brightnessComponent > 0.2 else { return nil }

		let isBright = LinearColor(color).luminance > 0.3

		switch color.hueComponent * 360 {
		case 25..<75: self = isBright ? .brightYellow : .yellow
		case 75..<160: self = isBright ? .brightGreen : .green
		case 160..<205: self = isBright ? .brightCyan : .cyan
		case 205..<265: self = isBright ? .brightBlue : .blue
		case 265..<340: self = isBright ? .brightMagenta : .magenta
		default: self = isBright ? .brightRed : .red
		}
	}
}
