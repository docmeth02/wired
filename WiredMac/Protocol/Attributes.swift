/// Values with a name, such as the fields "key=value" at the end of a message.
struct Attributes {
	private let values: [String: String]

	/// If a key is repeated, the first one counts. What has no "=" is left out.
	init(_ strings: some Sequence<String>) {
		values = Dictionary(strings.compactMap(Self.pair), uniquingKeysWith: { first, _ in first })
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

	func number<Number: FixedWidthInteger>(_ key: String) -> Number? {
		values[key].flatMap { Number($0) }
	}

	/// A character could consist of the "=" and what follows it, so this looks at the bytes.
	private static func pair(_ string: String) -> (String, String)? {
		guard let separator = string.utf8.firstIndex(of: UInt8(ascii: "=")) else { return nil }

		return (String(string[..<separator]), String(string[string.utf8.index(after: separator)...]))
	}
}
