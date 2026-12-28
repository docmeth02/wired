import AppKit
import Observation

/// Something that characters can have or not.
enum CharacterFormat: CaseIterable {
	case bold, italic, strike, code
}

/// What lines can be.
enum LineFormat: CaseIterable {
	case quote, bullets, numbers, fixedWidth
}

/// Knows the field for the menu with the formats.
@MainActor @Observable
final class FormattingFocus {
	/// That of the field that has the focus, if it takes formatting.
	fileprivate(set) weak var formatter: TextFormatter?
}

/// The formatting of the text in a field. The attributes for the look follow from two others that only say what the text is.
@MainActor @Observable
final class TextFormatter {
	/// The blocks that a line belongs to. Lines with the same numbers belong together.
	fileprivate struct LineStyle: Hashable {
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

	/// What the user has selected, or how the next characters will be.
	private(set) var style = CharacterStyle()
	private var line = LineStyle()
	/// Whether the user is asked for the address of a link.
	var isEditingLink = false

	@ObservationIgnored private let look: TextLook
	@ObservationIgnored weak var textView: NSTextView?
	/// Whether the field takes formatting now.
	@ObservationIgnored var isEnabled = false {
		didSet { updateFocus() }
	}
	@ObservationIgnored weak var focus: FormattingFocus?
	/// What the lines of the field can be.
	var lineFormats = Set(LineFormat.allCases)
	/// The most characters of the field.
	@ObservationIgnored var characterLimit = Int.max
	@ObservationIgnored private var lastBlock = 0

	init(font: NSFont) {
		look = TextLook(font: font, color: .labelColor, backgroundColor: .textBackgroundColor)
	}

	// MARK: - Field

	/// Follows the focus of the field.
	func updateFocus() {
		let hasFocus = isEnabled && textView.map { $0.window?.firstResponder === $0 } == true

		if hasFocus {
			focus?.formatter = self
			updateState()
		} else if focus?.formatter === self {
			focus?.formatter = nil
		}
	}

	/// The menu belongs to another window now.
	func loseFocus() {
		if focus?.formatter === self {
			focus?.formatter = nil
		}
	}

	private var storage: NSTextStorage? { textView?.textStorage }

	/// The text as the field shows it.
	func attributedText(_ text: FormattedText) -> NSAttributedString {
		let result = NSMutableAttributedString(string: text.string, attributes: look.plainAttributes)

		for (range, style) in text.formattedParts {
			result.addAttribute(.characterStyle, value: style, range: NSRange(text.characters(range), in: text.string))
		}

		if text.hasBlocks {
			var quotes: [Range<Int>: Int] = [:]
			var items: [Range<Int>: Int] = [:]

			for line in text.lines where !line.isPlain {
				var style = LineStyle(pre: line.pre == nil ? nil : 0)

				if let quote = line.quote {
					style.quote = quotes[quote] ?? nextBlock()
					quotes[quote] = style.quote
				}

				if let item = line.item {
					style.item = items[item.range] ?? nextBlock()
					items[item.range] = style.item

					switch item.kind {
					case .item(let depth): style.depth = depth
					case .number(let depth): (style.depth, style.isNumbered) = (depth, true)
					default: break
					}
				}

				if let pre = line.pre {
					style.pre = quotes[pre] ?? nextBlock()
					quotes[pre] = style.pre
				}

				result.addAttribute(.lineStyle, value: style, range: result.mutableString.paragraphRange(for: NSRange(text.characters(line.range), in: text.string)))
			}
		}

		restyle(result)

		return result
	}

	private func nextBlock() -> Int {
		lastBlock += 1

		return lastBlock
	}

	/// The text of the field with its formatting.
	func text(of attributedText: NSAttributedString) -> FormattedText {
		let string = attributedText.string
		var parts: [(Range<Int>, CharacterStyle)] = []
		let text = FormattedText(string)
		let whole = NSRange(location: 0, length: attributedText.length)

		func bytes(_ range: NSRange) -> Range<Int>? {
			Range(range, in: text.string).map { characters in
				let start = text.string.utf8.distance(from: text.string.startIndex, to: characters.lowerBound)

				return start..<start + text.string.utf8.distance(from: characters.lowerBound, to: characters.upperBound)
			}
		}

		attributedText.enumerateAttribute(.characterStyle, in: whole) { value, range, _ in
			if let style = value as? CharacterStyle, let range = bytes(range) {
				parts.append((range, style))
			}
		}

		var blocks: [TextStyle] = []
		/// The places of the blocks that the last line belongs to.
		var open: [Int: Int] = [:]

		if attributedText.has(.lineStyle) {
			attributedText.enumerateLines { style, range in
				guard let style, let range = bytes(range) else {
					open = [:]
					return
				}

				let item = style.isNumbered ? TextStyle.Kind.number(depth: style.depth) : .item(depth: style.depth)
				var continued: [Int: Int] = [:]

				for (block, kind) in [(style.quote, TextStyle.Kind.quote), (style.item, item), (style.pre, .pre)] {
					guard let block else { continue }

					if let index = open[block] {
						blocks[index].range = blocks[index].range.lowerBound..<range.upperBound
						continued[block] = index
					} else {
						blocks.append(TextStyle(kind: kind, range: range))
						continued[block] = blocks.count - 1
					}
				}

				open = continued
			}
		}

		return parts.isEmpty && blocks.isEmpty ? text : FormattedText(text.string, parts: parts, blocks: blocks)
	}

	/// Gives a changed text the look that belongs to its formatting, whatever else it has got.
	func textChanged() {
		if let storage, textView?.hasMarkedText() == false, isEnabled {
			storage.beginEditing()
			restyle(storage)
			storage.endEditing()
		}

		updateState()
	}

	private func restyle(_ text: NSMutableAttributedString) {
		let hasBlocks = text.has(.lineStyle)

		// A line is what its end is: a character that was typed at its start may still belong to the line above.
		text.enumerateLines(in: hasBlocks ? nil : NSRange()) { style, range in
			let line = text.mutableString.paragraphRange(for: range)

			text.setValue(style, for: .lineStyle, in: line)

			if style?.pre != nil {
				text.setValue(nil as CharacterStyle?, for: .characterStyle, in: line)
			}
		}

		text.enumerateAttribute(.characterStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
			text.setLook(attributes(for: value as? CharacterStyle ?? CharacterStyle()), in: range)
		}

		guard hasBlocks else { return }

		let result = self.text(of: text)

		for line in result.lines {
			guard let block = BlockLook(line) else { continue }

			let range = text.mutableString.paragraphRange(for: NSRange(result.characters(line.range), in: result.string))

			text.addAttributes([.blockLook: block, .paragraphStyle: block.arrange(.default, hasMarks: false)], range: range)

			if block.isFixedWidth {
				text.addAttribute(.font, value: look.codeFont, range: range)
			}
		}
	}

	private func attributes(for style: CharacterStyle) -> [NSAttributedString.Key: Any] {
		var result = look.attributes(for: style)

		// A click must not open it, but move the insertion point.
		if style.link != nil {
			result[.underlineStyle] = NSUnderlineStyle.single.rawValue
			result[.foregroundColor] = NSColor.linkColor
		}

		return result
	}

	/// The attributes for what is typed next, after the insertion point has moved.
	func typingAttributes(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
		guard isEnabled else { return look.plainAttributes }

		var style = attributes[.characterStyle] as? CharacterStyle ?? CharacterStyle()

		// What follows a link doesn't belong to it.
		if let link = style.link, let storage, let position = textView?.selectedRange().location,
			position >= storage.length || (storage.attribute(.characterStyle, at: position, effectiveRange: nil) as? CharacterStyle)?.link != link {
			style.link = nil
		}

		return typingAttributes(style, attributes[.lineStyle] as? LineStyle)
	}

	private func typingAttributes(_ style: CharacterStyle, _ line: LineStyle?) -> [NSAttributedString.Key: Any] {
		var result = attributes(for: style)

		result[.characterStyle] = style == CharacterStyle() ? nil : style
		result[.lineStyle] = line == LineStyle() ? nil : line

		return result
	}

	// MARK: - State

	/// The formatting that all of the selection has.
	func updateState() {
		guard let textView, let storage, isEnabled else { return }

		let selection = textView.selectedRange()
		var style = textView.typingAttributes[.characterStyle] as? CharacterStyle ?? CharacterStyle()
		var line = textView.typingAttributes[.lineStyle] as? LineStyle ?? LineStyle()

		if selection.length > 0 {
			style = storage.values(.characterStyle, in: selection).map { $0 ?? CharacterStyle() }.reduce(nil) { $0?.common(with: $1) ?? $1 } ?? style
		}

		if storage.length > 0 {
			storage.enumerateLines(in: selection) { newLine, range in
				if range.location <= selection.location {
					line = newLine ?? LineStyle()
				}
			}
		}

		if style != self.style {
			self.style = style
		}

		if line != self.line {
			self.line = line
		}
	}

	func has(_ format: CharacterFormat) -> Bool {
		style[format]
	}

	func has(_ format: LineFormat) -> Bool {
		line.has(format)
	}

	/// Text of fixed width has no other formatting.
	var canFormatCharacters: Bool {
		line.pre == nil
	}

	// MARK: - Changes

	func toggle(_ format: CharacterFormat) {
		let isOn = !style[format]

		changeCharacters { style in
			style[format] = isOn
		}
	}

	func setColor(_ color: TextColor?) {
		changeCharacters { style in
			style.color = color

			if color != nil {
				style.isCode = false
			}
		}
	}

	func removeFormatting() {
		change(lines: true) { storage, selection in
			storage.setValue(nil as CharacterStyle?, for: .characterStyle, in: selection)
			storage.setValue(nil as LineStyle?, for: .lineStyle, in: storage.mutableString.paragraphRange(for: selection))
		}
		textView?.typingAttributes = look.plainAttributes
		updateState()
	}

	/// Changes the selection, or what is typed next if there is none.
	private func changeCharacters(_ change: (inout CharacterStyle) -> Void) {
		guard let textView, canFormatCharacters else { return }

		if textView.selectedRange().length > 0 {
			self.change { storage, selection in
				storage.enumerateAttribute(.characterStyle, in: selection) { value, range, _ in
					var style = value as? CharacterStyle ?? CharacterStyle()

					change(&style)
					storage.setValue(style, for: .characterStyle, in: range)
				}
			}
		}

		var style = style

		change(&style)
		textView.typingAttributes = typingAttributes(style, textView.typingAttributes[.lineStyle] as? LineStyle)
		updateState()
	}

	/// Changes the formatting of the selection in a way that can be undone.
	private func change(lines: Bool = false, _ action: (NSMutableAttributedString, NSRange) -> Void) {
		guard let textView, let storage, isEnabled else { return }

		let selection = textView.selectedRange()
		let range = lines ? storage.mutableString.paragraphRange(for: selection) : selection

		textView.breakUndoCoalescing()

		guard range.length > 0, textView.shouldChangeText(in: range, replacementString: nil) else { return }

		storage.beginEditing()
		action(storage, selection)
		storage.endEditing()
		textView.didChangeText()
	}

	func toggle(_ format: LineFormat) {
		guard let textView, let storage else { return }

		let isOn = !line.has(format)
		let block = nextBlock()
		/// New numbers for the items in the selection, whose other lines must not be in the same quotation.
		var items: [Int: Int] = [:]

		func changed(_ style: LineStyle?) -> LineStyle {
			guard isOn || style?.has(format) == true else { return style ?? LineStyle() }

			var style = style ?? LineStyle()

			if isOn, format == .fixedWidth {
				return LineStyle(pre: block)
			}

			style.pre = nil

			switch format {
			case .quote:
				style.quote = isOn ? block : nil

				if let item = style.item {
					style.item = items[item] ?? nextBlock()
					items[item] = style.item
				}

			case .bullets, .numbers:
				style.item = isOn ? nextBlock() : nil
				style.isNumbered = format == .numbers

			case .fixedWidth: break
			}

			return style
		}

		change(lines: true) { storage, selection in
			storage.enumerateLines(in: selection) { style, range in
				storage.setValue(changed(style), for: .lineStyle, in: storage.mutableString.paragraphRange(for: range))
			}
		}

		let position = textView.selectedRange().location
		let newLine = position == storage.length && storage.isLineEmpty(at: textView.selectedRange()) ? changed(textView.typingAttributes[.lineStyle] as? LineStyle) :
			storage.attribute(.lineStyle, at: min(position, storage.length - 1), effectiveRange: nil) as? LineStyle
		let newStyle = newLine?.pre == nil ? textView.typingAttributes[.characterStyle] as? CharacterStyle : nil

		textView.typingAttributes = typingAttributes(newStyle ?? CharacterStyle(), newLine)
		updateState()
	}

	// MARK: - Links

	/// The link at the insertion point or in the selection, with all of its text.
	private var linkRange: NSRange? {
		guard let textView, let storage, let link = style.link else { return nil }

		let position = textView.selectedRange().location
		var ranges: [NSRange] = []

		// The text of a link can have parts with other formatting.
		storage.enumerateAttribute(.characterStyle, in: NSRange(location: 0, length: storage.length)) { value, part, _ in
			guard (value as? CharacterStyle)?.link == link else { return }

			if let last = ranges.last, NSMaxRange(last) == part.location {
				ranges[ranges.count - 1] = NSUnionRange(last, part)
			} else {
				ranges.append(part)
			}
		}

		return ranges.first { $0.location <= position && position <= NSMaxRange($0) }
	}

	/// The address to begin with when the user makes or changes a link.
	var proposedAddress: String {
		if let link = style.link { return link.string }

		guard let textView, let range = Range(textView.selectedRange(), in: textView.string), !range.isEmpty else { return "" }

		let text = String(textView.string[range])

		return TextLink.all(in: text).first { $0.range == text.startIndex..<text.endIndex }?.url.absoluteString ?? ""
	}

	/// Lets the selection lead to an address. Without a selection, this changes the link at the insertion point or inserts the address.
	func setLink(_ address: LinkAddress?) {
		guard let textView, canFormatCharacters else { return }

		if textView.selectedRange().length == 0 {
			if let linkRange {
				textView.setSelectedRange(linkRange)
			} else if let address {
				var style = style

				style.link = address
				insert(FormattedText(address.string, parts: [(0..<address.string.utf8.count, style)], blocks: []))

				return
			}
		}

		changeCharacters { $0.link = address }
		textView.setSelectedRange(NSRange(location: NSMaxRange(textView.selectedRange()), length: 0))
	}

	/// Inserts a text with its formatting, for example a pasted one. Text within a line belongs to its blocks.
	func insert(_ text: FormattedText) {
		guard let textView, let selection = Range(textView.selectedRange(), in: textView.string) else { return }

		let room = max(characterLimit - textView.string.count + textView.string[selection].count, 0)
		let length = text.string.prefix(room).utf8.count

		if length < text.string.utf8.count {
			NSSound.beep()
		}

		let text = text[0..<length].with(lineFormats)

		guard !text.isEmpty else { return }

		let attributedText = NSMutableAttributedString(attributedString: attributedText(text))

		if !text.hasBlocks, let line = textView.typingAttributes[.lineStyle] {
			attributedText.addAttribute(.lineStyle, value: line, range: NSRange(location: 0, length: attributedText.length))
		}

		// The view itself would add what the characters before have.
		replace(textView.selectedRange(), with: attributedText)
	}

	/// Whether a part of the range is code or belongs to a link.
	func hasLiteralText(in range: NSRange) -> Bool {
		storage.map { storage in
			storage.values(.characterStyle, in: range).contains { (style: CharacterStyle?) in style?.isCode == true || style?.link != nil }
				|| storage.values(.lineStyle, in: range).contains { (line: LineStyle?) in line?.pre != nil }
		} == true
	}

	/// Replaces a part of the text by another one with the same formatting.
	func replace(_ range: NSRange, with text: String) {
		if let storage {
			replace(range, with: NSAttributedString(string: text, attributes: storage.attributes(at: range.location, effectiveRange: nil)))
		}
	}

	private func replace(_ range: NSRange, with text: NSAttributedString) {
		guard let textView, let storage, textView.shouldChangeText(in: range, replacementString: text.string) else { return }

		textView.breakUndoCoalescing()
		storage.replaceCharacters(in: range, with: text)
		textView.setSelectedRange(NSRange(location: range.location + text.length, length: 0))
		textView.didChangeText()
	}

	/// Begins a new line, which is another item in a list. An empty item ends the list.
	func insertNewline() {
		guard let textView, let storage else { return }

		let selection = textView.selectedRange()
		var line = line

		if line.item != nil {
			if storage.isLineEmpty(at: selection) {
				return toggle(line.isNumbered ? .numbers : .bullets)
			}

			line.item = nextBlock()
		}

		guard textView.shouldChangeText(in: selection, replacementString: "\n") else { return }

		textView.breakUndoCoalescing()
		storage.replaceCharacters(in: selection, with: NSAttributedString(string: "\n", attributes: textView.typingAttributes))

		let start = NSRange(location: selection.location + 1, length: 0)

		// What comes after it goes to the new line.
		if start.location < storage.length {
			storage.setValue(line, for: .lineStyle, in: storage.mutableString.paragraphRange(for: start))
		}

		textView.setSelectedRange(start)
		textView.didChangeText()
		textView.typingAttributes = typingAttributes(textView.typingAttributes[.characterStyle] as? CharacterStyle ?? CharacterStyle(), line)
		updateState()
	}
}

private extension FormattedText {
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
	fileprivate func common(with other: Self) -> Self {
		var result = Self()

		for format in CharacterFormat.allCases where self[format] && other[format] {
			result[format] = true
		}

		result.color = color == other.color ? color : nil
		result.link = link == other.link ? link : nil

		return result
	}
}

private extension NSAttributedString.Key {
	static let characterStyle = NSAttributedString.Key("WiredCharacterStyle")
	static let lineStyle = NSAttributedString.Key("WiredLineStyle")
}

private extension NSAttributedString {
	func values<Value>(_ key: Key, in range: NSRange) -> [Value?] {
		var values: [Value?] = []

		enumerateAttribute(key, in: range) { value, _, _ in values.append(value as? Value) }

		return values
	}

	func isLineEmpty(at selection: NSRange) -> Bool {
		(string as NSString).substring(with: (string as NSString).paragraphRange(for: selection)).allSatisfy(\.isNewline)
	}

	func has(_ key: Key) -> Bool {
		var range = NSRange()

		return length > 0 && (attribute(key, at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: length)) != nil || range.length < length)
	}

	/// The lines that a range touches, without their ends, and what each of them is by its last character.
	func enumerateLines(in selection: NSRange? = nil, _ action: (TextFormatter.LineStyle?, NSRange) -> Void) {
		let string = string as NSString
		let area = selection.map { string.paragraphRange(for: $0) } ?? NSRange(location: 0, length: length)
		var position = area.location

		while position < NSMaxRange(area) {
			let line = string.paragraphRange(for: NSRange(location: position, length: 0))
			let hasEnd = string.character(at: NSMaxRange(line) - 1) == 10
			let content = NSRange(location: line.location, length: line.length - (hasEnd ? 1 : 0))
			let last = content.length > 0 ? NSMaxRange(content) - 1 : line.location

			action(attribute(.lineStyle, at: last, effectiveRange: nil) as? TextFormatter.LineStyle, content)
			position = NSMaxRange(line)
		}
	}
}

private extension NSMutableAttributedString {
	/// Nothing takes the place of a value that says nothing.
	func setValue(_ style: CharacterStyle?, for key: Key, in range: NSRange) {
		setValue(style.flatMap { $0 == CharacterStyle() ? nil : $0 as Any }, for: key, in: range)
	}

	func setValue(_ style: TextFormatter.LineStyle?, for key: Key, in range: NSRange) {
		setValue(style.flatMap { $0 == TextFormatter.LineStyle() ? nil : $0 as Any }, for: key, in: range)
	}

	private func setValue(_ value: Any?, for key: Key, in range: NSRange) {
		if let value {
			addAttribute(key, value: value, range: range)
		} else {
			removeAttribute(key, range: range)
		}
	}

	/// Sets all attributes but those that say what the text is.
	func setLook(_ look: [Key: Any], in range: NSRange) {
		enumerateAttributes(in: range) { attributes, part, _ in
			var old = attributes

			// The system finds another font for characters that this one doesn't have.
			if let font = old.removeValue(forKey: Key("NSOriginalFont")) {
				old[.font] = font
			}

			let new = look.merging(old.filter { [.characterStyle, .lineStyle].contains($0.key) }) { $1 }

			if !(old as NSDictionary).isEqual(to: new) {
				setAttributes(new, range: part)
			}
		}
	}
}
