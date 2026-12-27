import AppKit

extension NSAttributedString.Key {
	/// The address behind a formatted link, whose text can say something else.
	static let linkAddress = NSAttributedString.Key("WiredLinkAddress")
	/// How a line in a quotation, a list or text of fixed width is drawn.
	static let blockLook = NSAttributedString.Key("WiredBlockLook")
}

/// Turns formatting into the attributes of a text view.
@MainActor
final class TextLook {
	/// How far a font is slanted that has no italic characters, and how much thicker its lines become without bold ones.
	private static let slant = 0.2
	private static let boldStroke = -3.0

	let font: NSFont
	private let color: NSColor
	private let backgroundColor: NSColor
	private let codeColor: NSColor
	/// Finding a font takes a while.
	private var known: [CharacterStyle: [NSAttributedString.Key: Any]] = [:]

	init(font: NSFont, color: NSColor, backgroundColor: NSColor, codeColor: NSColor = .quaternarySystemFill) {
		self.font = font
		self.color = color
		self.backgroundColor = backgroundColor
		self.codeColor = codeColor
	}

	var plainAttributes: [NSAttributedString.Key: Any] {
		[.font: font, .foregroundColor: color]
	}

	/// Text of fixed width, for a part of a line or whole ones.
	var codeFont: NSFont {
		.monospacedSystemFont(ofSize: max(font.pointSize - 1, 9), weight: .regular)
	}

	/// All attributes for some characters, except for those of a link.
	func attributes(for style: CharacterStyle) -> [NSAttributedString.Key: Any] {
		var style = style

		style.link = nil

		if let attributes = known[style] { return attributes }

		var result = plainAttributes.merging(fontAttributes(bold: style.isBold, italic: style.isItalic)) { $1 }

		if style.isCode {
			result[.font] = codeFont
			result[.backgroundColor] = codeColor
		}

		if style.isStruck {
			result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
		}

		if let color = style.color {
			result[.foregroundColor] = color.shade(on: backgroundColor)
		}

		known[style] = result

		return result
	}

	private func fontAttributes(bold: Bool, italic: Bool) -> [NSAttributedString.Key: Any] {
		var result: [NSAttributedString.Key: Any] = [:]
		var font = font

		if bold {
			font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
		}

		if italic {
			font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
		}

		let traits = font.fontDescriptor.symbolicTraits

		if bold, !traits.contains(.bold) {
			result[.strokeWidth] = Self.boldStroke
		}

		if italic, !traits.contains(.italic) {
			result[.obliqueness] = Self.slant
		}

		result[.font] = font

		return result
	}
}

/// How a line that belongs to a block is indented and marked.
struct BlockLook: Hashable {
	private static let marks = ["•", "◦", "▪", "▫"]
	private static let itemIndent = 20.0
	private static let quoteIndent = 14.0

	/// How far the line is indented, and where its mark and the bar beside a quotation are.
	private(set) var indent = 0.0
	private(set) var markIndent = 0.0
	private(set) var barIndent: Double?
	/// The bullet or number in front of the first line of an item.
	private(set) var mark: String?
	private(set) var isFixedWidth = false
	/// Whether the line above belongs to the same quotation or text of fixed width.
	private(set) var isContinued = false
	/// Tells apart lines that look the same, since each of them is drawn by itself.
	private let position: Int

	init?(_ line: FormattedText.Line) {
		guard !line.isPlain else { return nil }

		position = line.range.lowerBound
		isFixedWidth = line.pre != nil
		isContinued = (line.quote ?? line.pre).map { $0.lowerBound < line.range.lowerBound } == true

		var depth = 0

		switch line.item?.kind {
		case .item(let itemDepth):
			depth = itemDepth
			mark = line.isFirstOfItem ? Self.marks[depth - 1] : nil
		case .number(let itemDepth):
			depth = itemDepth
			mark = line.isFirstOfItem ? "\(line.number)." : nil
		default: break
		}

		let itemIndent = Double(depth) * Self.itemIndent

		if let quote = line.quote {
			let isInItem = line.item.map { $0.range != quote && $0.range.clamped(to: quote) == quote } == true

			barIndent = isInItem ? itemIndent : 0
			indent = itemIndent + Self.quoteIndent
			markIndent = indent - (isInItem ? Self.quoteIndent : 0) - Self.itemIndent
		} else {
			indent = itemIndent + (isFixedWidth ? 6 : 0)
			markIndent = indent - Self.itemIndent
		}
	}

	/// The arrangement of the line, which is further indented than others. A text without marks has them drawn beside it.
	func arrange(_ style: NSParagraphStyle, hasMarks: Bool = true) -> NSParagraphStyle {
		guard let result = style.mutableCopy() as? NSMutableParagraphStyle else { return style }

		let start = max(style.firstLineHeadIndent, style.headIndent)

		result.headIndent = start + indent
		result.firstLineHeadIndent = start + (hasMarks && mark != nil ? markIndent : indent)
		result.tabStops = [NSTextTab(textAlignment: .left, location: start + indent)]

		return result
	}
}

extension NSTextView {
	/// Draws what belongs to blocks behind the text or beside it. The marks of lists are only drawn if the text doesn't have them.
	func drawBlocks(in rect: NSRect, color: NSColor = .labelColor, withMarks: Bool = false) {
		guard let layoutManager, let textContainer, let textStorage else { return }

		let origin = textContainerOrigin
		let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
		let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

		textStorage.enumerateAttribute(.blockLook, in: characters) { value, part, _ in
			guard let look = value as? BlockLook else { return }

			var range = NSRange()

			_ = textStorage.attribute(.blockLook, at: part.location, longestEffectiveRange: &range, in: NSRange(location: 0, length: textStorage.length))

			let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
			let first = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
			let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
			let end = layoutManager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY
			let top = look.isContinued ? first.minY : used.minY
			let style = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
			let headIndent = style.map { Double($0.headIndent) } ?? look.indent
			let start = origin.x + textContainer.lineFragmentPadding + headIndent - look.indent

			if look.isFixedWidth {
				let tailIndent = style?.tailIndent ?? 0
				let width = (tailIndent > 0 ? min(tailIndent, first.width) : first.width) - 2 * textContainer.lineFragmentPadding

				color.withAlphaComponent(0.05).setFill()
				NSRect(x: start, y: origin.y + top, width: max(width - (start - origin.x - textContainer.lineFragmentPadding), 0), height: end - top).fill(using: .sourceOver)
			}

			if let barIndent = look.barIndent {
				color.withAlphaComponent(0.3).setFill()
				NSRect(x: start + barIndent, y: origin.y + top, width: 3, height: end - top).fill(using: .sourceOver)
			}

			if withMarks, let mark = look.mark, let font = textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont {
				let baseline = first.minY + layoutManager.location(forGlyphAt: glyphs.location).y

				NSAttributedString(string: mark, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
					.draw(at: NSPoint(x: start + look.markIndent, y: origin.y + baseline - font.ascender))
			}
		}
	}
}
