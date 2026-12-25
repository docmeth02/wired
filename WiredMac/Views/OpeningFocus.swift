import SwiftUI

extension NSApplication {
	/// Whether the user moves through the sidebar or the conversations with the keys, which must not lose the focus to
	/// what is shown on the way. The Return key opens something to use it.
	var isMovingThroughList: Bool {
		guard let event = currentEvent, event.type == .keyDown, !event.modifierFlags.contains(.command),
			event.specialKey != .carriageReturn, event.specialKey != .enter,
			let table = event.window?.firstResponder as? NSTableView else { return false }

		return !(table is FileTableView)
	}
}

extension View {
	/// Gives the focus to this view when the page or sheet opens, so that the keys work at once.
	func focusedOnOpening(_ isWanted: Bool = true) -> some View {
		modifier(OpeningFocus(isWanted: isWanted))
	}
}

private struct OpeningFocus: ViewModifier {
	let isWanted: Bool

	@FocusState private var isFocused

	func body(content: Content) -> some View {
		content
			.focused($isFocused)
			.onAppear {
				if isWanted, !NSApp.isMovingThroughList {
					isFocused = true
				}
			}
	}
}
