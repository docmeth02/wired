import AppKit
import SwiftUI

/// A field for text that is sent with Return. It grows with its text.
struct InputField: View {
	/// What the user asks for with a key.
	enum Key {
		case send, sendAction, complete, previous, next
		/// An arrow with the Option key, which looks for what was sent.
		case previousSent, nextSent
		/// Empties the field, which it does itself if the key is not used.
		case clear
		/// A key that moves through the text above the field.
		case scroll(Selector)
	}

	@Binding var text: FormattedText
	let prompt: String
	/// What the user has to know about the text.
	var note: String?
	/// Whether the text can have formatting.
	var takesFormatting = false
	/// What its lines can be then.
	var lineFormats = Set(LineFormat.allCases)
	var characterLimit = Int.max
	/// The space around the field.
	var insets = EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
	/// What the text belongs to, if it is not a new one. The field takes the focus for it, and Escape also ends it without text.
	var editedID: AnyHashable?
	var heights = 36.0...150.0
	/// Whether the Return key sends the text. Otherwise it begins a new line.
	var sendsWithReturn = true
	/// Whether Shift-Return begins a new line, because the server keeps the lines together.
	var takesLines = false
	/// Returns whether the key was used.
	let onKey: (Key) -> Bool

	@Environment(\.isEnabled) private var isEnabled
	@Environment(FormattingFocus.self) private var formattingFocus: FormattingFocus?
	@State private var formatter = TextFormatter(font: InputTextField.font)

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			InputTextField(text: $text, prompt: prompt, characterLimit: characterLimit, takesFormatting: takesFormatting, lineFormats: lineFormats, isEnabled: isEnabled,
				editedID: editedID, formatter: formatter, formattingFocus: formattingFocus, heights: heights, sendsWithReturn: sendsWithReturn, takesLines: takesLines,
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
		.padding(insets)
		.sheet(isPresented: $formatter.isEditingLink) { LinkEditor(formatter: formatter) }
	}
}

/// A field for several lines without formatting in a sheet, which Escape closes.
struct PlainInputField: View {
	@Binding var text: String
	let prompt: String
	let height: Double
	let cancel: () -> Void

	var body: some View {
		InputField(text: Binding(get: { FormattedText(text) }, set: { text = $0.string }), prompt: prompt, insets: EdgeInsets(), heights: height...height,
			sendsWithReturn: false) { key in
			guard case .clear = key else { return false }

			cancel()

			return true
		}
	}
}

private struct InputTextField: NSViewRepresentable {
	static let font = NSFont.systemFont(ofSize: 15)
	private static let inset = NSSize(width: 9, height: 9)

	@Binding var text: FormattedText
	let prompt: String
	let characterLimit: Int
	let takesFormatting: Bool
	let lineFormats: Set<LineFormat>
	let isEnabled: Bool
	let editedID: AnyHashable?
	let formatter: TextFormatter
	let formattingFocus: FormattingFocus?
	let heights: ClosedRange<Double>
	let sendsWithReturn: Bool
	let takesLines: Bool
	let onKey: (InputField.Key) -> Bool

	@Environment(\.pictureTarget) private var pictureTarget
	@Environment(\.replacesEmojiNames) private var replacesEmojiNames

	func makeNSView(context: Context) -> NSScrollView {
		let textView = PromptTextView(usingTextLayoutManager: false)
		let scrollView = NSScrollView()

		textView.font = Self.font
		textView.textColor = .labelColor
		textView.isRichText = false
		textView.importsGraphics = false
		textView.usesFontPanel = false
		textView.formatter = formatter
		formatter.textView = textView
		textView.allowsUndo = true
		textView.drawsBackground = false
		textView.textContainerInset = Self.inset
		textView.isVerticallyResizable = true
		textView.autoresizingMask = .width
		textView.isAutomaticQuoteSubstitutionEnabled = false
		textView.isAutomaticDashSubstitutionEnabled = false
		textView.delegate = context.coordinator
		// The system can keep the last text view of a window, which must not hold the session.
		textView.onOptionArrow = { [weak textView, weak coordinator = context.coordinator] key in
			textView.map { coordinator?.receive(key, in: $0) == true } == true
		}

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

		context.coordinator.updateFormatting(of: textView)
		context.coordinator.updateText(of: textView)
		textView.prompt = prompt
		textView.takesLines = takesLines
		textView.emojiTyping.isOn = replacesEmojiNames

		if textView.pictureTarget != pictureTarget {
			textView.pictureTarget = pictureTarget
			textView.updateDragTypeRegistration()
		}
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
		let content = NSMutableAttributedString(attributedString: text.styles.isEmpty ? NSAttributedString(string: text.string, attributes: [.font: Self.font]) :
			formatter.attributedText(text))

		content.append(NSAttributedString(string: " ", attributes: [.font: Self.font]))

		let height = content
			.boundingRect(with: NSSize(width: max(width - padding, 1), height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
			.height + 2 * Self.inset.height

		return CGSize(width: width, height: Double(height.rounded(.up)).clamped(to: heights))
	}

	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}

	@MainActor
	final class Coordinator: NSObject, NSTextViewDelegate {
		var field: InputTextField

		/// Only has what was typed since the text was last replaced, because the ranges of the rest are wrong.
		private let undoManager = UndoManager()
		/// The text of the view.
		private var shown = FormattedText()

		init(_ field: InputTextField) {
			self.field = field
		}

		/// Shows the text of the model, but doesn't disturb an input method that is still composing.
		func updateText(of textView: NSTextView) {
			let text = field.text

			guard shown != text, !textView.hasMarkedText() else { return }

			show(text, in: textView)
		}

		private func show(_ text: FormattedText, in textView: NSTextView) {
			let formatter = field.formatter

			textView.breakUndoCoalescing()

			textView.textStorage?.setAttributedString(formatter.attributedText(text))
			shown = text
			textView.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
			textView.typingAttributes = formatter.typingAttributes([:])
			undoManager.removeAllActions()
			formatter.updateState()
			textView.needsDisplay = true
		}

		/// The server can begin or cease to take formatting while the field is shown.
		func updateFormatting(of textView: NSTextView) {
			let formatter = field.formatter

			formatter.focus = field.formattingFocus
			formatter.characterLimit = field.characterLimit

			if formatter.lineFormats != field.lineFormats {
				formatter.lineFormats = field.lineFormats
			}

			if formatter.isEnabled != field.takesFormatting, !textView.hasMarkedText() {
				textView.isRichText = field.takesFormatting
				formatter.isEnabled = field.takesFormatting
				show(field.text, in: textView)
			}
		}

		func textView(_ textView: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
			field.formatter.typingAttributes(new)
		}

		func textViewDidChangeSelection(_ notification: Notification) {
			field.formatter.updateState()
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
				(textView as? PromptTextView)?.insertPart(String(replacementString.prefix(room)), at: range)
			}

			return false
		}

		func textDidChange(_ notification: Notification) {
			guard let textView = notification.object as? NSTextView else { return }

			field.formatter.textChanged()
			shown = field.formatter.isEnabled ? textView.textStorage.map(field.formatter.text) ?? FormattedText() : FormattedText(textView.string)
			field.text = shown
			textView.needsDisplay = true
		}

		func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
			let isUsed = perform(selector, in: textView)

			// SwiftUI doesn't see a change that is undone at once, as when text is typed and sent.
			updateText(of: textView)

			return isUsed
		}

		func receive(_ key: InputField.Key, in textView: NSTextView) -> Bool {
			let isUsed = field.onKey(key)

			updateText(of: textView)

			return isUsed
		}

		/// Without formatting, the view does it.
		private func insertNewline() -> Bool {
			if field.formatter.isEnabled {
				field.formatter.insertNewline()
			}

			return field.formatter.isEnabled
		}

		private func perform(_ selector: Selector, in textView: NSTextView) -> Bool {
			switch selector {
			case #selector(NSResponder.insertNewline):
				guard field.sendsWithReturn else { return insertNewline() }

				_ = field.onKey(.send)

				return true

			case #selector(NSResponder.insertNewlineIgnoringFieldEditor):
				return field.onKey(.sendAction) || insertNewline()

			case #selector(NSResponder.insertLineBreak):
				return insertNewline()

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
					field.text = FormattedText()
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
final class PromptTextView: NSTextView {
	weak var formatter: TextFormatter?
	var takesLines = false
	/// Returns whether the key was used.
	var onOptionArrow: ((InputField.Key) -> Bool)?
	/// What takes pictures, which are never a part of the text.
	var pictureTarget: PictureTarget?

	private(set) lazy var emojiTyping = EmojiTyping(self)

	var prompt = "" {
		didSet {
			if prompt != oldValue {
				needsDisplay = true
			}
		}
	}

	override func draw(_ dirtyRect: NSRect) {
		drawBlocks(in: dirtyRect, withMarks: true)
		super.draw(dirtyRect)

		if string.isEmpty {
			let font = InputTextField.font
			let area = bounds.insetBy(dx: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), dy: textContainerInset.height)
			let style = NSMutableParagraphStyle()

			style.lineBreakMode = .byTruncatingTail
			NSAttributedString(string: prompt, attributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor, .paragraphStyle: style])
				.draw(in: area)
		}
	}

	/// The system makes no difference between Return with and without Shift, and makes two commands of an arrow with Option.
	override func keyDown(with event: NSEvent) {
		if takesLines, !hasMarkedText(), event.isShiftReturn {
			doCommand(by: #selector(insertLineBreak))
		} else if !hasMarkedText(), let key = event.optionArrow, onOptionArrow?(key) == true {
			return
		} else {
			super.keyDown(with: event)
		}
	}

	override func insertText(_ string: Any, replacementRange: NSRange) {
		emojiTyping.type(string) { super.insertText(string, replacementRange: replacementRange) }
	}

	/// Inserts what was not typed, or not completely.
	fileprivate func insertPart(_ text: String, at range: NSRange) {
		super.insertText(text, replacementRange: range)
	}

	override func didChangeText() {
		super.didChangeText()
		emojiTyping.textChanged()
	}

	override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
		super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
		emojiTyping.update()
	}

	override func doCommand(by selector: Selector) {
		if !emojiTyping.use(selector) {
			super.doCommand(by: selector)
		}
	}

	override func viewWillStartLiveResize() {
		super.viewWillStartLiveResize()
		emojiTyping.close()
	}

	/// Takes the focus, so that the user can type at once.
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()

		if !NSApp.isMovingThroughList {
			window?.makeFirstResponder(self)
		}

		let center = NotificationCenter.default

		center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
		center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)

		if let window {
			center.addObserver(self, selector: #selector(updateFocus), name: NSWindow.didBecomeKeyNotification, object: window)
			center.addObserver(self, selector: #selector(loseFocus), name: NSWindow.didResignKeyNotification, object: window)
		} else {
			loseFocus()
		}
	}

	@objc private func updateFocus() {
		formatter?.updateFocus()
	}

	@objc private func loseFocus() {
		formatter?.loseFocus()
		emojiTyping.close()
	}

	override func becomeFirstResponder() -> Bool {
		defer { DispatchQueue.main.async { [weak self] in self?.formatter?.updateFocus() } }

		return super.becomeFirstResponder()
	}

	override func resignFirstResponder() -> Bool {
		defer { loseFocus() }

		return super.resignFirstResponder()
	}

	// MARK: - Pasteboard

	private var takesFormatting: Bool { formatter?.isEnabled == true }

	/// Pages of the web are not taken, because those could load something, and pictures and files only beside the text.
	override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
		takesFormatting ? [.wiredText, .rtf, .string] : super.readablePasteboardTypes
	}

	private static let pictureTypes = [.fileURL] + NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) }

	override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
		super.acceptableDragTypes + (pictureTarget == nil ? [] : Self.pictureTypes)
	}

	/// Returns whether there were pictures.
	private func takePictures(from pasteboard: NSPasteboard) -> Bool {
		guard isEditable, let pictureTarget, case let pictures = pasteboard.pictures, !pictures.isEmpty else { return false }

		pictureTarget.add(pictures)

		return true
	}

	override func paste(_ sender: Any?) {
		if !takePictures(from: .general) {
			super.paste(sender)
		}
	}

	override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
		if item.action == #selector(paste), isEditable, pictureTarget != nil, NSPasteboard.general.hasPictures { return true }

		return super.validateUserInterfaceItem(item)
	}

	override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
		hasPictures(sender) ? .copy : super.draggingEntered(sender)
	}

	override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
		hasPictures(sender) ? .copy : super.draggingUpdated(sender)
	}

	override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
		takePictures(from: sender.draggingPasteboard) || super.performDragOperation(sender)
	}

	private func hasPictures(_ info: any NSDraggingInfo) -> Bool {
		isEditable && pictureTarget != nil && info.draggingPasteboard.hasPictures
	}

	override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
		takesFormatting ? [.wiredText, .rtf, .string] : super.writablePasteboardTypes
	}

	override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
		guard takesFormatting, let formatter else { return super.readSelection(from: pasteboard, type: type) }

		var text: FormattedText?

		switch type {
		case .string:
			// It becomes a part of the text around it.
			guard let string = pasteboard.string(forType: type) else { return false }

			insertPart(string, at: selectedRange())

			return true
		case .wiredText:
			text = pasteboard.data(forType: type).flatMap { try? JSONDecoder().decode(PastedText.self, from: $0) }?.formattedText
		case .rtf:
			text = pasteboard.data(forType: type).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }.map { FormattedText($0) }
		default: break
		}

		guard let text else { return false }

		formatter.insert(text)

		return true
	}

	override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
		guard takesFormatting, let formatter, let selection = textStorage?.attributedSubstring(from: selectedRange()), selection.length > 0 else {
			return super.writeSelection(to: pasteboard, types: types)
		}

		pasteboard.declareTypes([.wiredText, .rtf, .string], owner: nil)

		if let data = try? JSONEncoder().encode(PastedText(formatter.text(of: selection))) {
			pasteboard.setData(data, forType: .wiredText)
		}

		pasteboard.setData(selection.rtf(from: NSRange(location: 0, length: selection.length)), forType: .rtf)

		return pasteboard.setString(selection.string, forType: .string)
	}

	// MARK: - Menu

	/// The menu of the system has fonts, which nobody else would see.
	override func menu(for event: NSEvent) -> NSMenu? {
		guard let menu = super.menu(for: event), let formatter, takesFormatting else { return super.menu(for: event) }

		for item in menu.items where item.submenu?.items.contains(where: { $0.action.map(Self.fontActions.contains) == true }) == true {
			menu.removeItem(item)
		}

		let item = NSMenuItem(title: String(localized: "Format"), action: nil, keyEquivalent: "")

		item.submenu = formatter.menu
		menu.addItem(item)

		return menu
	}

	private static let fontActions = [#selector(NSFontManager.orderFrontFontPanel), #selector(NSTextView.changeLayoutOrientation)]
}

private extension NSEvent {
	var isShiftReturn: Bool {
		charactersIgnoringModifiers.map { ["\r", "\u{3}"].contains($0) } == true
			&& modifiers == .shift
	}

	var optionArrow: InputField.Key? {
		guard modifiers == .option else { return nil }

		return switch specialKey {
		case .upArrow: .previousSent
		case .downArrow: .nextSent
		default: nil
		}
	}

	private var modifiers: ModifierFlags {
		modifierFlags.intersection([.shift, .control, .option, .command])
	}
}

extension NSPasteboard.PasteboardType {
	/// Text with its formatting, for fields of this application.
	static let wiredText = NSPasteboard.PasteboardType("com.zanka.WiredMac.formatted-text")
}

private extension TextFormatter {
	/// The formats for the menu of the field.
	var menu: NSMenu {
		let menu = NSMenu(), colors = NSMenu()

		func add(_ title: String, to menu: NSMenu, isOn: Bool = false, isEnabled: Bool = true, action: @escaping () -> Void) {
			let item = ActionMenuItem(title, isEnabled: isEnabled, action: action)

			item.state = isOn ? .on : .off
			menu.addItem(item)
		}

		menu.autoenablesItems = false
		colors.autoenablesItems = false

		for format in CharacterFormat.allCases {
			add(format.title, to: menu, isOn: has(format), isEnabled: canFormatCharacters) { self.toggle(format) }
		}

		for color in TextColor.allCases {
			add(color.title, to: colors, isOn: style.color == color) { self.setColor(self.style.color == color ? nil : color) }
			colors.items.last?.image = color.image
		}

		add(String(localized: "Color"), to: menu, isEnabled: canFormatCharacters) {}
		menu.items.last?.submenu = colors
		add(String(localized: "Link…"), to: menu, isEnabled: canFormatCharacters) { self.isEditingLink = true }
		menu.addItem(.separator())

		for format in LineFormat.allCases {
			add(format.title, to: menu, isOn: has(format), isEnabled: lineFormats.contains(format)) { self.toggle(format) }
		}

		menu.addItem(.separator())
		add(String(localized: "Remove Formatting"), to: menu) { self.removeFormatting() }

		return menu
	}
}
