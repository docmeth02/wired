import Foundation

/// The message lacks something it can't do without, such as a valid user ID.
struct MalformedMessage: Error {}

/// The fields of a message. Old servers leave out later fields, which are read as empty.
struct Fields {
	private static let maximumBytes = 1000

	private let values: [String]

	init(_ string: String) {
		values = string.split(separator: "\u{1C}", omittingEmptySubsequences: false).map(String.init)
	}

	subscript(index: Int) -> String {
		index < values.count ? values[index] : ""
	}

	func line(_ index: Int) -> String {
		self[index].printableLine
	}

	/// A line about a user, of whom a server can have many. Nobody writes more.
	func shortLine(_ index: Int) -> String {
		self[index].prefix(bytes: Self.maximumBytes).printableLine
	}

	func text(_ index: Int) -> String {
		self[index].printableText
	}

	/// Text with the formatting that the attributes have for it.
	func formattedText(_ index: Int, _ attributes: Attributes, isLine: Bool = false) -> FormattedText {
		FormattedText(received: self[index], style: attributes["style"], isLine: isLine)
	}

	/// What follows the fields that are defined by their position.
	func attributes(from index: Int) -> Attributes {
		Attributes(values.dropFirst(index))
	}

	func flag(_ index: Int) -> Bool {
		self[index] == "1"
	}

	func number<Number: FixedWidthInteger>(_ index: Int) throws -> Number {
		guard let number = Number(self[index]) else { throw MalformedMessage() }

		return number
	}

	func optionalNumber<Number: FixedWidthInteger>(_ index: Int) -> Number? {
		Number(self[index])
	}

	func date(_ index: Int) -> Date? {
		Date(protocolString: self[index])
	}

	/// The data of an image, which has not been checked.
	func image(_ index: Int) -> Data? {
		guard let data = Data(base64Encoded: self[index], options: .ignoreUnknownCharacters), !data.isEmpty else { return nil }

		return data
	}

	/// The picture of a user, if it can be used.
	func icon(_ index: Int) -> Icon? {
		image(index).flatMap(Icon.init)
	}
}

extension Date {
	init?(protocolString: String) {
		try? self.init(protocolString, strategy: Date.ISO8601FormatStyle(timeZoneSeparator: .colon))
	}

	var protocolString: String {
		formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current))
	}
}
