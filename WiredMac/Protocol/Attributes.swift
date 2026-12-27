import Foundation

/// Values with a name, such as the fields "key=value" at the end of a message.
struct Attributes {
	private let values: [String: String]

	/// If a key is repeated, the first one counts. What has no "=" is left out, and so are the values that are not valid.
	init(_ strings: some Sequence<String>, isValid: (String) -> Bool = { _ in true }) {
		values = Dictionary(strings.compactMap(Self.pair).filter { isValid($0.1) }, uniquingKeysWith: { first, _ in first })
	}

	subscript(key: String) -> String? {
		values[key]
	}

	/// `nil` if it is missing or neither yes nor no.
	func flag(_ key: String) -> Bool? {
		switch values[key] {
		case "1": true
		case "0": false
		default: nil
		}
	}

	/// A number of entries or a place in a list, small enough to calculate with.
	func count(_ key: String) -> Int? {
		(number(key) as UInt32?).map(Int.init)
	}

	func number<Number: FixedWidthInteger>(_ key: String) -> Number? {
		values[key].flatMap { $0.isNumber ? Number($0) : nil }
	}

	func date(_ key: String) -> Date? {
		values[key].flatMap(Date.init(protocolString:))
	}

	/// A character could consist of the "=" and what follows it, so this looks at the bytes.
	private static func pair(_ string: String) -> (String, String)? {
		guard let separator = string.utf8.firstIndex(of: UInt8(ascii: "=")) else { return nil }

		return (String(string[..<separator]), String(string[string.utf8.index(after: separator)...]))
	}
}

extension String {
	/// Whether this has only digits. Initializers of numbers also accept a sign.
	var isNumber: Bool {
		!isEmpty && utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
	}
}
