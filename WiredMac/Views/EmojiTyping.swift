import SwiftUI

/// Replaces the names of emoji that are typed in a field, such as :smile:, and suggests some.
@MainActor
final class EmojiTyping: NSObject {
	private static let maximumCount = 6

	var isOn = true {
		didSet {
			if !isOn {
				close()
			}
		}
	}

	private unowned let textView: PromptTextView
	private var hasChanged = false
	/// The name for which the user has closed the list.
	private var closedLocation: Int?
	private var suggestions: [EmojiNames.Entry] = []
	private var chosen = 0
	private lazy var panel = SuggestionPanel()

	init(_ textView: PromptTextView) {
		self.textView = textView
		super.init()
	}

	// MARK: - Typing

	/// Lets the field insert what was typed.
	func type(_ text: Any, insert: () -> Void) {
		hasChanged = false
		insert()

		// There can be no room for it.
		guard hasChanged, isOn, let text = text as? String, text.count == 1 else { return }

		if text == ":" {
			closedLocation = nil
			replaceName()
		} else if suggestions.isEmpty {
			suggest()
		}
	}

	func textChanged() {
		hasChanged = true
		update()
	}

	/// The list belongs to the name before the insertion point.
	@objc func update() {
		if !suggestions.isEmpty {
			suggest()
		}
	}

	private func name(before end: Int) -> (text: String, range: NSRange)? {
		let text = textView.string as NSString

		guard !textView.hasMarkedText(), let range = EmojiNames.range(in: text, before: end), textView.formatter?.hasLiteralText(in: range) == false else { return nil }

		return (text.substring(with: NSRange(location: range.location + 1, length: range.length - 1)), range)
	}

	private func replaceName() {
		let end = textView.selectedRange().location - 1

		if let (name, range) = name(before: end), let emoji = EmojiNames.all[name] {
			replace(NSRange(location: range.location, length: range.length + 1), with: emoji)
		}
	}

	private func replace(_ range: NSRange, with emoji: String) {
		close()
		textView.breakUndoCoalescing()

		// The name comes back with the first step, and only then goes what was typed at the same time.
		if let undoManager = textView.undoManager, undoManager.groupsByEvent, undoManager.groupingLevel == 1 {
			undoManager.endUndoGrouping()
			undoManager.beginUndoGrouping()
		}

		deselectAfterUndo()
		textView.formatter?.replace(range, with: emoji)
	}

	/// What is typed after an undo would replace the name if that stayed selected.
	private func deselectAfterUndo() {
		// The last action that is undone is the first one that was registered.
		textView.undoManager?.registerUndo(withTarget: self) { typing in
			typing.textView.setSelectedRange(NSRange(location: typing.textView.selectedRange().upperBound, length: 0))
			typing.deselectAfterUndo()
		}
	}

	// MARK: - Suggestions

	private func suggest() {
		let selection = textView.selectedRange()

		guard selection.length == 0, !EmojiNames.continues(textView.string as NSString, at: selection.location), let (name, range) = name(before: selection.location),
			name.count > 1, range.location != closedLocation, let window = textView.window,
			case let suggestions = EmojiNames.all.suggestions(for: name, count: Self.maximumCount), !suggestions.isEmpty else { return close() }

		if suggestions != self.suggestions {
			let isNew = self.suggestions.isEmpty

			(self.suggestions, chosen) = (suggestions, 0)
			announce(isNew)

			if isNew {
				// The field grows with its text.
				NotificationCenter.default.addObserver(self, selector: #selector(update), name: NSView.frameDidChangeNotification, object: textView.enclosingScrollView)
			}
		}

		show()
		panel.place(at: textView.firstRect(forCharacterRange: range, actualRange: nil), in: window)
	}

	private func show() {
		panel.show(SuggestionList(suggestions: suggestions, chosen: chosen) { [weak self] in self?.take($0) })
	}

	private func announce(_ isNew: Bool) {
		let text = "\(suggestions[chosen].emoji) \(suggestions[chosen].name)"

		Announcer.announce(isNew ? String(localized: "Suggested emoji: \(text)") : text, priority: .high)
	}

	func close() {
		guard !suggestions.isEmpty else { return }

		suggestions = []
		NotificationCenter.default.removeObserver(self)
		panel.parent?.removeChildWindow(panel)
		panel.orderOut(nil)
	}

	private func take(_ index: Int) {
		guard suggestions.indices.contains(index), let (_, range) = name(before: textView.selectedRange().location) else { return close() }

		replace(range, with: suggestions[index].emoji)
	}

	/// The keys for the list. Returns whether it has used one.
	func use(_ selector: Selector) -> Bool {
		guard !suggestions.isEmpty else { return false }

		switch selector {
		case #selector(NSResponder.moveUp), #selector(NSResponder.moveDown):
			let step = selector == #selector(NSResponder.moveUp) ? suggestions.count - 1 : 1

			chosen = (chosen + step) % suggestions.count
			announce(false)
			show()
		case #selector(NSResponder.insertNewline), #selector(NSResponder.insertNewlineIgnoringFieldEditor), #selector(NSResponder.insertTab):
			take(chosen)
		case #selector(NSResponder.cancelOperation):
			closedLocation = name(before: textView.selectedRange().location)?.range.location
			close()
		default:
			return false
		}

		return true
	}
}

/// A window beside the text, because the list can need more room than there is in that of the field. It never takes the keys.
private final class SuggestionPanel: NSPanel {
	private final class ListView: NSHostingView<SuggestionList?> {
		override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
	}

	private let list = ListView(rootView: nil)

	init() {
		super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
		isReleasedWhenClosed = false
		isOpaque = false
		backgroundColor = .clear
		hasShadow = true
		animationBehavior = .none
		contentView = list
	}

	func show(_ suggestions: SuggestionList) {
		list.rootView = suggestions
	}

	/// Puts the list above the name, or below it if there is no room, and keeps it within the sides of the window.
	func place(at name: NSRect, in window: NSWindow) {
		let size = list.fittingSize, screen = window.screen?.visibleFrame
		let sides = screen.map(window.frame.intersection) ?? window.frame
		let hasRoom = screen.map { name.maxY + 4 + size.height <= $0.maxY } != false

		appearance = window.effectiveAppearance
		setFrame(NSRect(x: max(min(name.minX - 10, sides.maxX - size.width - 4), sides.minX + 4), y: hasRoom ? name.maxY + 4 : name.minY - 4 - size.height,
			width: size.width, height: size.height), display: true)

		if parent !== window {
			window.addChildWindow(self, ordered: .above)
		}
	}
}

private struct SuggestionList: View {
	let suggestions: [EmojiNames.Entry]
	let chosen: Int
	let take: (Int) -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
				Button { take(index) } label: {
					HStack(spacing: 8) {
						Text(verbatim: suggestion.emoji)
						Text(verbatim: suggestion.name)
							.lineLimit(1)
							.foregroundStyle(index == chosen ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
					}
					.padding(.horizontal, 8)
					.padding(.vertical, 4)
					.frame(maxWidth: .infinity, alignment: .leading)
					.background(index == chosen ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: .rect(cornerRadius: 5))
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
				.accessibilityLabel(Text(verbatim: "\(suggestion.emoji) \(suggestion.name)"))
				.accessibilityAddTraits(index == chosen ? .isSelected : [])
			}
		}
		.padding(5)
		.frame(minWidth: 160)
		.fixedSize()
		.background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
		.overlay {
			RoundedRectangle(cornerRadius: 9)
				.strokeBorder(.separator)
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Suggested emoji")
	}
}

extension EnvironmentValues {
	/// Whether the fields for text take names of emoji.
	@Entry var replacesEmojiNames = true
}
