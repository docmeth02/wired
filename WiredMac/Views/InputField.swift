import AppKit
import SwiftUI

/// A field for text that is sent with Return. It grows with its text.
struct InputField: View {
	/// What the user asks for with a key.
	enum Key {
		case send, sendAction, complete, previous, next
		/// Empties the field, which it does itself if the key is not used.
		case clear
		/// A key that moves through the text above the field.
		case scroll(Selector)
	}

	@Binding var text: String
	let prompt: String
	/// What the user has to know about the text.
	var note: String?
	var characterLimit = Int.max
	/// What the text belongs to, if it is not a new one. The field takes the focus for it, and Escape also ends it without text.
	var editedID: AnyHashable?
	/// Returns whether the key was used.
	let onKey: (Key) -> Bool

	@Environment(\.isEnabled) private var isEnabled

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			InputTextField(text: $text, prompt: prompt, characterLimit: characterLimit, isEnabled: isEnabled, editedID: editedID,
				onKey: onKey)
				.background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
				.overlay {
					RoundedRectangle(cornerRadius: 8)
						.strokeBorder(.separator)
				}

			if let note {
				Label(note, systemImage: "exclamationmark.triangle")
					.font(.callout)
					.foregroundStyle(.secondary)
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
	}
}

private struct InputTextField: NSViewRepresentable {
	private static let heights = 36.0...150.0
	private static let font = NSFont.systemFont(ofSize: 15)
	private static let inset = NSSize(width: 9, height: 9)

	@Binding var text: String
	let prompt: String
	let characterLimit: Int
	let isEnabled: Bool
	let editedID: AnyHashable?
	let onKey: (InputField.Key) -> Bool

	func makeNSView(context: Context) -> NSScrollView {
		let textView = PromptTextView(usingTextLayoutManager: false)
		let scrollView = NSScrollView()

		textView.font = Self.font
		textView.textColor = .labelColor
		textView.isRichText = false
		textView.allowsUndo = true
		textView.drawsBackground = false
		textView.textContainerInset = Self.inset
		textView.isVerticallyResizable = true
		textView.autoresizingMask = .width
		textView.isAutomaticQuoteSubstitutionEnabled = false
		textView.isAutomaticDashSubstitutionEnabled = false
		textView.delegate = context.coordinator

		scrollView.drawsBackground = false
		scrollView.hasVerticalScroller = true
		scrollView.autohidesScrollers = true
		scrollView.documentView = textView

		return scrollView
	}

	func updateNSView(_ scrollView: NSScrollView, context: Context) {
		let isFocusRequested = editedID != nil && editedID != context.coordinator.field.editedID

		context.coordinator.field = self

		guard let textView = scrollView.documentView as? PromptTextView else { return }

		context.coordinator.updateText(of: textView)
		textView.prompt = prompt
		textView.isEditable = isEnabled
		textView.setAccessibilityLabel(prompt)

		if isFocusRequested {
			textView.window?.makeFirstResponder(textView)
		}
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
		let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 200, height: 0)).width
		let padding = 2 * (Self.inset.width + 5)
		// An empty last line counts as well.
		let height = NSAttributedString(string: text + " ", attributes: [.font: Self.font])
			.boundingRect(with: NSSize(width: max(width - padding, 1), height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
			.height + 2 * Self.inset.height

		return CGSize(width: width, height: min(max(height.rounded(.up), Self.heights.lowerBound), Self.heights.upperBound))
	}

	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}

	@MainActor
	final class Coordinator: NSObject, NSTextViewDelegate {
		var field: InputTextField

		/// Only has what was typed since the text was last replaced, because the ranges of the rest are wrong.
		private let undoManager = UndoManager()

		init(_ field: InputTextField) {
			self.field = field
		}

		/// Shows the text of the model, but doesn't disturb an input method that is still composing.
		func updateText(of textView: NSTextView) {
			let text = field.text

			guard textView.string != text, !textView.hasMarkedText() else { return }

			textView.breakUndoCoalescing()
			textView.string = text
			textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
			undoManager.removeAllActions()
		}

		func undoManager(for view: NSTextView) -> UndoManager? {
			undoManager
		}

		/// Inserts only as much as there is room for.
		func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
			guard let replacementString, !textView.hasMarkedText(), let replaced = Range(range, in: textView.string) else { return true }

			let room = max(field.characterLimit - textView.string.count + textView.string[replaced].count, 0)

			guard replacementString.count > room else { return true }

			NSSound.beep()

			if room > 0 {
				textView.insertText(String(replacementString.prefix(room)), replacementRange: range)
			}

			return false
		}

		func textDidChange(_ notification: Notification) {
			guard let textView = notification.object as? NSTextView else { return }

			field.text = textView.string
			textView.needsDisplay = true
		}

		func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
			let isUsed = perform(selector, in: textView)

			// SwiftUI doesn't see a change that is undone at once, as when text is typed and sent.
			updateText(of: textView)

			return isUsed
		}

		private func perform(_ selector: Selector, in textView: NSTextView) -> Bool {
			switch selector {
			case #selector(NSResponder.insertNewline):
				_ = field.onKey(.send)

				return true

			case #selector(NSResponder.insertNewlineIgnoringFieldEditor):
				return field.onKey(.sendAction)

			case #selector(NSResponder.insertTab):
				if textView.string.isEmpty || !field.onKey(.complete) {
					textView.window?.selectNextKeyView(nil)
				}

				return true

			case #selector(NSResponder.insertBacktab):
				textView.window?.selectPreviousKeyView(nil)

				return true

			case #selector(NSResponder.cancelOperation):
				guard !textView.string.isEmpty || field.editedID != nil else { return false }

				if !field.onKey(.clear) {
					field.text = ""
				}

				return true

			case #selector(NSResponder.moveUp):
				return textView.isInFirstLine && field.onKey(.previous)

			case #selector(NSResponder.moveDown):
				return textView.isInLastLine && field.onKey(.next)

			case #selector(NSResponder.scrollPageUp), #selector(NSResponder.pageUp):
				return field.onKey(.scroll(#selector(NSResponder.scrollPageUp)))

			case #selector(NSResponder.scrollPageDown), #selector(NSResponder.pageDown):
				return field.onKey(.scroll(#selector(NSResponder.scrollPageDown)))

			case #selector(NSResponder.scrollToBeginningOfDocument), #selector(NSResponder.moveToBeginningOfDocument):
				return field.onKey(.scroll(#selector(NSResponder.scrollToBeginningOfDocument)))

			case #selector(NSResponder.scrollToEndOfDocument), #selector(NSResponder.moveToEndOfDocument):
				return field.onKey(.scroll(#selector(NSResponder.scrollToEndOfDocument)))

			default:
				return false
			}
		}
	}
}

private extension NSTextView {
	var isInFirstLine: Bool {
		linePosition(at: selectedRange().location) == linePosition(at: 0)
	}

	var isInLastLine: Bool {
		linePosition(at: selectedRange().upperBound) == linePosition(at: textStorage?.length ?? 0)
	}

	/// The position of the line, which can also be a part of a long paragraph.
	private func linePosition(at location: Int) -> Double {
		guard let layoutManager, let length = textStorage?.length, length > 0 else { return 0 }

		if location == length, layoutManager.extraLineFragmentTextContainer != nil {
			return layoutManager.extraLineFragmentRect.minY
		}

		let glyph = layoutManager.glyphIndexForCharacter(at: min(location, length - 1))

		return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
	}
}

/// A text view that says what it is for while it is empty.
private final class PromptTextView: NSTextView {
	var prompt = "" {
		didSet {
			if prompt != oldValue {
				needsDisplay = true
			}
		}
	}

	override func draw(_ dirtyRect: NSRect) {
		super.draw(dirtyRect)

		if string.isEmpty, let font {
			let area = bounds.insetBy(dx: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), dy: textContainerInset.height)
			let style = NSMutableParagraphStyle()

			style.lineBreakMode = .byTruncatingTail
			NSAttributedString(string: prompt, attributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor, .paragraphStyle: style])
				.draw(in: area)
		}
	}

	/// Takes the focus, so that the user can type at once.
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()

		if !NSApp.isMovingThroughList {
			window?.makeFirstResponder(self)
		}
	}
}
