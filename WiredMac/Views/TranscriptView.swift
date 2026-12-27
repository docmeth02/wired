import AppKit
import SwiftUI

/// The text of a chat. It is one text view, so that the user can select, copy and search over many messages.
struct TranscriptView: NSViewRepresentable {
	let transcript: Transcript
	let look: ChatLook
	/// The entry above which a line shows how far the user has read.
	var firstUnreadID: Transcript.Entry.ID?
	/// What can be done with an entry, for its menu.
	var actions: (Transcript.Entry.ID) -> [TranscriptAction] = { _ in [] }
	let controller: TranscriptController

	@Environment(\.openURL) private var openURL
	@Environment(LinkOpener.self) private var opener: LinkOpener?

	func makeNSView(context: Context) -> TranscriptContainer {
		TranscriptContainer()
	}

	func updateNSView(_ container: TranscriptContainer, context: Context) {
		controller.openURL = openURL
		controller.linkOpener = opener
		controller.actions = actions
		container.show(controller.scrollView)
		controller.show(transcript, with: look)
		controller.markEntry(firstUnreadID)
	}
}

/// Something that can be done with an entry.
struct TranscriptAction {
	var title: String
	var perform: @MainActor () -> Void
}

/// What decides how a chat looks.
struct ChatLook: Equatable {
	var appearance = ChatAppearance()
	var options = ChatOptions()
}

extension Transcript {
	/// The text for a file, with the font that the user has chosen. The colors are those for a white background.
	@MainActor
	func richText(with look: ChatLook) throws -> Data {
		var look = look

		look.appearance.textColor = nil
		look.appearance.backgroundColor = nil
		look.appearance.isCompact = true
		look.options.showsTimes = false
		look.options.pauseMinutes = nil

		let style = TranscriptStyle(look)
		let text = NSMutableAttributedString()

		for entry in entries {
			text.append(style.text(forFile: entry))
		}

		var result: Result<Data, any Error> = .success(Data())

		NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
			result = Result {
				try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
			}
		}

		return try result.get()
	}
}

/// Holds the text view of a chat, which outlives this view.
final class TranscriptContainer: NSView {
	fileprivate func show(_ view: NSView) {
		if view.superview != self {
			subviews.forEach { $0.removeFromSuperview() }
			addSubview(view)
			needsLayout = true
		}
	}

	override func layout() {
		super.layout()

		if !bounds.isEmpty {
			subviews.first?.frame = bounds
		}
	}
}

/// The text view of a chat. It is kept while another page is shown, with its position and selection.
@MainActor
final class TranscriptController: NSObject, NSTextViewDelegate {
	fileprivate let scrollView = TranscriptScrollView()
	fileprivate var openURL: OpenURLAction?
	fileprivate weak var linkOpener: LinkOpener?
	fileprivate var actions: (Transcript.Entry.ID) -> [TranscriptAction] = { _ in [] }

	/// What is less than so many screens away is nearby.
	private static let nearbyScreens = 2
	/// How much is visible above the entry where the user begins.
	private static let openingMargin = 60.0

	/// Whether the user sees the end of the text, where new lines appear.
	private(set) var isAtEnd = true
	/// The entry that the user will see first, until the view can show it.
	private var openingID: Transcript.Entry.ID?
	private let didReachEnd: () -> Void
	private let didMove: () -> Void
	private let didSelect: (Transcript.Entry.ID?) -> Void
	/// Whether the position is not that of the user, because the text is changing.
	private var isUpdating = false

	var textView: NSTextView { transcriptView }
	private let transcriptView = TranscriptTextView(usingTextLayoutManager: false)
	private var look: ChatLook?
	/// The entries in the text view.
	private var shown: [ShownEntry] = []
	private var shownRevision = 0

	/// `didReachEnd` is called whenever the user sees the end of the text, `didMove` whenever another part of it is visible or
	/// has changed, and `didSelect` with the entry where the selection begins.
	init(didReachEnd: @escaping () -> Void = {}, didMove: @escaping () -> Void = {}, didSelect: @escaping (Transcript.Entry.ID?) -> Void = { _ in }) {
		self.didReachEnd = didReachEnd
		self.didMove = didMove
		self.didSelect = didSelect
		super.init()

		textView.isEditable = false
		textView.isSelectable = true
		textView.isVerticallyResizable = true
		textView.autoresizingMask = .width
		textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
		textView.textContainerInset = NSSize(width: 15, height: 14)
		textView.usesFindBar = true
		textView.isIncrementalSearchingEnabled = true
		textView.layoutManager?.allowsNonContiguousLayout = true
		textView.setAccessibilityLabel(String(localized: "Chat"))
		textView.delegate = self
		transcriptView.controller = self

		scrollView.controller = self
		scrollView.hasVerticalScroller = true
		scrollView.documentView = textView
		scrollView.contentView.postsBoundsChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(updatePosition), name: NSView.boundsDidChangeNotification,
			object: scrollView.contentView)
		textView.postsFrameChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(textSizeChanged), name: NSView.frameDidChangeNotification, object: textView)
	}

	/// The height is only an estimate until all of the text is laid out, which must not leave the user above the end.
	@objc private func textSizeChanged() {
		if !isUpdating {
			keepEnd {}
		}
	}

	/// Makes a change after which the user still sees the end of the text, or still doesn't.
	fileprivate func keepEnd(_ change: () -> Void) {
		let isOpening = openingID != nil

		isUpdating = true
		change()
		restorePosition()
		isUpdating = false

		// The user sees the first lines only now, for example because they came before the view had a size.
		if isOpening {
			updatePosition()
		}
	}

	/// Goes to where the user has to begin, or to the end if the user was there.
	private func restorePosition() {
		if let id = openingID {
			guard !scrollView.documentVisibleRect.isEmpty, let character = character(ofEntry: id) else { return }

			openingID = nil
			textView.show(ReadingPosition(character: character, offset: -Self.openingMargin))
			isAtEnd = textView.isScrolledToEnd
		} else if isAtEnd {
			textView.scrollToEndOfDocument(nil)
		}
	}

	@objc private func updatePosition() {
		// The first lines come before the view has a size.
		guard !isUpdating, openingID == nil, !scrollView.documentVisibleRect.isEmpty else { return }

		isAtEnd = textView.isScrolledToEnd

		if isAtEnd {
			didReachEnd()
		}

		didMove()
	}

	func scrollToEnd() {
		openingID = nil
		textView.scrollToEndOfDocument(nil)
	}

	/// Draws a line above an entry, or none.
	fileprivate func markEntry(_ id: Transcript.Entry.ID?) {
		let character = id.flatMap { character(ofEntry: $0) } ?? 0

		// There is nothing to separate at the beginning.
		transcriptView.markedCharacter = character > 0 ? character : nil
	}

	/// Adds and removes only what has changed since the last time.
	fileprivate func show(_ transcript: Transcript, with look: ChatLook) {
		guard let storage = textView.textStorage else { return }

		isUpdating = true

		defer {
			isUpdating = false
			updatePosition()
			updateSelection()
		}

		let style = TranscriptStyle(look)
		let entries = transcript.entries
		let isNewLook = look != self.look
		let changes: [Change]

		if isNewLook {
			changes = [Change(old: 0..<shown.count, new: 0..<entries.count)]
		} else if transcript.revision == shownRevision {
			changes = entries.count > shown.count ? [Change(old: shown.count..<shown.count, new: shown.count..<entries.count)] : []
		} else {
			changes = Change.all(from: shown.map(\.key), to: entries.indices.map { Key(entries, at: $0) })
		}

		shownRevision = transcript.revision

		if isNewLook {
			self.look = look
			style.apply(to: textView)
			transcriptView.blockColor = style.color
		}

		guard !changes.isEmpty else { return }

		let anchor = isAtEnd || openingID != nil ? nil : anchor(for: changes, isNewLook: isNewLook)
		var (index, location, shift) = (shown.count, storage.length, 0)

		func move(to newIndex: Int) {
			while index > newIndex {
				index -= 1
				location -= shown[index].length
			}
		}

		// From the end to the start, so that the positions before a change stay the same. One edit for all would reach from the
		// first to the last one: the text between them would be laid out again, and lose the selection. Even an empty change at
		// the start would lay out the whole text again.
		for change in changes.reversed() where !change.old.isEmpty || !change.new.isEmpty {
			let text = NSMutableAttributedString()
			let new = change.new.map { offset in
				let index = entries.startIndex + offset
				let (entryText, separatorLength) = style.text(for: entries[index], after: index > entries.startIndex ? entries[index - 1] : nil)

				text.append(entryText)

				return ShownEntry(key: Key(entries, at: index), length: entryText.length, separatorLength: separatorLength)
			}

			move(to: change.old.upperBound)

			let end = location

			move(to: change.old.lowerBound)

			let range = NSRange(location: location, length: end - location)

			storage.replaceCharacters(in: range, with: text)
			shown.replaceSubrange(change.old, with: new)

			if let anchor, change.old.upperBound <= anchor.index {
				shift += text.length - range.length
			}
		}

		if let anchor {
			let start = anchor.isKept ? nil : character(ofEntry: anchor.id)

			textView.show(ReadingPosition(character: min(start ?? anchor.position.character + shift, max(storage.length - 1, 0)),
				offset: start == nil ? anchor.position.offset : 0))
		} else {
			restorePosition()
		}
	}

	/// A line that stays where it is while the text around it changes.
	private struct Anchor {
		/// The entry with its index before the change.
		var id: Transcript.Entry.ID
		var index: Int
		/// Whether its text stays the same.
		var isKept: Bool
		var position: ReadingPosition
	}

	/// The first visible entry whose text stays the same. If there is none, the first one that is visible.
	private func anchor(for changes: [Change], isNewLook: Bool) -> Anchor? {
		guard let range = textView.visibleCharacters, let position = textView.readingPosition(of: range.location) else { return nil }

		var start = 0
		var first: Anchor?

		for (index, entry) in shown.enumerated() {
			defer { start += entry.length }

			guard start + entry.length > range.location else { continue }
			guard start < NSMaxRange(range) else { break }

			let isKept = !isNewLook && !changes.contains { $0.old.contains(index) }

			// The last visible character of the entry before can be the one that ends its line.
			if first == nil {
				first = Anchor(id: entry.key.id, index: index, isKept: isKept, position: position)

				if isKept { break }
			} else if isKept, let position = textView.readingPosition(of: start + entry.separatorLength) {
				return Anchor(id: entry.key.id, index: index, isKept: true, position: position)
			}
		}

		return first
	}

	/// Where the text of an entry begins, after what separates it from the one before.
	private func character(ofEntry id: Transcript.Entry.ID) -> Int? {
		var start = 0

		for entry in shown {
			if entry.key.id == id { return start + entry.separatorLength }

			start += entry.length
		}

		return nil
	}

	fileprivate func entryID(at character: Int) -> Transcript.Entry.ID? {
		var end = 0

		return shown.first { entry in
			end += entry.length

			return character < end
		}?.key.id
	}

	// MARK: - Position

	/// Shows an entry near the top as soon as it is there, or the end of the text if all that follows fits.
	func open(at id: Transcript.Entry.ID) {
		openingID = id
		isAtEnd = false
		keepEnd {}
	}

	/// Whether the user is reading close to an entry or above it, so that what comes before it is needed soon. Without an
	/// entry, there is nothing to read yet.
	func isReading(near id: Transcript.Entry.ID?) -> Bool {
		guard textView.window != nil, openingID == nil, !scrollView.documentVisibleRect.isEmpty else { return false }
		guard let id else { return true }
		guard let range = textView.visibleCharacters, let character = character(ofEntry: id) else { return false }

		return range.location <= character + Self.nearbyScreens * range.length
	}

	/// The last entry that the user sees at least a part of.
	var lastVisibleID: Transcript.Entry.ID? {
		guard openingID == nil else { return nil }

		return textView.visibleCharacters.flatMap { entryID(at: max(NSMaxRange($0) - 1, $0.location)) }
	}

	func textViewDidChangeSelection(_ notification: Notification) {
		if !isUpdating {
			updateSelection()
		}
	}

	private func updateSelection() {
		let range = textView.selectedRange()

		didSelect(range.length > 0 ? entryID(at: range.location) : nil)
	}

	func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
		var range = NSRange()

		if let storage = textView.textStorage, let address = storage.attribute(.linkAddress, at: index, longestEffectiveRange: &range,
			in: NSRange(location: 0, length: storage.length)) as? LinkAddress {
			if let openURL {
				linkOpener?.open(address, text: storage.mutableString.substring(with: range), with: openURL)
			}
		} else if let url = link as? URL {
			openURL?(url)
		}

		return true
	}

	/// Lets the text view perform an action such as scrolling a page.
	func perform(_ action: Selector) {
		textView.tryToPerform(action, with: nil)
	}

	func find(_ action: NSTextFinder.Action) {
		let item = NSMenuItem()

		item.tag = action.rawValue
		textView.performTextFinderAction(item)
	}
}

/// An entry in the text view. It begins with what separates it from the one before.
private struct ShownEntry {
	let key: Key
	let length: Int
	let separatorLength: Int
}

/// What decides how the text of an entry looks: the entry itself, and the one before it.
private struct Key: Hashable {
	let id: Transcript.Entry.ID
	let revision: Int
	let previousID: Transcript.Entry.ID?
	let previousRevision: Int?

	init(_ entries: ArraySlice<Transcript.Entry>, at index: Int) {
		let entry = entries[index]
		let previous = index > entries.startIndex ? entries[index - 1] : nil

		(id, revision, previousID, previousRevision) = (entry.id, entry.revision, previous?.id, previous?.revision)
	}
}

/// Entries that take the place of others.
private struct Change {
	var old: Range<Int>
	var new: Range<Int>

	/// Usually there is only something new at one place, so the rest is only compared.
	static func all(from old: [Key], to new: [Key]) -> [Change] {
		let prefix = zip(old, new).prefix { $0 == $1 }.count
		let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
		let (oldEnd, newEnd) = (old.count - suffix, new.count - suffix)
		let obsolete = Set(old[prefix..<oldEnd]), added = Set(new[prefix..<newEnd])
		var changes: [Change] = []
		var (oldIndex, newIndex) = (prefix, prefix)

		while oldIndex < oldEnd || newIndex < newEnd {
			let (oldStart, newStart) = (oldIndex, newIndex)

			while oldIndex < oldEnd, !added.contains(old[oldIndex]) { oldIndex += 1 }
			while newIndex < newEnd, !obsolete.contains(new[newIndex]) { newIndex += 1 }

			if oldIndex > oldStart || newIndex > newStart {
				changes.append(Change(old: oldStart..<oldIndex, new: newStart..<newIndex))
			} else if oldIndex < oldEnd, newIndex < newEnd, old[oldIndex] == new[newIndex] {
				(oldIndex, newIndex) = (oldIndex + 1, newIndex + 1)
			} else {
				// The order is another one.
				changes.append(Change(old: oldIndex..<oldEnd, new: newIndex..<newEnd))

				break
			}
		}

		return changes
	}
}

/// A line that the user sees. The height of the text above is only an estimate, which changes.
private struct ReadingPosition {
	var character: Int
	/// How far the line begins above the start of the visible area.
	var offset: Double
}

extension NSTextView {
	/// What the user sees of the text.
	var visibleCharacters: NSRange? {
		guard let layoutManager, let textContainer, !string.isEmpty else { return nil }

		// More layout could move the text before its position is known.
		let area = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
		let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: area, in: textContainer)

		guard glyphs.length == 0 else { return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil) }

		return NSRange(location: layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: area.origin, in: textContainer)), length: 1)
	}
}

private extension NSTextView {
	/// This does not depend on whether something covers a part of the view.
	var isScrolledToEnd: Bool {
		(enclosingScrollView?.documentVisibleRect ?? visibleRect).maxY >= frame.maxY - 10
	}

	/// Where the line with a character is now.
	func readingPosition(of character: Int) -> ReadingPosition? {
		guard let layoutManager, character < textStorage?.length ?? 0 else { return nil }

		let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: character), effectiveRange: nil)

		return ReadingPosition(character: character, offset: visibleRect.minY - line.minY)
	}

	func show(_ position: ReadingPosition) {
		guard let layoutManager, let textContainer, position.character >= 0,
			position.character < textStorage?.length ?? 0 else { return }

		let glyph = layoutManager.glyphIndexForCharacter(at: position.character)

		// Laying out the area around the line may move the line.
		for _ in 0..<5 {
			let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
			let origin = NSPoint(x: 0, y: line.minY + position.offset)

			scroll(origin)
			layoutManager.ensureLayout(forBoundingRect: visibleRect, in: textContainer)

			if layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY == line.minY { break }
		}
	}
}

/// Keeps showing the end of the text when the size of the window changes.
private final class TranscriptScrollView: NSScrollView {
	weak var controller: TranscriptController?

	override func setFrameSize(_ size: NSSize) {
		controller?.keepEnd { super.setFrameSize(size) }
	}
}

/// Draws the pictures of the users beside the text, so that they are not part of it.
private final class TranscriptTextView: NSTextView {
	weak var controller: TranscriptController?
	/// For what is drawn beside quotations and behind text of fixed width.
	var blockColor = NSColor.labelColor

	/// The start of the text above which there is a line.
	var markedCharacter: Int? {
		didSet {
			if markedCharacter != oldValue {
				needsDisplay = true
			}
		}
	}

	/// Begins with what can be done with the entry under the pointer.
	override func menu(for event: NSEvent) -> NSMenu? {
		let menu = super.menu(for: event)

		guard let controller, let id = controller.entryID(at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))) else { return menu }

		let actions = controller.actions(id)

		guard !actions.isEmpty else { return menu }

		let result = menu ?? NSMenu()

		result.insertItem(.separator(), at: 0)

		for action in actions.reversed() {
			result.insertItem(ActionMenuItem(action.title, action: action.perform), at: 0)
		}

		return result
	}

	/// Without its look, a quotation needs marks.
	override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
		let result = super.writeSelection(to: pasteboard, types: types)

		if result, let text = textStorage?.attributedSubstring(from: selectedRange()), text.stringWithQuotationMarks != text.string {
			pasteboard.setString(text.stringWithQuotationMarks, forType: .string)
		}

		return result
	}

	override func drawBackground(in rect: NSRect) {
		super.drawBackground(in: rect)

		drawBlocks(in: rect, color: blockColor)

		guard let layoutManager, let textContainer, let textStorage else { return }

		let origin = textContainerOrigin
		// A picture is higher than the line it belongs to.
		let area = rect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -TranscriptStyle.avatarSize)
		let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: area, in: textContainer)
		let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

		textStorage.enumerateAttribute(.speaker, in: characters) { value, range, _ in
			guard let speaker = value as? Person else { return }

			let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
			let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)

			Avatar.draw(nick: speaker.nick, icon: speaker.icon, in: NSRect(x: origin.x + textContainer.lineFragmentPadding,
				y: origin.y + line.maxY - TranscriptStyle.avatarSize / 2 - 2, width: TranscriptStyle.avatarSize, height: TranscriptStyle.avatarSize))
		}

		if let markedCharacter, characters.contains(markedCharacter) {
			let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: markedCharacter), effectiveRange: nil)

			NSColor.controlAccentColor.setFill()
			NSRect(x: origin.x + textContainer.lineFragmentPadding, y: origin.y + line.minY + 1,
				width: line.width - 2 * textContainer.lineFragmentPadding, height: 1).fill()
		}
	}
}

private extension NSAttributedString {
	var stringWithQuotationMarks: String {
		let result = NSMutableString(string: string)
		var starts: [Int] = []

		result.enumerateSubstrings(in: NSRange(location: 0, length: length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
			if range.location < self.length, (self.attribute(.blockLook, at: range.location, effectiveRange: nil) as? BlockLook)?.barIndent != nil {
				starts.append(range.location)
			}
		}

		for start in starts.reversed() {
			result.insert("> ", at: start)
		}

		return result as String
	}

	func containsLink(in range: NSRange) -> Bool {
		var result = false

		enumerateAttribute(.link, in: range) { value, _, stop in
			if value != nil {
				result = true
				stop.pointee = true
			}
		}

		return result
	}
}

private extension NSAttributedString.Key {
	/// Marks the line beside which the picture of a user is drawn.
	static let speaker = NSAttributedString.Key("WiredSpeaker")
}

/// Turns what happens in a chat into text with the look that the user has chosen.
@MainActor
struct TranscriptStyle {
	static let avatarSize = 32.0
	private static let textIndent = 44.0
	/// Longer lines are hard to read.
	private static let maximumWidth = 760.0
	/// After this time, somebody who goes on speaking is named again.
	private static let groupDuration: TimeInterval = 5 * 60
	/// Fingerprints and the like are easier to compare if all characters have the same width.
	private static let digest = /[0-9a-f]{40,}/

	/// How the lines of an entry are arranged.
	private enum Layout {
		case text, continuedText, note, continuedNote
	}

	private let isCompact: Bool
	private let options: ChatOptions
	private let font: NSFont
	/// The looks of what is said, of actions and of notes.
	private let textLook: TextLook
	private let actionLook: TextLook
	private let noteLook: TextLook
	private let nickFont: NSFont
	private let smallFont: NSFont
	private let digestFont: NSFont
	let color: NSColor
	private let secondaryColor: NSColor
	/// Whether the user has chosen colors, which nicks must not disturb.
	private let hasOwnColors: Bool
	let backgroundColor: NSColor
	private let linkColor: NSColor

	init(_ look: ChatLook) {
		let appearance = look.appearance
		let size = appearance.textSize
		let font = appearance.fontName.flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size)
		// A color that fits only one appearance needs a partner that doesn't change either.
		let color = (appearance.textColor ?? appearance.backgroundColor?.opposite).map(NSColor.init)
		let smallSize = max(size - (appearance.isCompact ? 2 : 3), 9)

		isCompact = appearance.isCompact
		options = look.options
		self.font = font
		nickFont = appearance.fontName == nil ? .systemFont(ofSize: size, weight: .semibold) :
			NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
		smallFont = appearance.fontName == nil ? .monospacedDigitSystemFont(ofSize: smallSize, weight: .regular) :
			NSFontManager.shared.convert(font, toSize: smallSize)
		digestFont = .monospacedSystemFont(ofSize: max(smallSize - 1, 9), weight: .regular)
		self.color = color ?? .labelColor
		secondaryColor = color?.withAlphaComponent(0.7) ?? .secondaryLabelColor
		hasOwnColors = color != nil
		backgroundColor = (appearance.backgroundColor ?? appearance.textColor?.opposite).map(NSColor.init) ?? .textBackgroundColor
		linkColor = color ?? .linkColor

		let codeColor = color?.withAlphaComponent(0.1) ?? .quaternarySystemFill

		let looks = [(font, self.color), (NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), secondaryColor), (smallFont, secondaryColor)]
			.map { [backgroundColor] in TextLook(font: $0, color: $1, backgroundColor: backgroundColor, codeColor: codeColor) }

		(textLook, actionLook, noteLook) = (looks[0], looks[1], looks[2])
	}

	func apply(to textView: NSTextView) {
		textView.backgroundColor = backgroundColor
		textView.linkTextAttributes = [
			.foregroundColor: linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand,
		]
	}

	func text(forFile entry: Transcript.Entry) -> NSAttributedString {
		let result = NSMutableAttributedString(attributedString: content(of: entry, isContinued: false))
		var attributes = result.attributes(at: 0, effectiveRange: nil)

		attributes[.link] = nil
		attributes[.font] = smallFont
		attributes[.foregroundColor] = secondaryColor
		result.insert(NSAttributedString(string: "[\(entry.fullDate)] ", attributes: attributes), at: 0)
		result.append(NSAttributedString(string: "\n", attributes: attributes))

		return result
	}

	/// The text begins with what separates it from the entry before.
	func text(for entry: Transcript.Entry, after previous: Transcript.Entry?) -> (text: NSAttributedString, separatorLength: Int) {
		let result = NSMutableAttributedString()
		// What was stored on another day would look as if it was from today.
		let isFromOtherDay = previous == nil && entry.number != nil && !Calendar.current.isDateInToday(entry.date)
		let pause = isFromOtherDay ? dayDescription(entry.date) : previous.flatMap { pauseDescription(from: $0.date, to: entry.date) }

		if previous != nil {
			result.append(NSAttributedString(string: "\n"))
		}

		let separatorLength = result.length

		if let pause {
			let line = NSMutableAttributedString(string: "\(pause)\n", attributes: smallAttributes)

			arrange(line, as: .note, isPause: true)
			result.append(line)
		}

		result.append(content(of: entry, isContinued: pause == nil && previous.map { continues($0, with: entry) } ?? false))

		return (result, separatorLength)
	}

	private var smallAttributes: [NSAttributedString.Key: Any] {
		[.font: smallFont, .foregroundColor: secondaryColor]
	}

	/// The time, if the user wants to see it after such a pause, or the day when a new one has begun. It must stay true, so
	/// it is never "today".
	private func pauseDescription(from start: Date, to end: Date) -> String? {
		if !Calendar.current.isDate(start, inSameDayAs: end) {
			return dayDescription(end)
		}

		guard let minutes = options.pauseMinutes, end.timeIntervalSince(start) >= Double(minutes) * 60 else { return nil }

		return end.timeDescription
	}

	private func dayDescription(_ date: Date) -> String {
		"\(date.formatted(.dateTime.weekday(.wide).day().month(.wide))), \(date.timeDescription)"
	}

	/// Whether the same user goes on speaking, so that the nick needs no repetition, or more happens without anyone speaking.
	private func continues(_ previous: Transcript.Entry, with entry: Transcript.Entry) -> Bool {
		if case .event = previous.content, case .event = entry.content { return true }

		guard case .said(_, let previousNick) = previous.content, case .said(_, let nick) = entry.content else { return false }

		return previousNick == nick && previous.person === entry.person && entry.date.timeIntervalSince(previous.date) < Self.groupDuration
	}

	private func content(of entry: Transcript.Entry, isContinued: Bool) -> NSAttributedString {
		let result = NSMutableAttributedString()

		if isCompact, options.showsTimes {
			result.append(NSAttributedString(string: "\(entry.date.timeDescription)  ", attributes: smallAttributes))
		}

		switch entry.content {
		case .said(let text, let nick) where isCompact:
			result.append(NSAttributedString(string: "\(nick):\(separator(before: text))", attributes: nickAttributes(nick, of: entry.person)))
			result.append(words(text, textLook))
			result.append(editedMark(of: entry))
			arrange(result, as: .text)

		case .said(let text, _) where isContinued:
			result.append(words(text, textLook))
			result.append(editedMark(of: entry))
			arrange(result, as: .continuedText)

		case .said(let text, let nick):
			var attributes = nickAttributes(nick, of: entry.person)

			attributes[.speaker] = entry.person
			result.append(NSAttributedString(string: nick, attributes: attributes))
			result.append(NSAttributedString(string: "  \(entry.date.timeDescription)\n", attributes: smallAttributes))
			arrange(result, as: .text)

			let words = words(text, textLook)

			words.append(editedMark(of: entry))
			arrange(words, as: .continuedText)
			result.append(words)

		case .action(let text, let nick):
			result.append(NSAttributedString(string: nick, attributes: nickAttributes(nick, of: entry.person)))
			result.append(NSAttributedString(string: separator(before: text), attributes: actionLook.plainAttributes))
			result.append(words(text, actionLook))
			result.append(editedMark(of: entry))
			arrange(result, as: .text)

		case .event(let text):
			result.append(NSAttributedString(string: text.string, attributes: smallAttributes))
			format(result, like: text, noteLook)

			for match in result.string.matches(of: Self.digest) {
				result.addAttribute(.font, value: digestFont, range: NSRange(match.range, in: result.string))
			}

			arrange(result, as: isContinued ? .continuedNote : .note)
		}

		return result
	}

	/// If the server tells whether the user is a member, the pointer shows that and the login.
	private func nickAttributes(_ nick: String, of person: Person?) -> [NSAttributedString.Key: Any] {
		var attributes: [NSAttributedString.Key: Any] = [.font: nickFont, .foregroundColor: hasOwnColors ? color : Avatar.textColor(of: nick)]

		if let person, let kind = person.kindDescription {
			attributes[.toolTip] = person.isMember == true ? "\(kind) · \(person.login)" : kind
		}

		return attributes
	}

	private func editedMark(of entry: Transcript.Entry) -> NSAttributedString {
		NSAttributedString(string: entry.isEdited ? " \(Transcript.Item.editedMark)" : "", attributes: smallAttributes)
	}

	/// A quotation or list doesn't begin beside the nick.
	private func separator(before text: FormattedText) -> String {
		text.hasBlocks && text.lines[0].isPlain == false ? "\n" : " "
	}

	/// The text of a user with its formatting, links, highlights and perhaps smileys.
	private func words(_ text: FormattedText, _ look: TextLook) -> NSMutableAttributedString {
		let result = NSMutableAttributedString(string: text.string, attributes: look.plainAttributes)

		format(result, like: text, look)
		markBlocks(in: result, like: text, look)

		if options.showsSmileys {
			let code = text.styles.filter { [.code, .pre].contains($0.kind) }.map { text.characters($0.range) }

			for (range, picture) in Smileys.all(in: text.string).reversed() where !code.contains(where: { $0.overlaps(range) }) {
				result.replaceCharacters(in: NSRange(range, in: text.string), with: picture)
			}
		}

		let string = result.string

		for link in TextLink.all(in: string) {
			let range = NSRange(link.range, in: string)

			// An address in the text must not take the place of the one that a formatted link really has.
			if !result.containsLink(in: range) {
				result.addAttribute(.link, value: link.url, range: range)
			}
		}

		for highlight in options.highlights {
			for range in highlight.ranges(in: string) {
				result.addAttribute(.foregroundColor, value: NSColor(highlight.color), range: NSRange(range, in: string))
			}
		}

		return result
	}

	private func format(_ result: NSMutableAttributedString, like text: FormattedText, _ look: TextLook) {
		for (range, style) in text.formattedParts {
			var attributes = look.attributes(for: style)

			if let link = style.link {
				attributes[.link] = link.url
				attributes[.linkAddress] = link
				attributes[.toolTip] = link.string
			}

			result.addAttributes(attributes, range: NSRange(text.characters(range), in: text.string))
		}
	}

	private func markBlocks(in result: NSMutableAttributedString, like text: FormattedText, _ look: TextLook) {
		guard text.hasBlocks else { return }

		for line in text.lines {
			guard let block = BlockLook(line) else { continue }

			// An empty line only has its end.
			let end = min(line.range.upperBound + 1, text.string.utf8.count)
			let range = NSRange(text.characters(line.range.lowerBound..<end), in: text.string)

			result.addAttribute(.blockLook, value: block, range: range)

			if block.isFixedWidth {
				result.addAttribute(.font, value: look.codeFont, range: range)
			}
		}
	}

	/// Indents the lines of quotations and lists, and gives the items their marks.
	private func arrangeBlocks(in text: NSMutableAttributedString) {
		var blocks: [(BlockLook, NSRange)] = []

		text.enumerateAttribute(.blockLook, in: NSRange(location: 0, length: text.length)) { value, range, _ in
			if let block = value as? BlockLook {
				blocks.append((block, range))
			}
		}

		for (block, range) in blocks.reversed() {
			let line = text.mutableString.paragraphRange(for: range)

			if let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
				text.addAttribute(.paragraphStyle, value: block.arrange(style), range: line)
			}

			if let mark = block.mark {
				var attributes = text.attributes(at: range.location, effectiveRange: nil)

				for key in [NSAttributedString.Key.link, .linkAddress, .toolTip, .backgroundColor, .strikethroughStyle] {
					attributes[key] = nil
				}

				attributes.merge(textLook.plainAttributes) { $1 }
				text.insert(NSAttributedString(string: "\(mark)\t", attributes: attributes), at: range.location)
			}
		}
	}

	/// Indents the lines and gives them room.
	private func arrange(_ text: NSMutableAttributedString, as layout: Layout, isPause: Bool = false) {
		let style = NSMutableParagraphStyle()

		if isCompact {
			style.headIndent = 12
			style.lineSpacing = 2
			style.paragraphSpacingBefore = isPause ? 8 : 3
		} else {
			style.tailIndent = Self.maximumWidth
			style.lineSpacing = (font.pointSize * 0.2).rounded()

			switch layout {
			case .text:
				style.firstLineHeadIndent = Self.textIndent
				style.headIndent = Self.textIndent
				style.paragraphSpacingBefore = 14

			case .continuedText:
				style.firstLineHeadIndent = Self.textIndent
				style.headIndent = Self.textIndent
				style.paragraphSpacingBefore = 2

			case .note:
				style.alignment = .center
				style.paragraphSpacingBefore = isPause ? 20 : 12

			case .continuedNote:
				style.alignment = .center
				style.paragraphSpacingBefore = 1
			}
		}

		let firstLine = text.mutableString.paragraphRange(for: NSRange(location: 0, length: 0))

		text.addAttribute(.paragraphStyle, value: style, range: firstLine)

		// The other lines of the same text belong to the first one.
		if firstLine.length < text.length {
			style.firstLineHeadIndent = style.headIndent
			style.paragraphSpacingBefore = min(style.paragraphSpacingBefore, 3)
			text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: firstLine.length, length: text.length - firstLine.length))
		}

		arrangeBlocks(in: text)
	}
}

private extension ChatAppearance.Color {
	/// Black or white, whichever has more contrast to this color.
	var opposite: Self {
		let value = LinearColor(NSColor(self)).luminance > 0.179 ? 0.0 : 1.0

		return Self(red: value, green: value, blue: value)
	}
}

extension NSColor {
	convenience init(_ color: ChatAppearance.Color) {
		self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
	}
}

extension Settings {
	var chatLook: ChatLook {
		ChatLook(appearance: chatAppearance, options: chatOptions)
	}
}
