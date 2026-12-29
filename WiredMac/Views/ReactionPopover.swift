import SwiftUI

/// Shows the panel for the reactions beside a line of the chat.
@MainActor
final class ReactionPopover: NSObject, NSPopoverDelegate {
	/// How long the pointer has to rest on a reaction until its names are shown.
	static let delay = Duration.milliseconds(600)

	private var popover: NSPopover?
	private(set) var isHint = false

	/// `content` makes the view, and gets what closes it.
	func show(at area: NSRect, in view: NSView, isHint: Bool = false, content: (@escaping (_ wantsMore: Bool) -> Void) -> AnyView, more: @escaping () -> Void = {}) {
		close()

		let popover = NSPopover()

		self.isHint = isHint
		popover.behavior = isHint ? .semitransient : .transient
		popover.delegate = self
		popover.contentViewController = NSHostingController(rootView: content { [weak self] wantsMore in
			self?.close()

			if wantsMore {
				more()
			}
		})
		popover.show(relativeTo: area, of: view, preferredEdge: .maxY)
		self.popover = popover
	}

	var isShown: Bool { popover?.isShown == true }

	func close() {
		popover?.close()
		popover = nil
	}

	/// The user can also close it with a click elsewhere. The view in it holds the session.
	func popoverDidClose(_ notification: Notification) {
		if notification.object as? NSPopover === popover {
			popover = nil
		}
	}
}

/// Takes the emoji that the user chooses in the picker of the system, which types it into the view with the focus.
final class EmojiCatcher: NSTextView {
	private var receive: ((String) -> Void)?
	private weak var previousResponder: NSResponder?

	/// Opens the picker beside an area.
	static func pick(in view: NSView, at area: NSRect, _ receive: @escaping (String) -> Void) {
		if catchEmoji(in: view, at: area, receive) != nil {
			NSApp.orderFrontCharacterPalette(nil)
		}
	}

	/// Without the picker, the user can also type an emoji.
	static func catchEmoji(in view: NSView, at area: NSRect, _ receive: @escaping (String) -> Void) -> EmojiCatcher? {
		guard let window = view.window else { return nil }

		let catcher = EmojiCatcher(frame: NSRect(x: area.minX, y: area.minY, width: 1, height: max(area.height, 16)))

		catcher.drawsBackground = false
		catcher.insertionPointColor = .clear
		catcher.receive = receive
		catcher.previousResponder = window.firstResponder
		catcher.setAccessibilityLabel(String(localized: "Choose an emoji"))
		view.addSubview(catcher)
		window.makeFirstResponder(catcher)

		return catcher
	}

	override func insertText(_ string: Any, replacementRange: NSRange) {
		let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
		let receive = receive

		end()

		if Reaction.isValid(text) {
			receive?(text)
		} else {
			NSSound.beep()
		}
	}

	override func doCommand(by selector: Selector) {
		end()
	}

	override func resignFirstResponder() -> Bool {
		let result = super.resignFirstResponder()

		if result, receive != nil {
			receive = nil
			// The window is still changing its first responder.
			Task { removeFromSuperview() }
		}

		return result
	}

	private func end() {
		guard receive != nil else { return }

		receive = nil
		window?.makeFirstResponder(previousResponder)
		removeFromSuperview()
	}
}
