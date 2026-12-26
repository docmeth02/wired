import AppKit
import SwiftUI

/// The text of a chat. It is one text view, so that the user can select, copy and search over many messages.
struct TranscriptView: NSViewRepresentable {
	let transcript: Transcript
	let look: ChatLook
	/// The entry above which a line shows how far the user has read.
	var firstUnreadID: Transcript.Entry.ID?
	let controller: TranscriptController

	@Environment(\.openURL) private var openURL

	func makeNSView(context: Context) -> TranscriptContainer {
		TranscriptContainer()
	}

	func updateNSView(_ container: TranscriptContainer, context: Context) {
		controller.openURL = openURL
		container.show(controller.scrollView)
		controller.show(transcript, with: look)
		controller.markEntry(firstUnreadID)
	}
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

	/// Whether the user sees the end of the text, where new lines appear.
	private(set) var isAtEnd = true
	private let didReachEnd: () -> Void
	/// Whether the position is not that of the user, because the text is changing.
	private var isUpdating = false

	var textView: NSTextView { transcriptView }
	private let transcriptView = TranscriptTextView(usingTextLayoutManager: false)
	private var look: ChatLook?
	/// The entries in the text view with their lengths. Each begins with what separates it from the one before.
	private var shown: ArraySlice<(id: Int, length: Int, separatorLength: Int)> = []

	/// `didReachEnd` is called whenever the user sees the end of the text.
	init(didReachEnd: @escaping () -> Void = {}) {
		self.didReachEnd = didReachEnd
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
		isUpdating = true
		change()

		if isAtEnd {
			scrollToEnd()
		}

		isUpdating = false
	}

	@objc private func updatePosition() {
		// The first lines come before the view has a size.
		guard !isUpdating, !scrollView.documentVisibleRect.isEmpty else { return }

		isAtEnd = textView.isScrolledToEnd

		if isAtEnd {
			didReachEnd()
		}
	}

	func scrollToEnd() {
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
		}

		var position = isAtEnd ? nil : textView.readingPosition
		/// The entry that is read, if its text changes.
		var readID: Int?
		let style = TranscriptStyle(look)

		if look != self.look {
			self.look = look
			readID = position.flatMap { entryID(at: $0.character) }
			position = nil
			shown = []
			storage.setAttributedString(NSAttributedString())
			style.apply(to: textView)
		}

		let firstID = transcript.entries.first?.id ?? .max
		let obsolete = shown.prefix { $0.id < firstID }
		let nextID = shown.last.map { $0.id + 1 } ?? 0
		let new = transcript.entries.drop { $0.id < nextID }

		guard !obsolete.isEmpty || !new.isEmpty else { return }

		let oldLength = storage.length

		storage.beginEditing()

		// Even an empty change at the start would lay out the whole text again.
		if !obsolete.isEmpty {
			var obsoleteLength = obsolete.reduce(0) { $0 + $1.length }
			let first = NSMutableAttributedString()

			shown.removeFirst(obsolete.count)

			// The first entry has nothing to be separated from any more, and may have left the nick to the one before.
			if let entry = transcript.entries.first, let index = shown.indices.first {
				obsoleteLength += shown[index].length
				first.append(style.text(for: entry, after: nil).text)
				shown[index] = (entry.id, first.length, 0)
			}

			storage.replaceCharacters(in: NSRange(location: 0, length: obsoleteLength), with: first)
		}

		let removedLength = oldLength - storage.length

		var previous = shown.isEmpty ? nil : new.first.flatMap { entry in transcript.entries.last { $0.id < entry.id } }

		for entry in new {
			let (text, separatorLength) = style.text(for: entry, after: previous)

			previous = entry
			storage.append(text)
			shown.append((entry.id, text.length, separatorLength))
		}

		storage.endEditing()

		if let position {
			textView.show(ReadingPosition(character: position.character - removedLength, offset: position.offset))
		} else if let readID {
			textView.show(ReadingPosition(character: character(ofEntry: readID) ?? 0, offset: 0))
		} else if isAtEnd {
			textView.scrollToEndOfDocument(nil)
		}
	}

	/// Where the text of an entry begins, after what separates it from the one before.
	private func character(ofEntry id: Transcript.Entry.ID) -> Int? {
		shown.first { $0.id == id }.map { entry in shown.prefix { $0.id != id }.reduce(entry.separatorLength) { $0 + $1.length } }
	}

	private func entryID(at character: Int) -> Int? {
		var end = 0

		return shown.first { entry in
			end += entry.length

			return character < end
		}?.id
	}

	func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
		if let url = link as? URL {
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

/// The first line that the user sees. The height of the text above is only an estimate, which changes.
private struct ReadingPosition {
	var character: Int
	/// How far the line begins above the visible area.
	var offset: Double
}

private extension NSTextView {
	/// This does not depend on whether something covers a part of the view.
	var isScrolledToEnd: Bool {
		(enclosingScrollView?.documentVisibleRect ?? visibleRect).maxY >= frame.maxY - 10
	}

	var readingPosition: ReadingPosition? {
		guard let layoutManager, let textContainer, !string.isEmpty else { return nil }

		// More layout could move the text before its position is known.
		let area = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
		let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: area, in: textContainer)
		let glyph = glyphs.length > 0 ? glyphs.location : layoutManager.glyphIndex(for: area.origin, in: textContainer)

		let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)

		return ReadingPosition(character: layoutManager.characterIndexForGlyph(at: glyph), offset: visibleRect.minY - line.minY)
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
	/// The start of the text above which there is a line.
	var markedCharacter: Int? {
		didSet {
			if markedCharacter != oldValue {
				needsDisplay = true
			}
		}
	}

	override func drawBackground(in rect: NSRect) {
		super.drawBackground(in: rect)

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
		case text, continuedText, centered
	}

	private let isCompact: Bool
	private let options: ChatOptions
	private let font: NSFont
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
	}

	func apply(to textView: NSTextView) {
		textView.backgroundColor = backgroundColor
		textView.linkTextAttributes = [
			.foregroundColor: linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand,
		]
	}

	func text(forFile entry: Transcript.Entry) -> NSAttributedString {
		let result = NSMutableAttributedString(attributedString: text(for: entry, after: nil).text)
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
		let pause = previous.flatMap { pauseDescription(from: $0.date, to: entry.date) }

		if !isCompact, pause == nil, case .presence(let text) = entry.content, case .presence = previous?.content {
			let separator = "  ·  "

			result.append(NSAttributedString(string: separator + text, attributes: smallAttributes))
			arrange(result, as: .centered)

			return (result, (separator as NSString).length)
		}

		if previous != nil {
			result.append(NSAttributedString(string: "\n"))
		}

		let separatorLength = result.length

		if let pause {
			let line = NSMutableAttributedString(string: "\(pause)\n", attributes: smallAttributes)

			arrange(line, as: .centered, isPause: true)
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
			return "\(end.formatted(.dateTime.weekday(.wide).day().month(.wide))), \(end.timeDescription)"
		}

		guard let minutes = options.pauseMinutes, end.timeIntervalSince(start) >= Double(minutes) * 60 else { return nil }

		return end.timeDescription
	}

	/// Whether the same user goes on speaking, so that the nick needs no repetition.
	private func continues(_ previous: Transcript.Entry, with entry: Transcript.Entry) -> Bool {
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
			result.append(NSAttributedString(string: "\(nick): ", attributes: nickAttributes(nick)))
			result.append(linked(text, [.font: font, .foregroundColor: color]))
			arrange(result, as: .text)

		case .said(let text, _) where isContinued:
			result.append(linked(text, [.font: font, .foregroundColor: color]))
			arrange(result, as: .continuedText)

		case .said(let text, let nick):
			var attributes = nickAttributes(nick)

			attributes[.speaker] = entry.person
			result.append(NSAttributedString(string: nick, attributes: attributes))
			result.append(NSAttributedString(string: "  \(entry.date.timeDescription)\n", attributes: smallAttributes))
			arrange(result, as: .text)

			let words = NSMutableAttributedString(attributedString: linked(text, [.font: font, .foregroundColor: color]))

			arrange(words, as: .continuedText)
			result.append(words)

		case .action(let text, let nick):
			result.append(NSAttributedString(string: nick, attributes: nickAttributes(nick)))
			result.append(linked(" \(text)", [
				.font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), .foregroundColor: secondaryColor,
			]))
			arrange(result, as: .text)

		case .event(let text), .presence(let text):
			result.append(NSAttributedString(string: text, attributes: smallAttributes))

			for match in result.string.matches(of: Self.digest) {
				result.addAttribute(.font, value: digestFont, range: NSRange(match.range, in: result.string))
			}

			arrange(result, as: .centered)
		}

		return result
	}

	private func nickAttributes(_ nick: String) -> [NSAttributedString.Key: Any] {
		[.font: nickFont, .foregroundColor: hasOwnColors ? color : Avatar.textColor(of: nick)]
	}

	/// The text of a user with links, highlights and perhaps smileys.
	private func linked(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
		let text = options.showsSmileys ? Smileys.replace(in: text) : text
		let result = NSMutableAttributedString(string: text, attributes: attributes)

		for link in TextLink.all(in: text) {
			result.addAttribute(.link, value: link.url, range: NSRange(link.range, in: text))
		}

		for highlight in options.highlights {
			for range in highlight.ranges(in: text) {
				result.addAttribute(.foregroundColor, value: NSColor(highlight.color), range: NSRange(range, in: text))
			}
		}

		return result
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

			case .centered:
				style.alignment = .center
				style.paragraphSpacingBefore = isPause ? 20 : 12
			}
		}

		text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
	}
}

private extension ChatAppearance.Color {
	/// Black or white, whichever has more contrast to this color.
	var opposite: Self {
		func light(_ value: Double) -> Double {
			value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
		}

		let luminance = 0.2126 * light(red) + 0.7152 * light(green) + 0.0722 * light(blue)
		let value = luminance > 0.179 ? 0.0 : 1.0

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
