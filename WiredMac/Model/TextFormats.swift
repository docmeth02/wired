// What the fields for formatted text have in common, whatever shows them.

/// Something that characters can have or not.
enum CharacterFormat: CaseIterable {
	case bold, italic, strike, code
}

/// What lines can be.
enum LineFormat: CaseIterable {
	case quote, bullets, numbers, fixedWidth
}

/// The blocks that a line belongs to. Lines with the same numbers belong together.
struct LineStyle: Hashable {
	var quote: Int?
	var item: Int?
	var depth = 1
	var isNumbered = false
	var pre: Int?

	func has(_ format: LineFormat) -> Bool {
		switch format {
		case .quote: quote != nil
		case .bullets: item != nil && !isNumbered
		case .numbers: item != nil && isNumbered
		case .fixedWidth: pre != nil
		}
	}
}

extension FormattedText {
	/// Without other formatting of lines.
	func with(_ formats: Set<LineFormat>) -> Self {
		Self(string, styles: styles.filter { style in
			switch style.kind {
			case .quote: formats.contains(.quote)
			case .item: formats.contains(.bullets)
			case .number: formats.contains(.numbers)
			case .pre: formats.contains(.fixedWidth)
			case .bold, .italic, .strike, .code, .color, .link: true
			}
		})
	}
}

extension CharacterStyle {
	subscript(format: CharacterFormat) -> Bool {
		get {
			switch format {
			case .bold: isBold
			case .italic: isItalic
			case .strike: isStruck
			case .code: isCode
			}
		}
		set {
			switch format {
			case .bold: isBold = newValue
			case .italic: isItalic = newValue
			case .strike: isStruck = newValue
			case .code: isCode = newValue
			}

			// Code has no other formatting but a link. What the user has chosen last counts.
			if newValue {
				if format == .code {
					(isBold, isItalic, isStruck, color) = (false, false, false, nil)
				} else {
					isCode = false
				}
			}
		}
	}

	/// What both have.
	func common(with other: Self) -> Self {
		var result = Self()

		for format in CharacterFormat.allCases where self[format] && other[format] {
			result[format] = true
		}

		result.color = color == other.color ? color : nil
		result.link = link == other.link ? link : nil

		return result
	}
}
