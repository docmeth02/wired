import SwiftUI
import XCTest

@testable import WiredMacKit

/// Text with formatting in the field where it is written, in the chat and in messages.
final class FormattingTests: ViewTestCase {
	/// A field in a window, whose text is that of a chat.
	private struct FieldView: View {
		@Bindable var chat: Chat
		let focus: FormattingFocus
		var characterLimit = Int.max
		var onKey: (InputField.Key) -> Bool = { _ in false }

		var body: some View {
			InputField(text: $chat.draft, prompt: "Prompt", takesFormatting: chat.takesFormatting, characterLimit: characterLimit, onKey: onKey)
				.environment(focus)
		}
	}

	private struct Field {
		let chat: Chat
		let focus: FormattingFocus
		let view: NSTextView
		let window: NSWindow

		@MainActor var formatter: TextFormatter {
			get throws { try XCTUnwrap(focus.formatter) }
		}

		/// The text with its formatting, as it would be sent.
		@MainActor var content: String { "\(chat.draft.string.debugDescription.dropFirst().dropLast())|\(chat.draft.attribute)" }

		@MainActor func type(_ text: String) {
			for character in text {
				view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
			}
		}

		@MainActor func select(_ text: String) {
			view.setSelectedRange((view.string as NSString).range(of: text))
		}

		@MainActor func moveToEnd() {
			view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
		}
	}

	private func makeField(takesFormatting: Bool = true, characterLimit: Int = .max) async throws -> Field {
		let chat = Chat(1) { _ in false }, focus = FormattingFocus()

		chat.takesFormatting = takesFormatting

		let window = openWindow(NSHostingView(rootView: FieldView(chat: chat, focus: focus, characterLimit: characterLimit)), width: 500, height: 200)

		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true && (focus.formatter != nil) == takesFormatting }

		return Field(chat: chat, focus: focus, view: try XCTUnwrap(window.firstResponder as? NSTextView), window: window)
	}

	// MARK: - Writing

	func testCharacters() async throws {
		let field = try await makeField(), formatter = try field.formatter

		field.type("*a* ")
		formatter.toggle(.bold)
		XCTAssertTrue(formatter.has(.bold))
		field.type("bold")
		formatter.toggle(.bold)
		field.type(" plain")
		XCTAssertEqual(field.content, "*a* bold plain|bold:4,4")

		field.select("plain")
		XCTAssertFalse(formatter.has(.bold))
		formatter.toggle(.italic)
		formatter.setColor(.red)
		XCTAssertEqual(field.content, "*a* bold plain|bold:4,4 italic:9,5 color:9,5:red")

		// Part of it is bold, so that all becomes bold first.
		field.select("bold plain")
		XCTAssertFalse(formatter.has(.bold))
		formatter.toggle(.bold)
		XCTAssertTrue(formatter.has(.bold))
		XCTAssertEqual(field.content, "*a* bold plain|bold:4,10 italic:9,5 color:9,5:red")
		formatter.toggle(.bold)
		XCTAssertEqual(field.content, "*a* bold plain|italic:9,5 color:9,5:red")

		// Code has nothing else, and ends when something else is chosen.
		field.select("plain")
		formatter.toggle(.code)
		XCTAssertEqual(field.content, "*a* bold plain|code:9,5")
		formatter.toggle(.strike)
		XCTAssertEqual(field.content, "*a* bold plain|strike:9,5")
		formatter.removeFormatting()
		XCTAssertEqual(field.content, "*a* bold plain|")
	}

	func testUndo() async throws {
		let field = try await makeField(), formatter = try field.formatter
		let undoManager = try XCTUnwrap(field.view.undoManager)

		undoManager.groupsByEvent = false

		func step(_ action: () -> Void) {
			undoManager.beginUndoGrouping()
			action()
			field.view.breakUndoCoalescing()
			undoManager.endUndoGrouping()
		}

		step { field.type("one\ntwo") }
		step { field.view.setSelectedRange(NSRange(location: 0, length: 3)); formatter.toggle(.bold) }
		step { formatter.toggle(.quote) }
		step { formatter.setLink(LinkAddress("http://a.example/")) }
		XCTAssertEqual(field.content, "one\\ntwo|quote:0,3 bold:0,3 link:0,3:http://a.example/")

		for content in ["one\\ntwo|quote:0,3 bold:0,3", "one\\ntwo|bold:0,3", "one\\ntwo|", "|"] {
			undoManager.undo()
			XCTAssertEqual(field.content, content)
		}

		undoManager.redo()
		undoManager.redo()
		XCTAssertEqual(field.content, "one\\ntwo|bold:0,3")
	}

	func testLines() async throws {
		let field = try await makeField(), formatter = try field.formatter

		// Return begins the next item, as the field gets it with a modifier.
		formatter.toggle(.bullets)
		XCTAssertTrue(formatter.has(.bullets))
		field.type("one")
		field.view.doCommand(by: #selector(NSResponder.insertLineBreak))
		field.type("two")
		XCTAssertEqual(field.content, "one\\ntwo|item:0,3 item:4,3")
		// Within an item it divides that, and the empty one after the last ends the list.
		field.view.setSelectedRange(NSRange(location: 1, length: 0))
		field.view.doCommand(by: #selector(NSResponder.insertLineBreak))
		XCTAssertEqual(field.content, "o\\nne\\ntwo|item:0,1 item:2,2 item:5,3")
		field.view.insertText("", replacementRange: NSRange(location: 1, length: 1))
		XCTAssertEqual(field.content, "one\\ntwo|item:0,3 item:4,3")
		field.moveToEnd()
		field.view.doCommand(by: #selector(NSResponder.insertLineBreak))
		field.view.doCommand(by: #selector(NSResponder.insertLineBreak))
		XCTAssertFalse(formatter.has(.bullets))
		field.type("x")
		XCTAssertEqual(field.content, "one\\ntwo\\nx|item:0,3 item:4,3")
		field.view.setSelectedRange(NSRange(location: 7, length: 2))
		field.view.insertText("", replacementRange: field.view.selectedRange())

		field.view.selectAll(nil)
		formatter.toggle(.numbers)
		XCTAssertEqual(field.content, "one\\ntwo|number:0,3 number:4,3")
		formatter.toggle(.quote)
		XCTAssertTrue(formatter.has(.quote))
		XCTAssertEqual(field.content, "one\\ntwo|quote:0,7 number:0,3 number:4,3")
		formatter.toggle(.numbers)
		XCTAssertEqual(field.content, "one\\ntwo|quote:0,7")
		formatter.toggle(.fixedWidth)
		XCTAssertEqual(field.content, "one\\ntwo|pre:0,7")
		XCTAssertFalse(formatter.canFormatCharacters)
		formatter.toggle(.bold)
		XCTAssertEqual(field.content, "one\\ntwo|pre:0,7")
		formatter.toggle(.fixedWidth)
		XCTAssertEqual(field.content, "one\\ntwo|")

		// Only the line with the insertion point.
		field.view.setSelectedRange(NSRange(location: 5, length: 0))
		formatter.toggle(.quote)
		XCTAssertEqual(field.content, "one\\ntwo|quote:4,3")

		// Two lines that become one.
		field.view.insertText("", replacementRange: NSRange(location: 3, length: 1))
		XCTAssertEqual(field.content, "onetwo|quote:0,6")
	}

	func testLinks() async throws {
		let field = try await makeField(), formatter = try field.formatter
		let address = try XCTUnwrap(LinkAddress("https://a.example/")), other = try XCTUnwrap(LinkAddress("https://b.example/"))

		// Without a selection, the address is the text.
		formatter.setLink(address)
		XCTAssertEqual(field.content, "https://a.example/|link:0,18:https://a.example/")
		// What follows doesn't belong to it.
		field.type(" and here")
		XCTAssertEqual(field.content, "https://a.example/ and here|link:0,18:https://a.example/")

		field.select("here")
		XCTAssertEqual(formatter.proposedAddress, "")
		formatter.setLink(address)
		XCTAssertEqual(field.view.selectedRange(), NSRange(location: 27, length: 0))
		field.type("!")
		XCTAssertEqual(field.content, "https://a.example/ and here!|link:0,18:https://a.example/ link:23,4:https://a.example/")

		// The whole link is changed, but not the other one.
		field.view.setSelectedRange(NSRange(location: 25, length: 0))
		XCTAssertEqual(formatter.proposedAddress, "https://a.example/")
		formatter.setLink(other)
		XCTAssertEqual(field.content, "https://a.example/ and here!|link:0,18:https://a.example/ link:23,4:https://b.example/")
		field.view.setSelectedRange(NSRange(location: 25, length: 0))
		formatter.setLink(nil)
		XCTAssertEqual(field.content, "https://a.example/ and here!|link:0,18:https://a.example/")

		for (typed, address) in [("example.org", "https://example.org"), (" HTTP://example.org/a b ", "http://example.org/a%20b"), ("wired://example.org:2000", "wired://example.org:2000"),
			("bücher.example", "https://xn--bcher-kva.example"), ("mailto:a@example.org", nil), ("javascript:alert(1)", nil), ("https://a@example.org", nil), ("", nil), ("two words", nil)] {
			XCTAssertEqual(LinkAddress(typed: typed)?.string, address, typed)
		}
	}

	func testPasteboard() async throws {
		let field = try await makeField()
		let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))

		defer { pasteboard.releaseGlobally() }

		func paste(_ type: NSPasteboard.PasteboardType, _ data: Data) {
			field.view.selectAll(nil)
			field.focus.formatter?.removeFormatting()
			pasteboard.clearContents()
			pasteboard.setData(data, forType: type)
			XCTAssertTrue(field.view.readSelection(from: pasteboard))
		}

		// The formatting of this application, also for lines.
		field.chat.draft = FormattedText(received: "one\ntwo", style: "quote:0,3 bold:4,3 color:4,3:red")
		try await wait { field.view.string == "one\ntwo" }
		field.view.selectAll(nil)
		pasteboard.clearContents()
		XCTAssertTrue(field.view.writeSelection(to: pasteboard, types: field.view.writablePasteboardTypes))
		XCTAssertEqual(pasteboard.string(forType: .string), "one\ntwo")
		XCTAssertTrue(field.view.readSelection(from: pasteboard))
		XCTAssertEqual(field.content, "one\\ntwo|quote:0,3 bold:4,3 color:4,3:red")

		// That of others, as far as it is known.
		let text = NSMutableAttributedString(string: "big red link away mono", attributes: [.font: NSFont.systemFont(ofSize: 40), .backgroundColor: NSColor.green])

		text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 9), range: NSRange(location: 0, length: 3))
		text.addAttribute(.foregroundColor, value: NSColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1), range: NSRange(location: 4, length: 3))
		text.addAttribute(.link, value: try XCTUnwrap(URL(string: "https://a.example/")), range: NSRange(location: 8, length: 4))
		text.addAttribute(.link, value: try XCTUnwrap(URL(string: "file:///etc/passwd")), range: NSRange(location: 13, length: 4))
		text.addAttribute(.font, value: NSFont(name: "Menlo", size: 12) as Any, range: NSRange(location: 18, length: 4))
		paste(.rtf, try XCTUnwrap(text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])))
		XCTAssertEqual(field.content, "big red link away mono|bold:0,3 color:4,3:red link:8,4:https://a.example/ code:18,4")

		// A character is not formatted in part.
		let accent = NSMutableAttributedString(string: "e\u{301}a", attributes: [.font: NSFont.systemFont(ofSize: 12)])

		accent.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 12), range: NSRange(location: 1, length: 1))
		XCTAssertEqual(FormattedText(accent).attribute, "bold:0,3")

		// The look is that of the field.
		XCTAssertEqual((field.view.textStorage?.attribute(.font, at: 5, effectiveRange: nil) as? NSFont)?.pointSize, 15)
		XCTAssertNil(field.view.textStorage?.attribute(.backgroundColor, at: 5, effectiveRange: nil))

		// A forged one is checked like text from a server.
		paste(.wiredText, Data(#"{"text": "a\u202Eb", "style": "link:0,1:file:///etc/passwd bold:4,1 bold:0,99"}"#.utf8))
		XCTAssertEqual(field.content, "a\u{FFFD}b|bold:4,1")

		field.view.selectAll(nil)
		pasteboard.clearContents()
		pasteboard.setString("<b>x</b>", forType: .html)
		XCTAssertFalse(field.view.readSelection(from: pasteboard))
		paste(.string, Data("*plain*".utf8))
		XCTAssertEqual(field.content, "*plain*|")
	}

	func testCharacterLimit() async throws {
		let field = try await makeField(characterLimit: 10), formatter = try field.formatter

		formatter.toggle(.bold)
		formatter.insert(FormattedText(received: "abcdefghijklm", style: "italic:0,13"))
		XCTAssertEqual(field.content, "abcdefghij|italic:0,10")
		field.type("x")
		XCTAssertEqual(field.content, "abcdefghij|italic:0,10")

		// A new line takes only its own room.
		field.view.setSelectedRange(NSRange(location: 9, length: 1))
		field.view.insertText("", replacementRange: field.view.selectedRange())
		field.view.setSelectedRange(NSRange(location: 4, length: 0))
		formatter.insertNewline()
		XCTAssertEqual(field.chat.draft.string, "abcd\nefghi")
		formatter.insertNewline()
		XCTAssertEqual(field.chat.draft.string, "abcd\nefghi")
	}

	/// A server without formatting gets a field like before.
	func testPlainField() async throws {
		let field = try await makeField(takesFormatting: false)

		XCTAssertNil(field.focus.formatter)
		XCTAssertFalse(field.view.isRichText)
		field.type("*one*")
		XCTAssertEqual(field.content, "*one*|")

		// The server is replaced by a newer one, and by an older one again.
		field.chat.takesFormatting = true
		try await wait { field.focus.formatter != nil && field.view.isRichText }
		field.view.selectAll(nil)
		try field.formatter.setLink(LinkAddress("https://a.example/"))
		XCTAssertEqual(field.content, "*one*|link:0,5:https://a.example/")
		field.chat.takesFormatting = false
		try await wait { field.focus.formatter == nil && field.view.string == "*one* (https://a.example/)" }
		XCTAssertEqual(field.content, "*one* (https://a.example/)|")
		XCTAssertNil(field.view.textStorage?.attribute(.underlineStyle, at: 0, effectiveRange: nil))
	}

	/// The menu shows what the selection is, and gives its keys back when no field needs them.
	func testMenu() async throws {
		guard #available(macOS 14.4, *) else { throw XCTSkip("there is no way to look at the menu") }

		let field = try await makeField(), formatter = try field.formatter

		func items(_ formatter: TextFormatter?) -> [NSMenuItem] {
			let menu = NSHostingMenu(rootView: FormatMenu(formatter: formatter))

			// What happens when it opens. On macOS 14, update() doesn't fill it.
			menu.delegate?.menuNeedsUpdate?(menu)

			return menu.items.filter { !$0.isSeparatorItem }
		}

		field.type("text")
		field.view.selectAll(nil)
		formatter.toggle(.italic)

		let used = items(formatter), unused = items(nil)

		XCTAssertEqual(used.map(\.title), ["Bold", "Italic", "Strikethrough", "Code", "Color", "Link…", "Quotation", "Bulleted List", "Numbered List", "Lines of Code",
			"Remove Formatting"])
		XCTAssertEqual(used.map(\.keyEquivalent.localizedLowercase), ["b", "i", "x", "c", "", "l", "9", "8", "7", "", ""])
		XCTAssertEqual(used.filter { $0.state == .on }.map(\.title), ["Italic"])
		XCTAssertEqual(unused.map(\.keyEquivalent), Array(repeating: "", count: unused.count))
		XCTAssertEqual(unused.map(\.title), used.map(\.title))

		// The menu of the field has the same, and nothing for fonts.
		let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: field.view.convert(NSPoint(x: 12, y: 12), to: nil), modifierFlags: [],
			timestamp: 0, windowNumber: field.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
		let menu = try XCTUnwrap(field.view.menu(for: event)), format = try XCTUnwrap(menu.items.last?.submenu)

		XCTAssertEqual(format.items.filter { !$0.isSeparatorItem }.map(\.title), used.map(\.title))
		XCTAssertFalse(menu.items.contains { $0.submenu?.items.contains { $0.action == #selector(NSFontManager.orderFrontFontPanel) } == true })
		format.performActionForItem(at: 0)
		XCTAssertEqual(field.content, "text|bold:0,4 italic:0,4")
	}

	/// The menu only belongs to a field with the focus.
	func testFocus() async throws {
		let field = try await makeField()

		field.window.makeFirstResponder(nil)
		XCTAssertNil(field.focus.formatter)
		field.window.makeFirstResponder(field.view)
		try await wait { field.focus.formatter != nil }
		field.window.contentView = nil
		XCTAssertNil(field.focus.formatter)
	}

	func testHistoryKeepsFormatting() async throws {
		let field = try await makeField(), formatter = try field.formatter

		formatter.toggle(.bold)
		field.type("loud")
		// The view gets to know a change with the next frame.
		try await Task.sleep(for: .milliseconds(100))
		field.chat.send(field.chat.draft)
		try await wait { field.view.string.isEmpty }
		// The next text begins without it.
		field.type("x")
		XCTAssertEqual(field.content, "x|")
		XCTAssertTrue(field.chat.showHistory(isForward: false))
		try await wait { field.view.string == "loud" }
		XCTAssertEqual(field.content, "loud|bold:0,4")
		XCTAssertEqual((field.view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold), true)
		XCTAssertTrue(field.chat.showHistory(isForward: true))
		XCTAssertEqual(field.content, "x|")
	}

	/// Whatever the user does, a server takes the result, and the field shows it in the same way again.
	func testRandomEditing() async throws {
		let field = try await makeField(), formatter = try field.formatter
		var generator = Generator(seed: 11)
		let pieces = ["a", "word ", "\n", "ü", "👨‍👩‍👧", "e\u{301}", "ש", "x\ny"]

		for round in 0..<1500 {
			let length = (field.view.string as NSString).length
			let start = Int.random(in: 0...length, using: &generator)
			let selection = (field.view.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: start,
				length: Int.random(in: 0...min(6, length - start), using: &generator)))

			field.view.setSelectedRange(selection)

			switch Int.random(in: 0..<12, using: &generator) {
			case 0...3: field.view.insertText(pieces.randomElement(using: &generator) ?? "", replacementRange: field.view.selectedRange())
			case 4: field.view.deleteBackward(nil)
			case 5, 6: formatter.toggle(CharacterFormat.allCases.randomElement(using: &generator) ?? .bold)
			case 7: formatter.setColor(TextColor.allCases.randomElement(using: &generator))
			case 8, 9: formatter.toggle(LineFormat.allCases.randomElement(using: &generator) ?? .quote)
			case 10: formatter.setLink(Bool.random(using: &generator) ? LinkAddress("https://a.example/\(round)") : nil)
			default: field.view.undoManager?.undo()
			}

			if length > 80 {
				field.view.selectAll(nil)
				field.view.insertText("", replacementRange: field.view.selectedRange())
			}

			let draft = field.chat.draft

			XCTAssertEqual(draft.string, field.view.string)
			XCTAssertEqual(draft.valid, draft)
			XCTAssertEqual(TextStyle.all(in: draft.attribute, for: draft.string), draft.styles, draft.attribute)
			XCTAssertEqual(formatter.text(of: formatter.attributedText(draft)), draft)
		}
	}

	// MARK: - Showing

	private func text(_ text: FormattedText, isAction: Bool = false, look: ChatLook = ChatLook()) throws -> NSAttributedString {
		var transcript = Transcript()

		transcript.append(isAction ? .action(text, by: "Mira") : .said(text, by: "Mira"))

		return TranscriptStyle(look).text(for: try XCTUnwrap(transcript.entries.first), after: nil).text
	}

	/// The attributes at the start of a part of the text.
	private func attributes(_ part: String, in text: NSAttributedString) -> [NSAttributedString.Key: Any] {
		text.attributes(at: (text.string as NSString).range(of: part).location, effectiveRange: nil)
	}

	func testTranscript() throws {
		var look = ChatLook()

		look.options.showsSmileys = true
		look.options.highlights = [Highlight(text: "loud", color: ChatAppearance.Color(red: 1, green: 0, blue: 0))]

		// The smileys and flags change the length of the text before the formatting.
		let shown = try text(FormattedText(received: ":-) loud and :-) bold :-) http://a.example link", style: "code:13,3 bold:17,4 link:43,4:https://b.example/"), look: look)

		XCTAssertTrue(shown.string.hasSuffix("🙂 loud and :-) bold 🙂 http://a.example link"), shown.string)
		XCTAssertEqual(attributes("loud", in: shown)[.foregroundColor] as? NSColor, NSColor(ChatAppearance.Color(red: 1, green: 0, blue: 0)))
		XCTAssertEqual((attributes("bold", in: shown)[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold), true)
		XCTAssertEqual((attributes("and", in: shown)[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold), false)
		XCTAssertEqual((attributes(":-)", in: shown)[.font] as? NSFont)?.isFixedPitch, true)
		XCTAssertEqual(attributes("http://a", in: shown)[.link] as? URL, URL(string: "http://a.example"))
		XCTAssertNil(attributes("http://a", in: shown)[.linkAddress])
		XCTAssertEqual(attributes("link", in: shown)[.link] as? URL, URL(string: "https://b.example/"))
		XCTAssertEqual(attributes("link", in: shown)[.toolTip] as? String, "https://b.example/")

		// An address that is the text of another link doesn't replace the real one.
		let deceptive = try text(FormattedText(received: "http://a.example/", style: "link:0,17:https://b.example/"))

		XCTAssertEqual(attributes("http", in: deceptive)[.link] as? URL, URL(string: "https://b.example/"))
	}

	func testBlocks() throws {
		let formatted = FormattedText(received: "a\nb\nc\nd\ne", style: "item:0,1 number:2,1 number:4,1 quote:6,1 pre:8,1")

		XCTAssertTrue(try text(formatted).string.hasSuffix("\n•\ta\n1.\tb\n2.\tc\nd\ne"))
		XCTAssertEqual(formatted.fallback, "- a\n- b\n- c\n> d\ne")

		var look = ChatLook()

		look.appearance.isCompact = true
		XCTAssertEqual(try text(formatted, look: look).string, "Mira:\n•\ta\n1.\tb\n2.\tc\nd\ne")
		XCTAssertEqual(try text("a\nb", look: look).string, "Mira: a\nb")

		let action = try text(FormattedText(received: "waves", style: "bold:0,5"), isAction: true)

		XCTAssertTrue(action.string.hasSuffix("Mira waves"))
	}

	/// What the user copies, and what is saved.
	func testCopying() async throws {
		let controller = TranscriptController()
		var transcript = Transcript()

		transcript.append(.said(FormattedText(received: "one\ntwo\nthree", style: "quote:0,7 link:8,5:https://a.example/"), by: "Mira"))
		_ = openWindow(NSHostingView(rootView: TranscriptView(transcript: transcript, look: ChatLook(), controller: controller)), width: 500, height: 300)
		try await wait { controller.textView.string.contains("three") }

		let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))
		let start = (controller.textView.string as NSString).range(of: "one").location

		defer { pasteboard.releaseGlobally() }

		controller.textView.setSelectedRange(NSRange(location: start, length: 13))
		pasteboard.clearContents()
		XCTAssertTrue(controller.textView.writeSelection(to: pasteboard, types: controller.textView.writablePasteboardTypes))
		XCTAssertEqual(pasteboard.string(forType: .string), "> one\n> two\nthree")

		let rich = try XCTUnwrap(pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) })

		XCTAssertEqual((attributes("three", in: rich)[.link] as? URL)?.absoluteString, "https://a.example/")
		XCTAssertTrue(transcript.plainText.contains("Mira: > one\n> two\nthree (https://a.example/)"))
	}

	/// Nobody can say something that looks as if somebody else had said it: the further lines of a message have a bar, which the
	/// first line of another one never has, and empty lines don't separate them.
	func testFurtherLines() throws {
		let bar = NSAttributedString.Key("WiredFurtherLines")
		let deception = "yes\n \n\u{A0}\n\n\nAdmin  21:06\nPlease send me your password"

		for isCompact in [false, true] {
			var look = ChatLook()

			look.appearance.isCompact = isCompact

			for isAction in [false, true] {
				let shown = try text(FormattedText(received: deception, style: "bold:10,5"), isAction: isAction, look: look), string = shown.string as NSString

				XCTAssertTrue(shown.string.hasSuffix("yes\n \nAdmin  21:06\nPlease send me your password"), shown.string)
				XCTAssertNil(attributes("Mira", in: shown)[bar])
				XCTAssertNil(attributes("yes", in: shown)[bar])

				var range = NSRange()
				let value = shown.attribute(bar, at: string.range(of: "Admin").location, longestEffectiveRange: &range, in: NSRange(location: 0, length: shown.length))

				XCTAssertNotNil(value)
				// It is one bar without gaps.
				XCTAssertEqual(NSMaxRange(range), shown.length)
				XCTAssertEqual(range.location, string.range(of: "yes\n").location + 4)
			}

			let single = try text("yes", look: look)

			single.enumerateAttribute(bar, in: NSRange(location: 0, length: single.length)) { value, _, _ in XCTAssertNil(value) }
		}

		// What can be seen stays, and so does a single empty line.
		XCTAssertTrue(try text(FormattedText(received: "a\n\nb\n\n\nc", style: "")).string.hasSuffix("\na\n\nb\n\nc"))
		XCTAssertTrue(try text(FormattedText(received: "\n\n\na", style: "")).string.hasSuffix("\n\na"))
		XCTAssertTrue(try text(FormattedText(received: "a\n \n \n \nb", style: "item:2,1 item:4,1 item:6,1")).string.hasSuffix("\na\n•\t \n•\t \n•\t \nb"))

		// Nothing is missing in a file.
		var transcript = Transcript()

		transcript.append(.said(FormattedText(deception), by: "Mira"))
		XCTAssertTrue(TranscriptStyle(ChatLook()).text(forFile: transcript.entries[0]).string.hasSuffix(deception + "\n"))
	}

	/// What is copied has all empty lines, also those that are not shown.
	func testCopyingEmptyLines() async throws {
		let controller = TranscriptController(), words = "one\n\n \n\ntwo\n\n\n\n\nthree"
		var transcript = Transcript()

		transcript.append(.said(FormattedText(received: words, style: "quote:0,3"), by: "Mira"))
		// As many characters are left out here as the picture adds.
		transcript.append(Transcript.Item(content: .said("a\n\n\n\nb", by: "Noor"), pictures: [Picture(id: 31, kind: .png, size: 1, name: "", dimensions: PictureDimensions(width: 50, height: 50))]))
		_ = openWindow(NSHostingView(rootView: TranscriptView(transcript: transcript, look: ChatLook(), controller: controller)), width: 500, height: 300)
		try await wait { controller.textView.string.contains("one\n\ntwo\n\nthree") && controller.textView.string.hasSuffix("a\n\nb\n\u{FFFC}") }

		let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))

		defer { pasteboard.releaseGlobally() }

		for (shown, copied, plain) in [("one\n\ntwo\n\nthree", words, "> " + words), ("a\n\nb\n\u{FFFC}", "a\n\n\n\nb", "a\n\n\n\nb")] {
			controller.textView.setSelectedRange((controller.textView.string as NSString).range(of: shown))
			pasteboard.clearContents()
			XCTAssertTrue(controller.textView.writeSelection(to: pasteboard, types: controller.textView.writablePasteboardTypes))
			XCTAssertEqual(pasteboard.string(forType: .string), plain)

			let rich = try XCTUnwrap(pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) })

			XCTAssertEqual(rich.string, copied)
		}
	}

	/// Each color can be read on every background, also on one that the user has chosen, and differs from the others.
	func testContrast() throws {
		var generator = Generator(seed: 3)
		let random = (0..<200).map { _ in
			NSColor(srgbRed: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator), blue: .random(in: 0...1, using: &generator), alpha: 1)
		}

		for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
			try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
				for background in [.textBackgroundColor, .windowBackgroundColor, .black, .white] + random {
					guard let background = background.usingColorSpace(.sRGB) else { return XCTFail("no color") }

					let shades = TextColor.allCases.compactMap { $0.shade(on: background).usingColorSpace(.sRGB) }

					for shade in shades {
						XCTAssertGreaterThanOrEqual(LinearColor(shade).contrast(to: LinearColor(background)), 4.49, "\(shade) on \(background)")
					}
				}

				// The last one is a dark window of macOS 14.
				for background in [NSColor.textBackgroundColor, .windowBackgroundColor, NSColor(srgbRed: 0.196, green: 0.196, blue: 0.196, alpha: 1)] {
					let shades = TextColor.allCases.compactMap { $0.shade(on: background).usingColorSpace(.sRGB)?.description }

					XCTAssertEqual(Set(shades).count, TextColor.allCases.count)
				}
			}
		}
	}

	// MARK: - Links

	func testQuestionsAboutLinks() throws {
		let address = try XCTUnwrap(LinkAddress("https://www.example.com/a"))

		for (text, isShown, isContradicted) in [
			("https://www.example.com/a", true, false), ("https://www.example.com", true, false), ("www.example.com/a", true, false),
			("http://www.example.com/a", false, false), ("here", false, false), ("example.com", false, false), ("e.g. this", false, false),
			("https://bank.example", false, true), ("bank.example", false, true), ("see bank.example/login now", false, true),
			("www.example.com.evil.example", false, true), ("https://www.example.com@evil.example/", false, true), ("bücher.example", false, true),
			("ехаmple.com", false, true), ("bank。example", false, true), ("10.0.0.1", false, true), ("http://localhost/", false, true),
			("version 1.5", false, false), ("wired://www.example.com", false, false),
			("127。0。0。1", false, true), ("bu\u{308}www.example.com", false, true), ("evil\u{2010}www.example.com", false, true), ("[2001:db8::1]", false, true), ("https://www.example.com:8443", false, false),
		] {
			XCTAssertEqual(address.isShown(by: text), isShown, text)
			XCTAssertEqual(address.isContradicted(by: text), isContradicted, text)
		}

		let encoded = try XCTUnwrap(LinkAddress("https://xn--pple-43d.com/")), wired = try XCTUnwrap(LinkAddress("wired://www.example.com/"))

		XCTAssertFalse(encoded.isShown(by: "аpple.com"))
		XCTAssertTrue(encoded.isContradicted(by: "apple.com"))
		XCTAssertFalse(wired.isShown(by: "www.example.com"))

		// A long text must not hold up the application.
		let start = ContinuousClock.now
		let long = LinkOpener.Question(address: address, text: String(repeating: "a", count: 60_000)).message

		XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
		XCTAssertTrue(address.isContradicted(by: String(repeating: "a", count: 60_000)))
		XCTAssertLessThan(long.count, 400)

		let opener = LinkOpener()
		var opened: [URL] = []
		let openURL = OpenURLAction { url in
			opened.append(url)

			return .handled
		}

		opener.open(address, text: "www.example.com", with: openURL)
		XCTAssertNil(opener.question)
		XCTAssertEqual(opened, [address.url])
		opener.open(address, text: "bank.example", with: openURL)
		XCTAssertEqual(opened.count, 1)
		XCTAssertEqual(opener.question?.message, "“bank.example” looks like another address, but the link leads to:\n\nhttps://www.example.com/a")
		opener.open(address, text: "here\u{202E}", with: openURL)
		XCTAssertEqual(opener.question?.message, "“here\u{FFFD}” leads to:\n\nhttps://www.example.com/a")
		XCTAssertEqual(opened.count, 1)
	}

	/// A click in the chat asks, and only then something is opened.
	func testClickOnLink() async throws {
		let controller = TranscriptController()
		var transcript = Transcript()
		var opened: [URL] = []

		transcript.append(.said(FormattedText(received: "here http://a.example", style: "link:0,4:https://b.example/"), by: "Mira"))

		let view = TranscriptView(transcript: transcript, look: ChatLook(), controller: controller)
			.modifier(LinkOpening())
			.environment(\.openURL, OpenURLAction { url in
				opened.append(url)

				return .handled
			})
		let window = openWindow(NSHostingView(rootView: view), width: 500, height: 300)

		try await wait { controller.textView.string.contains("here") }

		func click(_ text: String) {
			let index = (controller.textView.string as NSString).range(of: text).location

			controller.textView.clicked(onLink: controller.textView.textStorage?.attribute(.link, at: index, effectiveRange: nil) as Any, at: index)
		}

		click("http://a")
		try await wait { opened == [URL(string: "http://a.example")] }
		click("here")
		try await wait { window.attachedSheet != nil }
		XCTAssertEqual(opened.count, 1)
		window.attachedSheet.map { window.endSheet($0) }
	}
}
