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

	/// The smileys that stand by themselves, so that addresses and code stay as they are, and their pictures.
	static func all(in text: String) -> [(range: Range<String.Index>, picture: String)] {
		text.split(separator: " ").compactMap { word in
			pictures[word.lowercased()].map { (word.startIndex..<word.endIndex, $0) }
		}
	}
}
