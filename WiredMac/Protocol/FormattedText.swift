/// Text with its formatting beside it. The text itself has no markup.
struct FormattedText: Equatable, Sendable, ExpressibleByStringInterpolation {
	private(set) var string: String
	/// Sorted by their start.
	private(set) var styles: [TextStyle]

	init(_ string: String = "", styles: [TextStyle] = []) {
		self.string = string
		self.styles = styles
		// Texts of AppKit are stored in another way, in which bytes have no quick position.
		self.string.makeContiguousUTF8()
	}

	init(stringLiteral value: String) {
		self.init(value)
	}

	/// Puts texts into a sentence, in which the scalar "\u{1}" stands for the first one, "\u{2}" for the second and so on.
	init(sentence: String, _ texts: FormattedText...) {
		self.init()

		var words = String.UnicodeScalarView()

		for scalar in sentence.unicodeScalars {
			if texts.indices.contains(Int(scalar.value) - 1) {
				self += FormattedText(String(words)) + texts[Int(scalar.value) - 1]
				words = String.UnicodeScalarView()
			} else {
				words.append(scalar)
			}
		}

		self += FormattedText(String(words))
	}

	var isEmpty: Bool { string.isEmpty }

	/// The text without empty lines at the start and the end.
	var withoutEmptyEnds: Self {
		let lines = lineRanges.drop(while: \.isEmpty)

		guard let first = lines.first, let last = lines.last(where: { !$0.isEmpty }) else { return Self() }

		return self[first.lowerBound..<last.upperBound]
	}

	static func + (first: Self, second: Self) -> Self {
		let offset = first.string.utf8.count

		return Self(first.string + second.string, styles: first.styles + second.styles.map {
			TextStyle(kind: $0.kind, range: $0.range.lowerBound + offset..<$0.range.upperBound + offset)
		})
	}

	static func += (first: inout Self, second: Self) {
		first = first + second
	}

	/// A part of the text, by its bytes in UTF-8.
	subscript(range: Range<Int>) -> Self {
		let start = string.utf8.index(string.startIndex, offsetBy: range.lowerBound)
		let end = string.utf8.index(start, offsetBy: range.count)

		return Self(String(string[start..<end]), styles: styles.compactMap { style in
			let part = style.range.clamped(to: range)

			return part.isEmpty ? nil : TextStyle(kind: style.kind, range: part.lowerBound - range.lowerBound..<part.upperBound - range.lowerBound)
		})
	}

	func dropFirst(bytes count: Int) -> Self {
		self[count..<string.utf8.count]
	}

	/// What was typed behind a text that was sent meanwhile. If its beginning is another one now, this is everything.
	func added(to sent: Self) -> Self {
		guard string.hasPrefix(sent.string), string.utf8.starts(with: sent.string.utf8), !sent.isEmpty else { return self }

		let rest = dropFirst(bytes: sent.string.utf8.count)

		return rest.dropFirst(bytes: rest.string.prefix(while: \.isWhitespace).utf8.count)
	}

	/// The characters of a part in the string.
	func characters(_ range: Range<Int>) -> Range<String.Index> {
		let start = string.utf8.index(string.startIndex, offsetBy: range.lowerBound)

		return start..<string.utf8.index(start, offsetBy: range.count)
	}

	/// The text as a value of the attribute "style".
	var attribute: String {
		TextStyle.attribute(for: styles)
	}

	/// Replaces each scalar by the one at the same place, or removes it.
	func replacing(_ scalars: [Unicode.Scalar?]) -> Self {
		var result = String.UnicodeScalarView()
		var length = 0
		/// The new position of each byte, and of the end.
		var positions: [Int] = []

		for (scalar, newScalar) in zip(string.unicodeScalars, scalars) {
			positions += repeatElement(length, count: UTF8.width(scalar))

			if let newScalar {
				result.append(newScalar)
				length += UTF8.width(newScalar)
			}
		}

		positions.append(length)

		return Self(String(result), styles: styles.compactMap { style in
			let (start, end) = (positions[style.range.lowerBound], positions[style.range.upperBound])

			return start < end ? TextStyle(kind: style.kind, range: start..<end) : nil
		})
	}

	/// What people see as one character can't be formatted in part. Lines always end between two of them, except for CR and LF.
	var coveringWholeCharacters: Self {
		// A character can have any length, so it is not searched for each part again.
		var boundaries = [0]

		for character in string {
			boundaries.append(boundaries[boundaries.count - 1] + character.utf8.count)
		}

		return Self(string, styles: styles.map { style in
			guard !style.kind.isBlock else { return style }

			let start = boundaries.partitioningIndex { $0 > style.range.lowerBound } - 1
			let end = boundaries.partitioningIndex { $0 >= style.range.upperBound }

			return TextStyle(kind: style.kind, range: boundaries[start]..<boundaries[end])
		})
	}

	/// With what a server accepts: links and code end with the line, and what is about lines covers them.
	var valid: Self {
		let lines = lineRanges

		func line(at position: Int) -> Int {
			lines.partitioningIndex { $0.upperBound >= position }
		}

		let styles = styles.flatMap { style -> [TextStyle] in
			let covered = lines[line(at: style.range.lowerBound)...line(at: style.range.upperBound)]

			if style.kind.isBlock, let first = covered.first, let last = covered.last {
				let range = first.lowerBound..<last.upperBound

				return range.isEmpty ? [] : [TextStyle(kind: style.kind, range: range)]
			}

			guard style.kind.isWithinLine else { return [style] }

			return covered.map { style.range.clamped(to: $0) }.filter { !$0.isEmpty }.map { TextStyle(kind: style.kind, range: $0) }
		}

		return Self(string, styles: styles.withoutConflicts)
	}
}

// MARK: - Lines

extension FormattedText {
	/// A line and what it belongs to.
	struct Line {
		/// Without the line feed at its end.
		var range: Range<Int>
		/// The parts of the text with a quotation, an item of a list and text of fixed width, if there are any.
		var quote: Range<Int>?
		var item: TextStyle?
		var pre: Range<Int>?
		/// The place in a numbered list.
		var number = 0

		var isFirstOfItem: Bool { item?.range.lowerBound == range.lowerBound }
		var isPlain: Bool { quote == nil && item == nil && pre == nil }
	}

	private var lineRanges: [Range<Int>] {
		var ranges: [Range<Int>] = []
		var start = 0

		for (position, byte) in string.utf8.enumerated() where byte == UInt8(ascii: "\n") {
			ranges.append(start..<position)
			start = position + 1
		}

		return ranges + [start..<string.utf8.count]
	}

	/// Whether something is about whole lines.
	var hasBlocks: Bool {
		styles.contains { $0.kind.isBlock }
	}

	var lines: [Line] {
		let blocks = styles.filter { $0.kind.isBlock }
		var next = 0
		var quote: TextStyle?, item: TextStyle?, pre: TextStyle?
		/// The last number of each depth.
		var counts: [Int: Int] = [:]

		return lineRanges.map { range in
			while next < blocks.count, blocks[next].range.lowerBound <= range.lowerBound {
				switch blocks[next].kind {
				case .quote: quote = blocks[next]
				case .pre: pre = blocks[next]
				default: item = blocks[next]
				}

				next += 1
			}

			func covers(_ style: TextStyle?) -> Bool {
				style.map { $0.range.upperBound >= range.upperBound && !$0.range.isEmpty } == true
			}

			var line = Line(range: range, quote: covers(quote) ? quote?.range : nil, item: covers(item) ? item : nil, pre: covers(pre) ? pre?.range : nil)

			// Another list begins after a line that belongs to none, and within each item of the list around it.
			switch line.item?.kind {
			case .number(let depth):
				if line.isFirstOfItem {
					counts = counts.filter { $0.key <= depth }
					counts[depth, default: 0] += 1
				}

				line.number = counts[depth] ?? 1
			case .item(let depth): counts = counts.filter { $0.key < depth }
			default: counts = [:]
			}

			return line
		}
	}

	/// The text for those who can't see the formatting, as a server for Wired 1.2 makes it for older clients: with the addresses
	/// of links, and marks for quotations and lists.
	var fallback: String {
		guard !styles.isEmpty else { return string }

		var insertions = lines.compactMap { line -> (Int, String)? in
			let mark = (line.quote == nil ? "" : "> ") + (line.isFirstOfItem ? "- " : "")

			return mark.isEmpty ? nil : (line.range.lowerBound, mark)
		}

		for style in styles {
			if case .link(let address) = style.kind, string[characters(style.range)] != address.string {
				insertions.append((style.range.upperBound, " (\(address.string))"))
			}
		}

		var result = ""
		var position = string.startIndex, offset = 0

		for (place, text) in insertions.sorted(by: { $0.0 < $1.0 }) {
			let end = string.utf8.index(position, offsetBy: place - offset)

			result += string[position..<end] + text
			(position, offset) = (end, place)
		}

		return result + string[position...]
	}
}

extension FormattedText {
	/// The same for a server that doesn't take formatting.
	var withoutFormatting: Self {
		Self(fallback)
	}
}

// MARK: - Characters

/// The formatting of some characters.
struct CharacterStyle: Hashable, Sendable {
	var isBold = false
	var isItalic = false
	var isStruck = false
	var isCode = false
	var color: TextColor?
	var link: LinkAddress?

	fileprivate init(_ styles: some Sequence<TextStyle>) {
		for style in styles {
			switch style.kind {
			case .bold: isBold = true
			case .italic: isItalic = true
			case .strike: isStruck = true
			case .code: isCode = true
			case .color(let color): self.color = color
			case .link(let address): link = address
			case .quote, .item, .number, .pre: break
			}
		}
	}

	init() {}

	fileprivate var kinds: [TextStyle.Kind] {
		let simple: [(isOn: Bool, kind: TextStyle.Kind)] = [(isBold, .bold), (isItalic, .italic), (isStruck, .strike), (isCode, .code)]
		let others = [color.map(TextStyle.Kind.color), link.map(TextStyle.Kind.link)]

		return simple.filter(\.isOn).map(\.kind) + others.compactMap(\.self)
	}
}

extension FormattedText {
	/// The parts of the text whose characters have some formatting, in their order.
	var formattedParts: [(range: Range<Int>, style: CharacterStyle)] {
		let styles = styles.filter { !$0.kind.isBlock }
		let borders = Set(styles.flatMap { [$0.range.lowerBound, $0.range.upperBound] }).sorted()
		var active: [TextStyle] = []
		var next = 0

		return zip(borders, borders.dropFirst()).compactMap { start, end in
			active.removeAll { $0.range.upperBound <= start }

			while next < styles.count, styles[next].range.lowerBound <= start {
				active.append(styles[next])
				next += 1
			}

			return active.isEmpty ? nil : (start..<end, CharacterStyle(active))
		}
	}

	/// The other way round: parts that follow each other in their order, and what is about lines.
	init(_ string: String, parts: [(range: Range<Int>, style: CharacterStyle)], blocks: [TextStyle]) {
		var open: [TextStyle] = []
		var styles = blocks

		for (range, style) in parts {
			var continued: [TextStyle] = []

			for kind in style.kinds {
				let start = open.first { $0.kind == kind && $0.range.upperBound == range.lowerBound }?.range.lowerBound ?? range.lowerBound

				continued.append(TextStyle(kind: kind, range: start..<range.upperBound))
			}

			styles += open.filter { old in !continued.contains { $0.kind == old.kind && $0.range.lowerBound == old.range.lowerBound } }
			open = continued
		}

		self = FormattedText(string, styles: styles + open).coveringWholeCharacters.valid
		self.styles = self.styles.inUsualOrder
	}
}

private extension Array {
	/// The first index whose element fulfils the condition, if all after it do.
	func partitioningIndex(where condition: (Element) -> Bool) -> Int {
		var (start, end) = (0, count)

		while start < end {
			let middle = (start + end) / 2

			if condition(self[middle]) {
				end = middle
			} else {
				start = middle + 1
			}
		}

		return start
	}
}

/// What the user types.
protocol DraftText {
	var isEmpty: Bool { get }

	init(stringLiteral value: String)
	static func + (first: Self, second: Self) -> Self
}

extension DraftText {
	/// Brings back a text that could not be sent, before what was typed since then.
	mutating func restore(_ text: Self) {
		self = isEmpty ? text : text + Self(stringLiteral: "\n") + self
	}
}

extension String: DraftText {}
extension FormattedText: DraftText {}
