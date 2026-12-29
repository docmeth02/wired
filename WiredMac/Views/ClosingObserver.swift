import SwiftUI

/// Calls `action` when the window closes that it is in.
struct ClosingObserver: NSViewRepresentable {
	let action: () -> Void

	func makeNSView(context: Context) -> ObserverView {
		ObserverView()
	}

	func updateNSView(_ view: ObserverView, context: Context) {
		view.action = action
	}

	final class ObserverView: NSView {
		var action: () -> Void = {}

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			NotificationCenter.default.removeObserver(self)

			if let window {
				NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification,
					object: window)
			}
		}

		@objc private func windowWillClose(_ notification: Notification) {
			action()
		}
	}
}
