import SwiftUI

/// The common look of the sheets: a title, the content and buttons at the lower right.
struct SheetFrame<Content: View, Buttons: View>: View {
	private let title: LocalizedStringKey
	private let width: SheetWidth
	private let content: Content
	private let buttons: Buttons

	init(_ title: LocalizedStringKey, width: SheetWidth = .form, @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons) {
		self.title = title
		self.width = width
		self.content = content()
		self.buttons = buttons()
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text(title)
				.font(.headline)
				.accessibilityAddTraits(.isHeader)

			content

			HStack {
				Spacer()
				buttons
			}
		}
		.textFieldStyle(.roundedBorder)
		.sheetFrame(width)
	}
}

enum SheetWidth: CGFloat {
	/// For some fields or a question.
	case form = 400
	/// For longer texts.
	case text = 500
	/// For a table.
	case table = 640
}

extension View {
	func sheetFrame(_ width: SheetWidth) -> some View {
		padding(20)
			.frame(width: width.rawValue)
	}
}
