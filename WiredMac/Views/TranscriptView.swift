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
	var reactions: TranscriptReactions?
	var pictures: TranscriptPictures?
	/// The picture of a user as it is now.
	var icon: (Person) -> Icon? = { $0.icon }
	/// Changes with what `icon` returns.
	var iconRevision = 0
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
		controller.reactions = reactions
		controller.pictures = pictures
		container.show(controller.scrollView)
		controller.show(transcript, with: look)
		controller.markEntry(firstUnreadID)
		controller.showIcons(icon, revision: iconRevision)
	}
}

/// Something that can be done with an entry.
struct TranscriptAction {
	var title: String
	/// The symbol of a button beside the entry under the pointer. Only frequent actions have one.
	var symbol: String?
	var isOn = false
	/// What the menu offers instead.
	var children: [TranscriptAction] = []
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
	fileprivate var reactions: TranscriptReactions?
	fileprivate var pictures: TranscriptPictures?
	fileprivate private(set) var icon: (Person) -> Icon? = { $0.icon }
	private var iconRevision = 0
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
	private let didOpenQuote: (Transcript.Entry.ID) -> Void
	private let reactionPopover = ReactionPopover()
	/// The entry that the user wants to see, until it is in the text.
	private var revealedID: Transcript.Entry.ID?
	/// Whether the position is not that of the user, because the text is changing.
	private var isUpdating = false

	var textView: NSTextView { transcriptView }
	private let transcriptView = TranscriptTextView(usingTextLayoutManager: false)
	private var look: ChatLook?
	/// The entries in the text view.
	private var shown: [ShownEntry] = []
	private var shownRevision = 0

	/// `didReachEnd` is called whenever the user sees the end of the text, `didMove` whenever another part of it is visible or
	/// has changed, `didSelect` with the entry where the selection begins, and `didOpenQuote` with the one above which the
	/// user has clicked on what it answers.
	init(didReachEnd: @escaping () -> Void = {}, didMove: @escaping () -> Void = {}, didSelect: @escaping (Transcript.Entry.ID?) -> Void = { _ in },
		didOpenQuote: @escaping (Transcript.Entry.ID) -> Void = { _ in }) {
		self.didReachEnd = didReachEnd
		self.didMove = didMove
		self.didSelect = didSelect
		self.didOpenQuote = didOpenQuote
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
		} else {
			transcriptView.updateButtons()
			transcriptView.updatePictures()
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

		transcriptView.updateButtons()
		transcriptView.updatePictures()
		isAtEnd = textView.isScrolledToEnd

		if isAtEnd {
			didReachEnd()
		}

		didMove()
	}

	func scrollToEnd() {
		(openingID, revealedID) = (nil, nil)
		textView.scrollToEndOfDocument(nil)
	}

	/// Draws the pictures of the users again if one has changed. The text stays as it is.
	fileprivate func showIcons(_ icon: @escaping (Person) -> Icon?, revision: Int) {
		self.icon = icon

		if revision != iconRevision {
			iconRevision = revision
			textView.needsDisplay = true
		}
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
			showRevealedEntry()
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
				let (entryText, separatorLength, start) = style.text(for: entries[index], after: index > entries.startIndex ? entries[index - 1] : nil)

				text.append(entryText)

				return ShownEntry(key: Key(entries, at: index), length: entryText.length, separatorLength: separatorLength, start: start)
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

			// Something was added to a line that fills the view, or only a part of it has changed.
			if let start, let offset = anchor.characterOffset, let end = characters(ofEntry: anchor.id).map(NSMaxRange), start + offset < end {
				return textView.show(ReadingPosition(character: start + offset, offset: anchor.position.offset))
			}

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
		/// How far the position is behind the beginning of an entry that changes, unless all of it looks different.
		var characterOffset: Int?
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
				first = Anchor(id: entry.key.id, index: index, isKept: isKept, position: position,
					characterOffset: isKept || isNewLook || range.location < start + entry.separatorLength ? nil : range.location - start - entry.separatorLength)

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

	/// The text of an entry without what tells the time before it.
	fileprivate func characters(ofEntry id: Transcript.Entry.ID) -> NSRange? {
		var start = 0

		for entry in shown {
			if entry.key.id == id { return NSRange(location: start + entry.start, length: entry.length - entry.start) }

			start += entry.length
		}

		return nil
	}

	// MARK: - Position

	/// Shows an entry near the top as soon as it is there, or the end of the text if all that follows fits.
	func open(at id: Transcript.Entry.ID) {
		openingID = id
		isAtEnd = false
		keepEnd {}
	}

	/// Goes to an entry because the user wants to see it.
	func reveal(_ id: Transcript.Entry.ID) {
		revealedID = id
		showRevealedEntry()
	}

	private func showRevealedEntry() {
		guard let id = revealedID, !scrollView.documentVisibleRect.isEmpty, let characters = characters(ofEntry: id) else { return }

		(revealedID, openingID) = (nil, nil)
		textView.show(ReadingPosition(character: characters.location, offset: -scrollView.documentVisibleRect.height / 3))
		isAtEnd = textView.isScrolledToEnd
		textView.showFindIndicator(for: characters)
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

	/// Does what belongs to a part of the text that can be clicked. Returns whether there is something.
	@discardableResult
	func click(at character: Int) -> Bool {
		guard let storage = textView.textStorage, character < storage.length, let id = entryID(at: character) else { return false }

		if storage.attribute(.quotedLine, at: character, effectiveRange: nil) != nil {
			didOpenQuote(id)

			return true
		}

		var range = NSRange()

		guard let reactions, let chip = storage.attribute(.reaction, at: character, effectiveRange: &range) as? ReactionChip else { return false }

		if reactions.canReact(id) {
			reactionPopover.close()
			reactions.react(chip.emoji, id)
		} else {
			showReactions(to: id, at: transcriptView.frame(of: range))
		}

		return true
	}

	/// Shows who has reacted to an entry, and emoji to add. `area` is what it belongs to, instead of the whole entry.
	func showReactions(to id: Transcript.Entry.ID, at area: NSRect? = nil, isHint: Bool = false) {
		guard let reactions, let characters = characters(ofEntry: id), let frame = area ?? transcriptView.frame(of: characters) else { return }

		if !frame.intersects(textView.visibleRect) {
			reveal(id)
		}

		// A high entry would move the panel away from what the user sees.
		let visible = frame.intersection(textView.visibleRect)

		reactionPopover.show(at: visible, in: textView, isHint: isHint, content: { reactions.panel(id, isHint, $0) }) { [weak self] in
			self?.pickEmoji(for: id, at: visible)
		}
	}

	/// Lets the user choose any emoji for an entry.
	func pickEmoji(for id: Transcript.Entry.ID, at area: NSRect? = nil) {
		guard let area = area ?? characters(ofEntry: id).flatMap(transcriptView.frame) else { return }

		EmojiCatcher.pick(in: textView, at: area) { [weak self] in self?.reactions?.react($0, id) }
	}

	fileprivate func hideHint() {
		if reactionPopover.isHint {
			reactionPopover.close()
		}
	}

	fileprivate var hasOpenPanel: Bool {
		reactionPopover.isShown && !reactionPopover.isHint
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
	/// Where its text begins, after the time that can be above it.
	let start: Int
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

	// MARK: - Pointer

	private let buttons = LineButtons()
	/// The reaction under the pointer, whose names are shown after a while.
	private var hoveredReaction: NSRange?
	private var hintWork: Task<Void, Never>?
	/// The entry that has the buttons.
	private var pointedID: Transcript.Entry.ID?
	/// Where the pointer is in the window, and where it was in the text when the entry was chosen.
	private var pointer: (inWindow: NSPoint, inText: NSPoint)?
	/// How far the pointer can leave an entry while there is no other one.
	private static let entryDistance = 20.0
	/// How far the buttons are from pictures.
	private static let buttonDistance = 8.0

	override func updateTrackingAreas() {
		super.updateTrackingAreas()

		if !trackingAreas.contains(where: { $0.owner === buttons }) {
			buttons.textView = self
			addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: buttons))
		}
	}

	/// The character at a point, if there is one.
	private func character(at point: NSPoint) -> Int? {
		guard let layoutManager, let textContainer, let length = textStorage?.length, length > 0 else { return nil }

		let point = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
		let glyph = layoutManager.glyphIndex(for: point, in: textContainer)

		guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(point) else { return nil }

		return layoutManager.characterIndexForGlyph(at: glyph)
	}

	/// The entry with the line at a point, also beside its text. The break after a line belongs to the next entry, and so the
	/// start of the line counts.
	private func entryID(at point: NSPoint) -> Transcript.Entry.ID? {
		guard let layoutManager, let textContainer, let length = textStorage?.length, length > 0 else { return nil }

		var glyphs = NSRange()
		let y = point.y - textContainerOrigin.y
		let line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndex(for: NSPoint(x: 0, y: y), in: textContainer), effectiveRange: &glyphs)

		return line.minY <= y && y <= line.maxY ? controller?.entryID(at: layoutManager.characterIndexForGlyph(at: glyphs.location)) : nil
	}

	private func frame(ofEntry id: Transcript.Entry.ID) -> NSRect? {
		controller?.characters(ofEntry: id).flatMap(frame)
	}

	/// The place of a part of the text.
	func frame(of characters: NSRange) -> NSRect? {
		guard let layoutManager, let textContainer else { return nil }

		return layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil), in: textContainer)
			.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
	}

	/// Shows the buttons for the entry at a point, or none.
	func pointerMoved(to point: NSPoint?) {
		pointer = point.map { (convert($0, to: nil), $0) }
		hover(over: point)

		if let point, isOnWayToButtons(point) { return }

		showButtons(for: point.flatMap(pointedEntry))
	}

	/// The entry at a point, without the space between two entries.
	private func pointedEntry(at point: NSPoint) -> Transcript.Entry.ID? {
		guard let id = entryID(at: point), let frame = frame(ofEntry: id), frame.minY <= point.y, point.y <= frame.maxY else { return nil }

		return id
	}

	/// The buttons are partly above their entry. The way to them can lead through the space between two entries, and over the edge of
	/// the other one.
	private func isOnWayToButtons(_ point: NSPoint) -> Bool {
		guard let pointedID, buttons.superview != nil, let frame = frame(ofEntry: pointedID) else { return false }
		guard !buttons.frame.contains(point) else { return true }

		let distance = max(frame.minY - point.y, point.y - frame.maxY)

		guard let other = pointedEntry(at: point).flatMap(self.frame(ofEntry:)) else { return distance <= Self.entryDistance }

		return distance <= min(buttons.frame.height / 2, other.height / 3)
	}

	private func hover(over point: NSPoint?) {
		var range = NSRange()
		let character = point.flatMap(character)
		let isReaction = character.map { textStorage?.attribute(.reaction, at: $0, effectiveRange: &range) != nil } == true

		guard (isReaction ? range : nil) != hoveredReaction else { return }

		hoveredReaction = isReaction ? range : nil
		hintWork?.cancel()
		hintWork = nil
		controller?.hideHint()

		guard isReaction, let id = controller?.entryID(at: range.location) else { return }

		hintWork = Task { [weak self] in
			guard (try? await Task.sleep(for: ReactionPopover.delay)) != nil, let self, let controller, !controller.hasOpenPanel,
				let area = frame(of: range) else { return }

			controller.showReactions(to: id, at: area, isHint: true)
		}
	}

	private func showButtons(for id: Transcript.Entry.ID?) {
		guard id != pointedID else { return }

		pointedID = id
		buttons.actions = id.flatMap { controller?.actions($0) }?.filter { $0.symbol != nil } ?? []
		placeButtons()
	}

	/// Moves the buttons with their entry, or to the one that is under the pointer now, after the text may have moved.
	func updateButtons() {
		let oldFrame = buttons.frame

		placeButtons()

		guard let pointer else { return }

		let point = convert(pointer.inWindow, from: nil)
		let hasMoved = buttons.frame != oldFrame || hypot(point.x - pointer.inText.x, point.y - pointer.inText.y) > 0.5

		// It may be on its way to them.
		if buttons.superview != nil, !hasMoved || buttons.frame.contains(point) { return }

		self.pointer?.inText = point
		showButtons(for: pointedEntry(at: point))
	}

	private func hasPictures(in characters: NSRange) -> Bool {
		var isFound = false

		textStorage?.enumerateAttribute(.picture, in: characters) { value, _, stop in
			if value != nil {
				isFound = true
				stop.pointee = true
			}
		}

		return isFound
	}

	/// Where the widest line between two heights ends, which can also be the last one of the entry above.
	private func endOfLines(from top: Double, to bottom: Double) -> Double {
		guard let layoutManager, let textContainer else { return 0 }

		let area = NSRect(x: 0, y: top - textContainerOrigin.y, width: textContainer.size.width, height: bottom - top)
		var end = 0.0

		layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(forBoundingRect: area, in: textContainer)) { _, line, _, _, _ in
			if line.minY < area.maxY, line.maxY > area.minY {
				end = max(end, line.maxX - textContainer.lineFragmentPadding)
			}
		}

		return textContainerOrigin.x + end
	}

	private func placeButtons() {
		guard let pointedID, !buttons.actions.isEmpty, let characters = controller?.characters(ofEntry: pointedID), let frame = frame(of: characters) else {
			return buttons.removeFromSuperview()
		}

		let size = buttons.fittingSize
		let y = max(frame.minY - size.height / 2, 0)
		var x = min(bounds.maxX, textContainerOrigin.x + TranscriptStyle.maximumWidth) - 12 - size.width

		// Pictures often leave much room. Beside text, the buttons don't jump sideways from line to line.
		if hasPictures(in: characters) {
			x = min(x, endOfLines(from: y, to: frame.maxY) + Self.buttonDistance)
		}

		buttons.frame = NSRect(x: x, y: y, width: size.width, height: size.height)

		if buttons.superview == nil {
			addSubview(buttons)
		}
	}

	// MARK: - Pictures

	/// The views of the pictures that can be seen, by the places that the text leaves for them.
	private var pictureViews: [PictureCell: PictureHost] = [:]

	private var isPlacingPictures = false
	private var needsPictures = false

	/// Shows the pictures in the visible part, and takes away the other ones, which then don't move any more.
	func updatePictures() {
		needsPictures = true

		guard !isPlacingPictures else { return }

		isPlacingPictures = true

		// To find their places can change the height of the text, and so what is visible.
		for _ in 0..<4 where needsPictures {
			needsPictures = false
			placePictures()
		}

		isPlacingPictures = false
	}

	private func placePictures() {
		guard window != nil, let pictures = controller?.pictures, let layoutManager, let textStorage, let characters = visibleCharacters else {
			return removePictures()
		}

		var obsolete = pictureViews
		// Laying out one line can move the others.
		var cells: [(cell: PictureCell, characters: NSRange)] = []

		textStorage.enumerateAttribute(.picture, in: characters) { value, range, _ in
			if let cell = value as? PictureCell {
				cells.append((cell, range))
			}
		}

		let turned = cells.filter { pictures.dimensions($0.cell.picture, $0.cell.entry) != $0.cell.dimensions }

		if !turned.isEmpty {
			controller?.keepEnd {
				for (cell, characters) in turned {
					cell.dimensions = pictures.dimensions(cell.picture, cell.entry)
					layoutManager.invalidateLayout(forCharacterRange: characters, actualCharacterRange: nil)
				}
			}
		}

		for (cell, characters) in cells {
			let glyph = layoutManager.glyphIndexForCharacter(at: characters.location)
			let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
			let location = layoutManager.location(forGlyphAt: glyph)
			let size = layoutManager.attachmentSize(forGlyphAt: glyph)
			let view = pictureViews[cell] ?? PictureHost(rootView: pictures.view(cell.picture, cell.entry) { [weak self] in self?.updatePictures() })
			let frame = NSRect(x: textContainerOrigin.x + line.minX + location.x, y: textContainerOrigin.y + line.minY + location.y - size.height,
				width: size.width, height: size.height)

			obsolete[cell] = nil

			if view.frame != frame {
				view.frame = frame
			}

			if view.superview == nil {
				cell.actions = { [unowned cell] in pictures.actions(cell.picture, cell.entry) }
				cell.spokenState = { [unowned cell] in pictures.state(cell.picture, cell.entry) }
				view.actions = cell.actions
				// The buttons of the line stay above it.
				addSubview(view, positioned: .below, relativeTo: buttons.superview == nil ? nil : buttons)
				pictureViews[cell] = view
			}
		}

		for (cell, view) in obsolete {
			view.removeFromSuperview()
			pictureViews[cell] = nil
		}
	}

	private func removePictures() {
		pictureViews.values.forEach { $0.removeFromSuperview() }
		pictureViews = [:]
	}

	/// Pictures that nobody sees don't move, and are not loaded.
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()

		// Nothing else says that the pointer is not here any more.
		if window == nil {
			pointerMoved(to: nil)
		} else {
			// The system can leave that out in a window that is not on the screen.
			updateTrackingAreas()
		}

		updatePictures()
	}

	/// The system follows the pointer until the button is released. A click that selects nothing can be for a part of the text.
	override func mouseDown(with event: NSEvent) {
		let start = character(at: convert(event.locationInWindow, from: nil))

		super.mouseDown(with: event)

		if event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.shift, .command]), selectedRange().length == 0, let start {
			controller?.click(at: start)
		}
	}

	/// Begins with what can be done with the entry under the pointer.
	override func menu(for event: NSEvent) -> NSMenu? {
		menu(for: event, after: [])
	}

	/// The menu for a picture has its own actions first.
	fileprivate func menu(for event: NSEvent, after pictureActions: [TranscriptAction]) -> NSMenu? {
		let menu = super.menu(for: event)

		guard let controller, let id = entryID(at: convert(event.locationInWindow, from: nil)) else { return menu }

		let result = menu ?? NSMenu()

		for actions in [controller.actions(id), pictureActions] where !actions.isEmpty {
			result.insertItem(.separator(), at: 0)

			for action in actions.reversed() {
				result.insertItem(ActionMenuItem(action), at: 0)
			}
		}

		return result
	}

	/// Without its look, a quotation needs marks. What is around the words of the users is left out, unless nothing else is selected.
	override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
		let result = super.writeSelection(to: pasteboard, types: types)

		guard result, let shown = textStorage?.attributedSubstring(from: selectedRange()) else { return result }

		let selection = shown.withOmittedLines
		let words = selection.withoutAdditions
		let text = words.length > 0 ? words : selection

		if text.stringWithQuotationMarks != shown.string {
			pasteboard.setString(text.stringWithQuotationMarks, forType: .string)
		}

		if text.string != shown.string, let data = text.rtf(from: NSRange(location: 0, length: text.length)) {
			pasteboard.setData(data, forType: .rtf)
		}

		return result
	}

	/// A bar beside all lines of a message but the first, so that none of them can look like something that somebody else has said.
	private func drawFurtherLines(in rect: NSRect) {
		guard let layoutManager, let textContainer, let textStorage else { return }

		let origin = textContainerOrigin
		let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)

		blockColor.withAlphaComponent(0.18).setFill()

		textStorage.enumerateAttribute(.furtherLines, in: layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { value, range, _ in
			guard let indent = value as? Double else { return }

			let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
			let top = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
			let bottom = layoutManager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY

			NSRect(x: origin.x + textContainer.lineFragmentPadding + indent, y: origin.y + top, width: 2, height: bottom - top).fill(using: .sourceOver)
		}
	}

	private func drawReactions(in rect: NSRect) {
		guard let layoutManager, let textContainer, let textStorage else { return }

		let origin = textContainerOrigin
		let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)

		textStorage.enumerateAttribute(.reaction, in: layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { value, range, _ in
			guard let chip = value as? ReactionChip else { return }

			let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
			let frame = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
			let line = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
			let baseline = origin.y + line.minY + layoutManager.location(forGlyphAt: glyphs.location).y

			chip.draw(in: NSRect(x: origin.x + frame.minX, y: baseline - chip.font.ascender - 3, width: frame.width, height: chip.font.ascender - chip.font.descender + 6))
		}
	}

	override func drawBackground(in rect: NSRect) {
		super.drawBackground(in: rect)

		drawFurtherLines(in: rect)
		drawBlocks(in: rect, color: blockColor)
		drawReactions(in: rect)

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

			Avatar.draw(nick: speaker.nick, icon: controller?.icon(speaker), in: NSRect(x: origin.x + textContainer.lineFragmentPadding,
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

/// What users can do with the reactions of a chat.
struct TranscriptReactions {
	var canReact: (Transcript.Entry.ID) -> Bool
	/// Gives an emoji to an entry, or takes it back.
	var react: (String, Transcript.Entry.ID) -> Void
	/// Makes the view for the reactions to an entry. The last argument closes it.
	var panel: (Transcript.Entry.ID, _ isHint: Bool, @escaping (_ wantsMore: Bool) -> Void) -> AnyView
}

/// What the chat shows for the pictures of its lines.
struct TranscriptPictures {
	/// Makes the view of a picture, which belongs to a stored entry or to none. The last argument is called when its dimensions change.
	var view: (Picture, EntryID?, _ didTurn: @escaping () -> Void) -> AnyView
	/// As it is seen.
	var dimensions: (Picture, EntryID?) -> PictureDimensions
	/// The first one is that of a click.
	var actions: (Picture, EntryID?) -> [TranscriptAction]
	var state: (Picture, EntryID?) -> String
}

/// The place of a picture in the text, which has the right size before there is anything to see. For VoiceOver, it is the picture.
private final class PictureCell: NSTextAttachmentCell {
	let picture: Picture
	let entry: EntryID?
	/// The server doesn't know whether the picture has to be turned.
	var dimensions: PictureDimensions
	/// Is known as soon as somebody could see it.
	var actions: () -> [TranscriptAction] = { [] }
	var spokenState: () -> String = { "" }
	private let indent: Double

	init(_ picture: Picture, entry: EntryID?, indent: Double) {
		(self.picture, self.entry, self.indent, dimensions) = (picture, entry, indent, picture.dimensions)
		super.init()
	}

	@available(*, unavailable)
	required init(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
		// This is also asked where there is little room left in the line, but then the picture begins another one.
		let width = textContainer.size.width - 2 * textContainer.lineFragmentPadding - indent

		return NSRect(origin: .zero, size: PictureView.size(of: dimensions, width: max(width, PictureView.minimumSide)))
	}

	override func cellSize() -> NSSize {
		PictureView.size(of: dimensions)
	}

	/// The view above the text does this.
	override func draw(withFrame frame: NSRect, in view: NSView?) {}
	override func draw(withFrame frame: NSRect, in view: NSView?, characterIndex: Int) {}
	override func draw(withFrame frame: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {}

	override func wantsToTrackMouse() -> Bool {
		false
	}

	override func isAccessibilityElement() -> Bool {
		true
	}

	override func accessibilityRole() -> NSAccessibility.Role? {
		.image
	}

	override func accessibilityLabel() -> String? {
		String(localized: "Picture \(picture.name)")
	}

	override func accessibilityValue() -> Any? {
		spokenState()
	}

	override func accessibilityPerformPress() -> Bool {
		guard let action = actions().first else { return false }

		action.perform()

		return true
	}

	override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
		actions().map { action in
			NSAccessibilityCustomAction(name: action.title) {
				action.perform()

				return true
			}
		}
	}
}

private final class PictureHost: NSHostingView<AnyView> {
	var actions: () -> [TranscriptAction] = { [] }

	override func menu(for event: NSEvent) -> NSMenu? {
		(superview as? TranscriptTextView)?.menu(for: event, after: actions())
	}

	/// The text below has another pointer.
	override func resetCursorRects() {
		addCursorRect(bounds, cursor: .arrow)
	}
}

/// How a reaction looks behind its text.
private final class ReactionChip: NSObject {
	let emoji: String
	let font: NSFont
	private let fill: NSColor
	private let border: NSColor?

	init(emoji: String, font: NSFont, fill: NSColor, border: NSColor?) {
		(self.emoji, self.font, self.fill, self.border) = (emoji, font, fill, border)
	}

	func draw(in area: NSRect) {
		let path = NSBezierPath(roundedRect: area.insetBy(dx: 0.5, dy: 0.5), xRadius: area.height / 2, yRadius: area.height / 2)

		fill.setFill()
		path.fill()

		if let border {
			border.setStroke()
			path.stroke()
		}
	}
}

/// Buttons for the entry under the pointer.
private final class LineButtons: NSBox {
	weak var textView: TranscriptTextView?

	var actions: [TranscriptAction] = [] {
		didSet { update() }
	}

	private let stack = NSStackView()

	init() {
		// Without room for its margins, the box finds a size that is too small.
		super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 100))

		boxType = .custom
		cornerRadius = 7
		borderColor = .separatorColor
		fillColor = .controlBackgroundColor
		contentViewMargins = NSSize(width: 3, height: 2)
		stack.spacing = 2
		contentView = stack
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	private func update() {
		stack.setViews(actions.map(LineButton.init), in: .leading)
	}

	override func mouseMoved(with event: NSEvent) {
		textView?.pointerMoved(to: textView?.convert(event.locationInWindow, from: nil))
	}

	override func mouseEntered(with event: NSEvent) {
		mouseMoved(with: event)
	}

	override func mouseExited(with event: NSEvent) {
		textView?.pointerMoved(to: nil)
	}

	/// The text below has another pointer.
	override func resetCursorRects() {
		addCursorRect(bounds, cursor: .arrow)
	}
}

private final class LineButton: NSButton {
	private let perform: () -> Void

	init(_ action: TranscriptAction) {
		perform = action.perform
		super.init(frame: .zero)

		image = action.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: action.title) }
		imagePosition = .imageOnly
		isBordered = false
		contentTintColor = .secondaryLabelColor
		toolTip = action.title
		setAccessibilityLabel(action.title)
		target = self
		self.action = #selector(performAction)
		widthAnchor.constraint(equalToConstant: 26).isActive = true
		heightAnchor.constraint(equalToConstant: 22).isActive = true
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	@objc private func performAction() {
		perform()
	}
}

private extension NSAttributedString {
	/// Only what users have said and what has happened, without the lines about it.
	var withoutAdditions: NSAttributedString {
		let result = NSMutableAttributedString(attributedString: self)

		enumerateAttribute(.addition, in: NSRange(location: 0, length: length), options: .reverse) { value, range, _ in
			if value != nil {
				result.deleteCharacters(in: range)
			}
		}

		return result
	}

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

	/// The text with all empty lines that it has.
	var withOmittedLines: NSAttributedString {
		var omitted: [(NSAttributedString, Int)] = []

		enumerateAttribute(.omittedLines, in: NSRange(location: 0, length: length)) { value, range, _ in
			if let lines = value as? NSAttributedString {
				omitted.append((lines, NSMaxRange(range)))
			}
		}

		guard !omitted.isEmpty else { return self }

		let result = NSMutableAttributedString(attributedString: self)

		for (lines, index) in omitted.reversed() {
			result.insert(lines, at: index)
		}

		return result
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

private extension NSMutableAttributedString {
	/// Leaves only one of several empty lines, because many of them would separate the lines of a message like those of different users.
	func omitEmptyLines() {
		var emptyLines: [NSRange] = [], start = 0

		while start < length {
			let line = mutableString.lineRange(for: NSRange(location: start, length: 0))

			// The mark of a list can be seen.
			if mutableString.substring(with: line).isInvisible, (attribute(.blockLook, at: start, effectiveRange: nil) as? BlockLook)?.mark == nil {
				emptyLines.append(line)
			}

			start = NSMaxRange(line)
		}

		while let last = emptyLines.popLast() {
			var omitted = last

			while let line = emptyLines.last, NSMaxRange(line) == omitted.location {
				omitted = NSUnionRange(line, omitted)
				emptyLines.removeLast()
			}

			let kept = mutableString.lineRange(for: NSRange(location: omitted.location, length: 0))

			guard kept.length < omitted.length else { continue }

			omitted = NSRange(location: NSMaxRange(kept), length: omitted.length - kept.length)

			let lines = attributedSubstring(from: omitted)

			deleteCharacters(in: omitted)
			addAttribute(.omittedLines, value: lines, range: NSRange(location: omitted.location - 1, length: 1))
		}
	}
}

private extension String {
	/// Whether there is nothing to see of it.
	var isInvisible: Bool {
		// The braille pattern without dots is no space for Unicode.
		unicodeScalars.allSatisfy { $0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint || $0 == "\u{2800}" }
	}
}

private extension NSAttributedString.Key {
	/// Marks the line beside which the picture of a user is drawn.
	static let speaker = NSAttributedString.Key("WiredSpeaker")
	/// Marks what an entry answers.
	static let quotedLine = NSAttributedString.Key("WiredQuotedLine")
	/// Has the `ReactionChip` for a part of the line with the reactions.
	static let reaction = NSAttributedString.Key("WiredReaction")
	/// Has the `PictureCell` of a picture.
	static let picture = NSAttributedString.Key("WiredPicture")
	/// Marks what is not a part of the words of an entry.
	static let addition = NSAttributedString.Key("WiredAddition")
	/// Marks the lines of an entry that follow its first one, with the place of the bar beside them.
	static let furtherLines = NSAttributedString.Key("WiredFurtherLines")
	/// Has the empty lines that are left out behind a character.
	static let omittedLines = NSAttributedString.Key("WiredOmittedLines")
}

/// Turns what happens in a chat into text with the look that the user has chosen.
@MainActor
struct TranscriptStyle {
	static let avatarSize = 32.0
	private static let textIndent = 44.0
	private static let compactIndent = 12.0
	/// How far the bar beside the further lines of a message is from their text.
	private static let barDistance = 8.0
	/// Longer lines are hard to read.
	static let maximumWidth = 760.0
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
		let result = NSMutableAttributedString(attributedString: content(of: entry, isContinued: false, hasAdditions: false))
		var attributes = result.length > 0 ? result.attributes(at: 0, effectiveRange: nil) : [:]

		attributes[.link] = nil
		attributes[.font] = smallFont
		attributes[.foregroundColor] = secondaryColor
		result.insert(NSAttributedString(string: "[\(entry.fullDate)] ", attributes: attributes), at: 0)
		result.append(NSAttributedString(string: "\n", attributes: attributes))

		return result
	}

	/// The text begins with what separates it from the entry before.
	func text(for entry: Transcript.Entry, after previous: Transcript.Entry?) -> (text: NSAttributedString, separatorLength: Int, start: Int) {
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

		let start = result.length

		result.append(content(of: entry, isContinued: pause == nil && previous.map { continues($0, with: entry) } ?? false))

		return (result, separatorLength, start)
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

	private func content(of entry: Transcript.Entry, isContinued: Bool, hasAdditions: Bool = true) -> NSAttributedString {
		let result = lines(of: entry, isContinued: isContinued, hasAdditions: hasAdditions)

		guard hasAdditions else {
			if !entry.pictures.isEmpty {
				let names = entry.pictures.map(\.spokenName).joined(separator: " ")

				result.append(NSAttributedString(string: result.string.last?.isWhitespace == false ? " " + names : names, attributes: smallAttributes))
			}

			return result
		}

		if !entry.pictures.isEmpty {
			append(line(for: entry.pictures, of: entry.number), below: result)
		}

		if !entry.reactions.isEmpty {
			append(line(for: entry.reactions), below: result)
		}

		return result
	}

	private func append(_ line: NSAttributedString, below text: NSMutableAttributedString) {
		// Without words, there is nothing to end.
		if text.length > 0, !text.string.hasSuffix("\n") {
			var attributes = smallAttributes

			attributes[.addition] = true
			// The end of a paragraph has its style.
			attributes[.paragraphStyle] = text.attribute(.paragraphStyle, at: text.length - 1, effectiveRange: nil)
			text.append(NSAttributedString(string: "\n", attributes: attributes))
		}

		text.append(line)
	}

	/// The places of the pictures, below the text.
	private func line(for pictures: [Picture], of entry: EntryID?) -> NSAttributedString {
		let result = NSMutableAttributedString()

		for picture in pictures {
			let attachment = NSTextAttachment(), cell = PictureCell(picture, entry: entry, indent: additionStyle.headIndent)

			if result.length > 0 {
				result.append(NSAttributedString(string: " ", attributes: smallAttributes))
			}

			attachment.attachmentCell = cell
			result.append(NSAttributedString(attachment: attachment))
			result.addAttributes([.picture: cell, .font: smallFont], range: NSRange(location: result.length - 1, length: 1))
		}

		result.addAttribute(.addition, value: true, range: NSRange(location: 0, length: result.length))
		result.addAttribute(.paragraphStyle, value: additionStyle, range: NSRange(location: 0, length: result.length))

		return result
	}

	/// How the lines below the text are arranged.
	private var additionStyle: NSMutableParagraphStyle {
		let style = NSMutableParagraphStyle()

		if isCompact {
			(style.firstLineHeadIndent, style.headIndent) = (Self.compactIndent, Self.compactIndent)
		} else {
			(style.firstLineHeadIndent, style.headIndent, style.tailIndent) = (Self.textIndent, Self.textIndent, Self.maximumWidth)
		}

		style.lineSpacing = 4
		style.paragraphSpacingBefore = 6

		return style
	}

	private func lines(of entry: Transcript.Entry, isContinued: Bool, hasAdditions: Bool) -> NSMutableAttributedString {
		let result = NSMutableAttributedString()
		let quote = hasAdditions ? entry.quote.map(line(for:)) : nil

		if isCompact, options.showsTimes {
			result.append(NSAttributedString(string: "\(entry.date.timeDescription)  ", attributes: smallAttributes))
		}

		switch entry.content {
		case .said(let text, let nick) where isCompact:
			result.append(NSAttributedString(string: "\(nick):\(separator(before: text))", attributes: nickAttributes(nick, of: entry.person)))
			result.append(shownWords(text, textLook, hasAdditions))
			result.append(editedMark(of: entry))
			arrange(result, as: .text)
			insert(quote, above: result, as: .text)

		case .said(let text, _) where isContinued:
			result.append(shownWords(text, textLook, hasAdditions))
			result.append(editedMark(of: entry))
			arrange(result, as: .continuedText)
			insert(quote, above: result, as: .continuedText)

		case .said(let text, let nick):
			var attributes = nickAttributes(nick, of: entry.person)

			attributes[.speaker] = entry.person
			result.append(NSAttributedString(string: nick, attributes: attributes))
			result.append(NSAttributedString(string: "  \(entry.date.timeDescription)\n", attributes: smallAttributes))
			arrange(result, as: .text)

			let words = shownWords(text, textLook, hasAdditions)

			words.append(editedMark(of: entry))
			arrange(words, as: .continuedText)
			insert(quote, above: words, as: .continuedText)
			result.append(words)

		case .action(let text, let nick):
			result.append(NSAttributedString(string: nick, attributes: nickAttributes(nick, of: entry.person)))
			result.append(NSAttributedString(string: separator(before: text), attributes: actionLook.plainAttributes))
			result.append(shownWords(text, actionLook, hasAdditions))
			result.append(editedMark(of: entry))
			arrange(result, as: .text)
			insert(quote, above: result, as: .text)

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

	/// The emoji of the users and how many have given each, below the text.
	private func line(for reactions: [Reaction]) -> NSAttributedString {
		let result = NSMutableAttributedString()

		for reaction in reactions {
			var attributes = smallAttributes
			let accent = hasOwnColors ? color : .controlAccentColor

			if result.length > 0 {
				result.append(NSAttributedString(string: " ", attributes: attributes))
			}

			attributes[.cursor] = NSCursor.pointingHand
			attributes[.reaction] = ReactionChip(emoji: reaction.emoji, font: smallFont,
				fill: reaction.isOwn ? accent.withAlphaComponent(0.16) : color.withAlphaComponent(0.07), border: reaction.isOwn ? accent.withAlphaComponent(0.5) : nil)

			if reaction.isOwn {
				attributes[.foregroundColor] = accent
			}

			// Nothing in it can begin another line.
			result.append(NSAttributedString(string: "\u{A0}\(reaction.emoji)\u{202F}\(reaction.count.formatted())\u{A0}", attributes: attributes))
		}

		result.addAttribute(.addition, value: true, range: NSRange(location: 0, length: result.length))

		let style = additionStyle

		style.lineSpacing = 9
		result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))

		return result
	}

	/// What an entry answers, in one line. An own one has the color for what is important.
	private func line(for quote: Transcript.Quote) -> NSMutableAttributedString {
		var attributes = smallAttributes
		let text: String

		attributes[.addition] = true

		if quote.canBeShown {
			attributes[.quotedLine] = true
			attributes[.cursor] = NSCursor.pointingHand
			attributes[.toolTip] = String(localized: "Show the line that this one answers")
		}

		switch quote {
		case .text(let words, let nick, let isOwn):
			text = nick.map { "\($0): \(words)" } ?? words

			if isOwn, !hasOwnColors {
				attributes[.foregroundColor] = NSColor.controlAccentColor
			}

		case .deleted: text = String(localized: "Answers a line that was deleted")
		case .notLoaded: text = String(localized: "Answers an older line")
		case .missing: text = String(localized: "Answers a line that is not available")
		}

		return NSMutableAttributedString(string: "\u{21A9}\u{FE0E} \(text)\n", attributes: attributes)
	}

	/// Puts what is answered above the text of an entry, which then continues it.
	private func insert(_ quote: NSMutableAttributedString?, above text: NSMutableAttributedString, as layout: Layout) {
		guard let quote else { return }

		arrange(quote, as: layout)

		let firstLine = text.mutableString.paragraphRange(for: NSRange(location: 0, length: 0))

		// A message can have only pictures, and then no line of its own.
		for (target, range) in [(quote, NSRange(location: 0, length: quote.length)), (text, firstLine)] where target.length > 0 {
			guard let style = (target.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { continue }

			if target === quote {
				style.lineBreakMode = .byTruncatingTail
				style.firstLineHeadIndent = style.headIndent
				style.paragraphSpacingBefore = max(style.paragraphSpacingBefore, isCompact ? 5 : 6)
			} else {
				style.paragraphSpacingBefore = 1
			}

			target.addAttribute(.paragraphStyle, value: style, range: range)
		}

		text.insert(quote, at: 0)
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

	/// The words as they are shown, or with all their lines for a file.
	private func shownWords(_ text: FormattedText, _ look: TextLook, _ isShown: Bool) -> NSMutableAttributedString {
		let result = words(text, look)

		if isShown {
			result.omitEmptyLines()
		}

		return result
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
			style.headIndent = Self.compactIndent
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

		text.addAttribute(.paragraphStyle, value: style.copy(), range: firstLine)

		// The other lines of the same text belong to the first one.
		if firstLine.length < text.length {
			let furtherLines = NSRange(location: firstLine.length, length: text.length - firstLine.length)

			style.firstLineHeadIndent = style.headIndent
			style.paragraphSpacingBefore = min(style.paragraphSpacingBefore, 3)
			text.addAttribute(.paragraphStyle, value: style, range: furtherLines)

			if style.alignment != .center {
				text.addAttribute(.furtherLines, value: Double(style.headIndent) - Self.barDistance, range: furtherLines)
			}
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
