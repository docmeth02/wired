import SwiftUI

/// The emoji whose names begin with what was typed.
struct SuggestionList: View {
	let suggestions: [EmojiNames.Entry]
	let chosen: Int
	let take: (Int) -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
				Button { take(index) } label: {
					HStack(spacing: 8) {
						Text(verbatim: suggestion.emoji)
						Text(verbatim: suggestion.name)
							.lineLimit(1)
							.foregroundStyle(index == chosen ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
					}
					.padding(.horizontal, 8)
					.padding(.vertical, 4)
					.frame(maxWidth: .infinity, alignment: .leading)
					.background(index == chosen ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: .rect(cornerRadius: 5))
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
				.accessibilityLabel(Text(verbatim: "\(suggestion.emoji) \(suggestion.name)"))
				.accessibilityAddTraits(index == chosen ? .isSelected : [])
			}
		}
		.padding(5)
		.frame(minWidth: 160)
		.fixedSize()
		.background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
		.overlay {
			RoundedRectangle(cornerRadius: 9)
				.strokeBorder(.separator)
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Suggested emoji")
	}
}

extension EnvironmentValues {
	/// Whether the fields for text take names of emoji.
	@Entry var replacesEmojiNames = true
}
