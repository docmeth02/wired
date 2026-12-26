import AppKit

/// An item of a menu that calls a function.
final class ActionMenuItem: NSMenuItem {
	private let perform: () -> Void

	init(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) {
		perform = action
		super.init(title: title, action: #selector(performAction), keyEquivalent: "")
		target = self
		self.isEnabled = isEnabled
	}

	@available(*, unavailable)
	required init(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	@objc private func performAction() {
		perform()
	}
}
