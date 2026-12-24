import Foundation

/// A web or Wired address within a text.
struct TextLink: Equatable {
	// Swift's own regular expressions are too slow for a long chat.
	private static let expression = {
		do {
			return try NSRegularExpression(pattern: #"\b(?:(?:https?|wired|wiredtracker)://|www\.)[^\s<>"]+"#, options: .caseInsensitive)
		} catch {
			preconditionFailure("\(error)")
		}
	}()

	private static let maximumLength = 2000

	var range: Range<String.Index>
	var url: URL

	/// Finds the links of a text from others. Other kinds of URLs are left alone, because they could open anything.
	static func all(in text: String) -> [TextLink] {
		expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
			guard match.range.length <= maximumLength, let range = Range(match.range, in: text) else { return nil }

			var link = text[range]
			let hasBracket = link.contains("(")

			while let last = link.last, ".,;:!?'…".contains(last) || last == ")" && !hasBracket {
				link.removeLast()
			}

			let hasScheme = link.contains("://")

			guard let url = URL(string: (hasScheme ? "" : "https://") + link), let host = url.host(), !host.isEmpty else { return nil }

			return TextLink(range: link.startIndex..<link.endIndex, url: url)
		}
	}
}
