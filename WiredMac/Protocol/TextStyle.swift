import Foundation

/// How a part of a text looks, or what it is, as the attribute "style" describes it.
struct TextStyle: Equatable, Sendable {
	enum Kind: Hashable, Sendable {
		case bold, italic, strike, code
		case color(TextColor)
		case link(LinkAddress)
		case quote
		/// An item of a list, with bullets or numbers.
		case item(depth: Int)
		case number(depth: Int)
		case pre
	}

	static let depths = 1...4

	var kind: Kind
	/// The bytes of the text in UTF-8.
	var range: Range<Int>
}

/// The colors of a terminal. Each client chooses the shades itself.
enum TextColor: String, CaseIterable, Sendable {
	case black, red, green, yellow, blue, magenta, cyan, white
	case brightBlack = "bright-black", brightRed = "bright-red", brightGreen = "bright-green", brightYellow = "bright-yellow"
	case brightBlue = "bright-blue", brightMagenta = "bright-magenta", brightCyan = "bright-cyan", brightWhite = "bright-white"
}

/// Where a link leads.
struct LinkAddress: Hashable, Sendable {
	private static let maximumLength = 2048
	/// No host has a longer name.
	private static let maximumHostLength = 253
	private static let schemes = ["http", "https", "wired"]
	/// The characters of URLs outside of the host, besides letters, digits and what is encoded with "%".
	private static let punctuation = Set("-._~:/?#[]@!$&'()*+,;=".utf8)
	private static let hostPunctuation = Set("-._".utf8)

	let string: String
	let url: URL
	/// As it is encoded, so that no character can look like another one.
	let host: String

	/// Returns `nil` for what Wired 1.2 doesn't allow. A user name before the host could look like another host.
	init?(_ string: String) {
		guard string.utf8.count <= Self.maximumLength, let end = string.range(of: "://", options: .literal),
			Self.schemes.contains(String(string[..<end.lowerBound])), Self.hasOnlyValidCharacters(string),
			let url = URL(string: string) else { return nil }

		let authority = string[end.upperBound...].prefix { !"/?#".contains($0) }
		let hostEnd = authority.first == "[" ? authority.firstIndex(of: "]").map(authority.index(after:)) : authority.firstIndex(of: ":")
		let host = authority[..<(hostEnd ?? authority.endIndex)], port = authority[(hostEnd ?? authority.endIndex)...]

		guard Self.isHost(host), host.utf8.count <= Self.maximumHostLength, port.isEmpty || port.first == ":" && port.count <= 6 && port.dropFirst().allSatisfy(\.isNumber) else { return nil }

		self.string = string
		self.url = url
		self.host = host.lowercased()
	}

	/// The name of a host, or the address of one in brackets.
	private static func isHost(_ string: Substring) -> Bool {
		if string.first == "[" {
			return string.count > 2 && string.last == "]" && string.dropFirst().dropLast().allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
		}

		return !string.isEmpty && string.utf8.allSatisfy { $0.isLetterOrDigit || hostPunctuation.contains($0) }
	}

	private static func hasOnlyValidCharacters(_ string: String) -> Bool {
		let bytes = Array(string.utf8)

		return bytes.indices.allSatisfy { index in
			bytes[index] == UInt8(ascii: "%") ? bytes[(index + 1)...].prefix(2).filter(\.isHexDigit).count == 2 :
				bytes[index].isLetterOrDigit || punctuation.contains(bytes[index])
		}
	}

	/// What the user has typed as an address, for example without a scheme or with other characters.
	init?(typed string: String) {
		let string = string.trimmingCharacters(in: .whitespacesAndNewlines)
		let hasScheme = string.contains("://")

		guard !string.isEmpty, let url = URL(string: hasScheme ? string : "https://\(string)"), let scheme = url.scheme else { return nil }

		self.init(scheme.lowercased() + url.absoluteString.dropFirst(scheme.count))
	}
}

private extension UInt8 {
	var isHexDigit: Bool {
		Character(UnicodeScalar(self)).isHexDigit && self < 0x80
	}

	var isLetterOrDigit: Bool {
		switch self {
		case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"): true
		default: false
		}
	}
}

extension TextStyle.Kind {
	/// Those of the same slot never overlap.
	fileprivate enum Slot: Int {
		case quote, item, pre, bold, italic, strike, code, color, link
	}

	fileprivate var slot: Slot {
		switch self {
		case .bold: .bold
		case .italic: .italic
		case .strike: .strike
		case .code: .code
		case .color: .color
		case .link: .link
		case .quote: .quote
		case .item, .number: .item
		case .pre: .pre
		}
	}

	/// Whether it covers whole lines, and not only some characters.
	var isBlock: Bool {
		switch self {
		case .quote, .item, .number, .pre: true
		case .bold, .italic, .strike, .code, .color, .link: false
		}
	}

	/// Whether it has to stay within a line.
	var isWithinLine: Bool {
		[.code, .link].contains(slot)
	}

	/// The name, and the argument if there is one.
	fileprivate var parts: (name: String, argument: String?) {
		switch self {
		case .bold: ("bold", nil)
		case .italic: ("italic", nil)
		case .strike: ("strike", nil)
		case .code: ("code", nil)
		case .color(let color): ("color", color.rawValue)
		case .link(let address): ("link", address.string)
		case .quote: ("quote", nil)
		case .item(let depth): ("item", depth == 1 ? nil : "\(depth)")
		case .number(let depth): ("number", depth == 1 ? nil : "\(depth)")
		case .pre: ("pre", nil)
		}
	}

	fileprivate init?(_ name: some StringProtocol, argument: String?) {
		func depth() -> Int? {
			guard let argument else { return 1 }

			return TextStyle.depths.first { "\($0)" == argument }
		}

		switch (name, argument) {
		case ("bold", nil): self = .bold
		case ("italic", nil): self = .italic
		case ("strike", nil): self = .strike
		case ("code", nil): self = .code
		case ("quote", nil): self = .quote
		case ("pre", nil): self = .pre
		case ("color", let argument?):
			guard let color = TextColor(rawValue: argument) else { return nil }

			self = .color(color)
		case ("link", let argument?):
			guard let address = LinkAddress(argument) else { return nil }

			self = .link(address)
		case ("item", _):
			guard let depth = depth() else { return nil }

			self = .item(depth: depth)
		case ("number", _):
			guard let depth = depth() else { return nil }

			self = .number(depth: depth)
		default: return nil
		}
	}
}

extension TextStyle {
	/// The most bytes of an attribute.
	private static let maximumLength = 16_384

	/// "kind:start,length" with an argument that some kinds have.
	private init?(_ string: Substring) {
		let parts = string.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)

		guard parts.count >= 2, let kind = Kind(parts[0], argument: parts.count > 2 ? String(parts[2]) : nil) else { return nil }

		let numbers = parts[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)

		guard numbers.count == 2, numbers.allSatisfy({ $0.isNumber && $0.utf8.count <= 7 }), let start = Int(numbers[0]), let length = Int(numbers[1]),
			length > 0 else { return nil }

		self.init(kind: kind, range: start..<start + length)
	}

	/// Reads an attribute. What is malformed or can't be applied to the text is left out, and so is what overlaps with something
	/// before it where that is not allowed.
	static func all(in attribute: String, for text: String) -> [TextStyle] {
		guard !attribute.isEmpty, attribute.utf8.count <= maximumLength else { return [] }

		let bytes = Array(text.utf8)

		return attribute.split(separator: " ").compactMap(TextStyle.init).filter { $0.fits(bytes) }.withoutConflicts
	}

	private func fits(_ text: [UInt8]) -> Bool {
		let lineEnd = UInt8(ascii: "\n")
		let (start, end) = (range.lowerBound, range.upperBound)

		// A scalar must not be cut.
		guard end <= text.count, !text[start].isContinuation, end == text.count || !text[end].isContinuation else { return false }

		if kind.isBlock {
			return (start == 0 || text[start - 1] == lineEnd) && (end == text.count || text[end] == lineEnd)
		}

		return !kind.isWithinLine || !text[range].contains(lineEnd)
	}

	/// Whether both can apply to the same characters.
	fileprivate func canOverlap(with other: TextStyle) -> Bool {
		let slots = [kind.slot, other.kind.slot]

		if slots[0] == slots[1] || slots.contains(.pre) { return false }

		if slots.contains(.code) {
			return slots.contains(.link) || kind.isBlock || other.kind.isBlock
		}

		// One can be inside the other one.
		if kind.isBlock, other.kind.isBlock {
			return range.clamped(to: other.range) == range || other.range.clamped(to: range) == other.range
		}

		return true
	}

	static func attribute(for styles: [TextStyle]) -> String {
		styles.map { style in
			let (name, argument) = style.kind.parts

			return "\(name):\(style.range.lowerBound),\(style.range.count)" + (argument.map { ":\($0)" } ?? "")
		}.joined(separator: " ")
	}

	/// Whether a server would refuse so much of it.
	static func isTooLong(_ attribute: String) -> Bool {
		attribute.utf8.count > maximumLength
	}
}

extension [TextStyle] {
	/// In an order that only depends on what the text looks like: what is about lines comes first, and what encloses it before that.
	var inUsualOrder: Self {
		func key(_ style: TextStyle) -> (Int, Int, Int) {
			(style.range.lowerBound, style.kind.isBlock ? -style.range.count : 0, style.kind.slot.rawValue)
		}

		return sorted { key($0) < key($1) }
	}

	/// Sorted by their start, without those that overlap with an earlier one where that is not allowed.
	var withoutConflicts: Self {
		// Of each slot, only the last one can overlap with what follows.
		var latest: [TextStyle.Kind.Slot: TextStyle] = [:]

		return enumerated().sorted { ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset) }.map(\.element).filter { style in
			guard latest.values.allSatisfy({ !$0.range.overlaps(style.range) || $0.canOverlap(with: style) }) else { return false }

			latest[style.kind.slot] = style

			return true
		}
	}
}

private extension UInt8 {
	var isContinuation: Bool {
		self & 0xC0 == 0x80
	}
}
