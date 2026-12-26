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
	/// The entries in the text view with their lengths.
	private var shown: ArraySlice<(id: Int, length: Int)> = []

	/// `didReachEnd` is called whenever the user sees the end of the text.
	init(didReachEnd: @escaping () -> Void = {}) {
		self.didReachEnd = didReachEnd
		super.init()

		textView.isEditable = false
		textView.isSelectable = true
		textView.isVerticallyResizable = true
		textView.autoresizingMask = .width
		textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
		textView.textContainerInset = NSSize(width: 15, height: 8)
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
		let isShown = shown.contains { $0.id == id }

		let length = isShown ? shown.prefix { $0.id != id }.reduce(0) { $0 + $1.length } : 0

		// There is nothing to separate at the beginning.
		transcriptView.markedCharacter = length > 0 ? length : nil
	}

	/// Adds and removes only what has changed since the last time.
	fileprivate func show(_ transcript: Transcript, with look: ChatLook) {
		guard let storage = textView.textStorage else { return }

		isUpdating = true

		defer {
			isUpdating = false
			updatePosition()
		}

		let position = isAtEnd ? nil : textView.readingPosition
		let style = TranscriptStyle(look)

		if look != self.look {
			self.look = look
			shown = []
			storage.setAttributedString(NSAttributedString())
			style.apply(to: textView)
		}

		let firstID = transcript.entries.first?.id ?? .max
		let obsolete = shown.prefix { $0.id < firstID }
		let nextID = shown.last.map { $0.id + 1 } ?? 0
		let new = transcript.entries.drop { $0.id < nextID }

		guard !obsolete.isEmpty || !new.isEmpty else { return }

		let obsoleteLength = obsolete.reduce(0) { $0 + $1.length }

		storage.beginEditing()

		// Even an empty change at the start would lay out the whole text again.
		if obsoleteLength > 0 {
			storage.deleteCharacters(in: NSRange(location: 0, length: obsoleteLength))
		}

		shown.removeFirst(obsolete.count)

		var previousDate = new.first.flatMap { entry in transcript.entries.last { $0.id < entry.id }?.date }

		for entry in new {
			let text = style.text(for: entry, after: previousDate)

			previousDate = entry.date

			storage.append(text)
			shown.append((entry.id, text.length))
		}

		storage.endEditing()

		if let position {
			textView.show(ReadingPosition(character: position.character - obsoleteLength, offset: position.offset))
		} else {
			textView.scrollToEndOfDocument(nil)
		}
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

		let origin = visibleRect.origin
		let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: origin.y - textContainerOrigin.y), in: textContainer)
		let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)

		return ReadingPosition(character: layoutManager.characterIndexForGlyph(at: glyph), offset: origin.y - line.minY)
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
	private static let textIndent = 42.0

	private let isCompact: Bool
	private let options: ChatOptions
	private let font: NSFont
	private let nickFont: NSFont
	private let smallFont: NSFont
	let color: NSColor
	private let secondaryColor: NSColor
	let backgroundColor: NSColor
	private let linkColor: NSColor

	init(_ look: ChatLook) {
		let appearance = look.appearance
		let size = appearance.textSize
		let font = appearance.fontName.flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size)
		// A color that fits only one appearance needs a partner that doesn't change either.
		let color = (appearance.textColor ?? appearance.backgroundColor?.opposite).map(NSColor.init)

		isCompact = appearance.isCompact
		options = look.options
		self.font = font
		nickFont = appearance.fontName == nil ? .systemFont(ofSize: isCompact ? size : size - 1, weight: .semibold) :
			NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
		smallFont = NSFontManager.shared.convert(font, toSize: max(size - 2, 9))
		self.color = color ?? .labelColor
		secondaryColor = color?.withAlphaComponent(0.7) ?? .secondaryLabelColor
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
		let result = NSMutableAttributedString(attributedString: text(for: entry, after: nil))
		var attributes = result.attributes(at: 0, effectiveRange: nil)

		attributes[.link] = nil
		attributes[.font] = smallFont
		attributes[.foregroundColor] = secondaryColor
		result.insert(NSAttributedString(string: "[\(entry.fullDate)] ", attributes: attributes), at: 0)

		return result
	}

	/// `date` is that of the entry before, after which there may be the time.
	func text(for entry: Transcript.Entry, after date: Date?) -> NSAttributedString {
		let result = NSMutableAttributedString()

		if let minutes = options.pauseMinutes, let date, entry.date.timeIntervalSince(date) >= Double(minutes) * 60 {
			result.append(NSAttributedString(string: "\(entry.fullDate)\n",
				attributes: [.font: smallFont, .foregroundColor: secondaryColor]))
		}

		if isCompact, options.showsTimes {
			result.append(NSAttributedString(string: "\(time(of: entry))  ", attributes: [.font: smallFont, .foregroundColor: secondaryColor]))
		}

		let start = result.length

		switch entry.content {
		case .said(let text, let nick) where isCompact:
			result.append(NSAttributedString(string: "\(nick): ", attributes: [.font: nickFont, .foregroundColor: color]))
			result.append(linked(text, [.font: font, .foregroundColor: color]))

		case .said(let text, let nick):
			result.append(NSAttributedString(string: nick, attributes: [.font: nickFont, .foregroundColor: color]))

			if let person = entry.person {
				result.addAttribute(.speaker, value: person, range: NSRange(location: start, length: result.length - start))
			}

			result.append(NSAttributedString(string: "  \(time(of: entry))\n", attributes: [.font: smallFont, .foregroundColor: secondaryColor]))
			result.append(linked(text, [.font: font, .foregroundColor: color]))

		case .action:
			result.append(linked(entry.plainText, [
				.font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), .foregroundColor: secondaryColor,
			]))

		case .event(let text):
			result.append(NSAttributedString(string: text, attributes: [.font: smallFont, .foregroundColor: secondaryColor]))
		}

		result.append(NSAttributedString(string: "\n"))
		setParagraphs(of: result)

		return result
	}

	private func time(of entry: Transcript.Entry) -> String {
		entry.date.timeDescription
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

	/// Indents all lines and leaves room above the first one.
	private func setParagraphs(of text: NSMutableAttributedString) {
		let style = NSMutableParagraphStyle()

		style.firstLineHeadIndent = isCompact ? 0 : Self.textIndent
		style.headIndent = isCompact ? 12 : Self.textIndent
		text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))

		let first = NSMutableParagraphStyle()

		first.setParagraphStyle(style)
		first.paragraphSpacingBefore = isCompact ? 3 : 12
		text.addAttribute(.paragraphStyle, value: first, range: (text.string as NSString).paragraphRange(for: NSRange()))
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
