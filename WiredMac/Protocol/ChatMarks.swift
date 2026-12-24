import Foundation

extension Highlight {
	/// Where the text has this word, in any case.
	func ranges(in string: String) -> [Range<String.Index>] {
		var ranges: [Range<String.Index>] = []
		var start = string.startIndex

		while !text.isEmpty, let range = string.range(of: text, options: .caseInsensitive, range: start..<string.endIndex), !range.isEmpty {
			ranges.append(range)
			start = range.upperBound
		}

		return ranges
	}
}

/// The pictures for smileys.
enum Smileys {
	private static let pictures: [String: String] = [
		"🙂": ":-) :)", "😉": ";-) ;)", "🙁": ":-( :(", "😕": ":-/ :/", "😮": ":-O :O", "😄": ":-D :D", "😘": ":-* :*", "😛": ":-P :P",
		"🤐": ":-X :X", "🤑": ":-$ :$", "😳": ":-[ :[", "😬": ":-! :!", "😢": ":'( :'/ :-c :c", "😠": ">:I >:-i >:o >:c", "😎": "8-) 8)",
		"😇": "O:-) O:)",
	].reduce(into: [String: String]()) { result, smiley in
		for text in smiley.value.split(separator: " ") {
			result[text.lowercased()] = smiley.key
		}
	}

	/// Replaces the smileys that stand by themselves, so that addresses and code stay as they are.
	static func replace(in text: String) -> String {
		text.split(separator: " ", omittingEmptySubsequences: false).map { pictures[$0.lowercased()] ?? String($0) }.joined(separator: " ")
	}
}
