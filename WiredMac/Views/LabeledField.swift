import SwiftUI

/// A field with its name above.
struct LabeledField<Content: View>: View {
	private let title: LocalizedStringKey
	private let content: Content

	init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
		self.title = title
		self.content = content()
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 3) {
			Text(title)
				.font(.callout)
				.foregroundStyle(.secondary)
				.accessibilityHidden(true)
			content
		}
	}
}
