import SwiftUI

/// Opens the links in a text, for those who can't click them.
struct LinkActions: View {
	let text: String

	@Environment(\.openURL) private var openURL

	var body: some View {
		ForEach(TextLink.all(in: text), id: \.range.lowerBound) { link in
			Button("Open \(String(text[link.range]))") { openURL(link.url) }
		}
	}
}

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

extension View {
	/// The look of what users write to each other outside of a chat, which has settings for it.
	func chatText() -> some View {
		font(.system(size: 15))
			.lineSpacing(3)
	}
}
