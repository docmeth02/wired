import Foundation

/// The emoji and their names, such as "smile", which are the same in every language.
struct EmojiNames: Sendable {
	struct Entry: Hashable, Sendable {
		let emoji: String
		let name: String
	}

	/// Read as soon as it is needed.
	static let all = EmojiNames(EmojiTable.text)

	private static let colon = Character(":").utf16.first
	private static let maximumLength = 60

	private var entries: [Entry] = []
	private var emoji: [String: String] = [:]

	init(_ table: String) {
		for line in table.split(separator: "\n") {
			let words = line.split(separator: " ").map(String.init)

			for name in words.dropFirst() {
				entries.append(Entry(emoji: words[0], name: name))
				emoji[name] = words[0]
			}
		}
	}

	subscript(name: String) -> String? {
		emoji[name.lowercased()]
	}

	/// The emoji with a name that has a word with this beginning. Those that begin with it are first, and short ones before long ones.
	func suggestions(for text: String, count: Int) -> [Entry] {
		let text = text.lowercased(), word = "_" + text
		var suggestions: [Entry] = []

		func rank(_ entry: Entry) -> Int { entry.name.utf8.count + (entry.name.hasPrefix(text) ? 0 : Self.maximumLength) }

		for entry in entries.filter({ $0.name.hasPrefix(text) || $0.name.contains(word) }).sorted(by: { rank($0) < rank($1) })
			where suggestions.count < count && !suggestions.contains(where: { $0.emoji == entry.emoji }) {
			suggestions.append(entry)
		}

		return suggestions
	}

	/// Where a name before a position begins, with its colon. The colon is not a part of something else, such as a time or an address.
	static func range(in text: NSString, before end: Int) -> NSRange? {
		var position = end

		while position > max(end - maximumLength, 0) {
			position -= 1

			let character = text.character(at: position)

			if character == colon {
				return canFollow(text, position) ? NSRange(location: position, length: end - position) : nil
			}

			guard isPartOfName(character) else { return nil }
		}

		return nil
	}

	/// Whether the name could go on with the character at this position.
	static func continues(_ text: NSString, at position: Int) -> Bool {
		position < text.length && isPartOfName(text.character(at: position))
	}

	private static func isPartOfName(_ character: unichar) -> Bool {
		UnicodeScalar(character).map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || "_+-".unicodeScalars.contains($0)) } == true
	}

	/// Whether a name can begin here: at the start, after a space, something that opens like a bracket, or another emoji, but not in an
	/// address of the web.
	private static func canFollow(_ text: NSString, _ position: Int) -> Bool {
		guard position > 0, let last = text.substring(with: text.rangeOfComposedCharacterSequence(at: position - 1)).last else { return true }

		let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: position))
		let word = space.location == NSNotFound ? 0 : NSMaxRange(space)

		guard text.range(of: "://", range: NSRange(location: word, length: position - word)).location == NSNotFound else { return false }

		return last.isWhitespace || last == "\"" || last == "'" || Reaction.isValid(String(last))
			|| last.unicodeScalars.allSatisfy { [.openPunctuation, .initialPunctuation].contains($0.properties.generalCategory) }
	}
}
