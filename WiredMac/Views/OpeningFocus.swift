import SwiftUI

extension NSApplication {
	/// Whether the user moves through the sidebar with the keys, which must not lose the focus to the pages on the way.
	var isMovingThroughSidebar: Bool {
		guard let event = currentEvent, event.type == .keyDown, !event.modifierFlags.contains(.command),
			let table = keyWindow?.firstResponder as? NSTableView else { return false }

		return !(table is FileTableView)
	}
}

extension View {
	/// Gives the focus to this view when the page or sheet opens, so that the keys work at once.
	func focusedOnOpening() -> some View {
		modifier(OpeningFocus())
	}
}

private struct OpeningFocus: ViewModifier {
	@FocusState private var isFocused

	func body(content: Content) -> some View {
		content
			.focused($isFocused)
			.onAppear {
				if !NSApp.isMovingThroughSidebar {
					isFocused = true
				}
			}
	}
}
