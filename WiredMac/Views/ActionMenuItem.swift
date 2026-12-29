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

	/// An action with others below it.
	@MainActor convenience init(_ action: TranscriptAction) {
		self.init(action.title, action: action.perform)
		state = action.isOn ? .on : .off

		if !action.children.isEmpty {
			let menu = NSMenu(title: action.title)

			menu.items = action.children.map(ActionMenuItem.init)
			submenu = menu
		}
	}

	@available(*, unavailable)
	required init(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	@objc private func performAction() {
		perform()
	}
}
