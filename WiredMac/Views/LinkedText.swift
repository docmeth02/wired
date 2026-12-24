import SwiftUI

/// Text from others, in which web and Wired addresses can be clicked.
struct LinkedText: View {
	let text: String

	var body: some View {
		Text(attributedText)
			.textSelection(.enabled)
	}

	private var attributedText: AttributedString {
		var result = AttributedString()
		var position = text.startIndex

		for link in TextLink.all(in: text) {
			var linkText = AttributedString(text[link.range])

			linkText.link = link.url
			linkText.underlineStyle = .single
			result += AttributedString(text[position..<link.range.lowerBound]) + linkText
			position = link.range.upperBound
		}

		return result + AttributedString(text[position...])
	}
}
