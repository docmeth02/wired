import SwiftUI

extension View {
	/// Tells whether this is in a window of which something can be seen, also if another application is in front.
	func onVisibilityChange(perform action: @escaping (Bool) -> Void) -> some View {
		background(WindowVisibility(action: action))
			.onDisappear { action(false) }
	}
}

private struct WindowVisibility: NSViewRepresentable {
	let action: (Bool) -> Void

	final class View: NSView {
		var action: (Bool) -> Void = { _ in }
		private var isVisible = false

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)

			if let window {
				NotificationCenter.default.addObserver(self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification, object: window)
			}

			update()
		}

		@objc private func update() {
			let isVisible = window?.occlusionState.contains(.visible) == true

			if isVisible != self.isVisible {
				self.isVisible = isVisible
				action(isVisible)
			}
		}
	}

	func makeNSView(context: Context) -> View {
		View()
	}

	func updateNSView(_ view: View, context: Context) {
		view.action = action
	}
}
