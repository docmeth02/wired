import SwiftUI
import XCTest

@testable import WiredMacKit

/// The chat of a server for Wired 1.2 in a window, with keys and the pointer.
final class ChatViewTests: ViewTestCase {
	private func connect(_ model: AppModel, version: TestServer.Version = .simulated, login: String = "admin") async throws -> (session: Session, server: TestServer) {
		let server = try await startServer(.wired, version: version)

		model.form = AppModel.Form(address: server.address.hostAndPort, login: login, password: login == Credentials.guest ? "" : "secret")
		model.connect()
		try await wait { model.sessions.last?.publicChat.people.count == 1 && model.sessions.last?.ownPerson != nil }

		return (model.sessions[model.sessions.count - 1], server)
	}

	private func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
		window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
			context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
	}

	private func click(_ text: String, in chat: Chat, _ window: NSWindow) throws {
		try send([.leftMouseDown, .leftMouseUp], at: text, in: chat, window)
	}

	/// The events come to the place of a text in the chat, without the pointer of the user.
	private func send(_ types: [NSEvent.EventType], at text: String, in chat: Chat, _ window: NSWindow) throws {
		let textView = chat.transcriptController.textView
		let point = try point(of: text, in: textView)
		let events = try types.map { type in
			try XCTUnwrap(NSEvent.mouseEvent(with: type, location: textView.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
				windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
		}

		// The text view waits for the end of the click.
		events.dropFirst().forEach { NSApp.postEvent($0, atStart: false) }

		if types[0] == .leftMouseDown {
			textView.mouseDown(with: events[0])
		} else {
			textView.trackingAreas.forEach { ($0.owner as? NSResponder)?.mouseMoved(with: events[0]) }
		}
	}

	private func point(of text: String, in textView: NSTextView) throws -> NSPoint {
		let manager = try XCTUnwrap(textView.layoutManager), container = try XCTUnwrap(textView.textContainer)
		let characters = (textView.string as NSString).range(of: text, options: .backwards)

		XCTAssertNotEqual(characters.location, NSNotFound, text)

		let frame = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil), in: container)

		return NSPoint(x: frame.minX + 3 + textView.textContainerOrigin.x, y: frame.midY + textView.textContainerOrigin.y)
	}

	private func buttons(in view: NSView) -> [NSButton] {
		view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) }
	}

	/// Answers a line with the button beside it, the menu and the keys, and goes to what was answered.
	func testReplies() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, server) = try await connect(model)
		let mira = try await logIn("Mira", to: server)
		let chat = session.publicChat, controller = chat.transcriptController, textView = controller.textView
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		mira.submit("Where is the map?", in: mira.publicChat)
		try await wait { chat.transcript.entries.last?.plainText == "Mira: Where is the map?" }

		for number in 1...40 {
			session.submit(FormattedText("Line \(number)."), in: chat)
		}

		try await wait { chat.transcript.entries.last?.plainText == "Alex: Line 40." && textView.string.contains("Line 40.") && session.canAnswerLines(of: chat) }

		// The buttons are only there for the line under the pointer.
		XCTAssertEqual(buttons(in: textView).count, 0)
		try send([.mouseMoved], at: "Line 40.", in: chat, window)

		let button = try XCTUnwrap(buttons(in: textView).first)

		XCTAssertEqual(button.toolTip, "Reply")
		button.performClick(nil)
		XCTAssertEqual(chat.answered?.quote, .text("Line 40.", by: "Alex", isOwn: true))
		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		// Escape first ends the reply and leaves the text.
		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		field.insertText("Hello", replacementRange: field.selectedRange())
		try press("\u{1B}", 53, in: window)
		XCTAssertNil(chat.answered)
		XCTAssertEqual(chat.draft, "Hello")
		try press("\u{1B}", 53, in: window)
		try await wait { chat.draft.isEmpty }

		// The last line of somebody else.
		let answerable = try XCTUnwrap(session.lastAnswerableLine(in: chat))

		XCTAssertEqual(answerable.content.text, "Where is the map?")
		chat.answer(answerable)
		session.submit("Here", in: chat)
		try await wait { textView.string.hasSuffix("Mira: Where is the map?\nHere") && controller.isAtEnd }

		// A click goes there, one on the words does not.
		try click("Here", in: chat, window)
		XCTAssertTrue(controller.isAtEnd)
		try click("Mira: Where is", in: chat, window)
		try await wait { !controller.isAtEnd && textView.visibleCharacters.map { (textView.string as NSString).substring(with: $0).contains("Where is the map?") } == true }

		// What is copied and saved are the words only.
		let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))

		defer { pasteboard.releaseGlobally() }

		textView.setSelectedRange(NSRange(location: (textView.string as NSString).range(of: "Mira: Where").location - 3, length: "\u{21A9}\u{FE0E} Mira: Where is the map?\nHere".utf16.count))
		pasteboard.clearContents()
		XCTAssertTrue(textView.writeSelection(to: pasteboard, types: textView.writablePasteboardTypes))
		XCTAssertEqual(pasteboard.string(forType: .string), "Here")
		XCTAssertEqual(pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }?.string, "Here")

		// Without the version for it, the line has no button.
		let (old, _) = try await connect(model, version: .plain)

		old.submit("Hello", in: old.publicChat)
		try await wait { old.publicChat.transcript.entries.last?.plainText == "Alex: Hello" && old.publicChat.transcriptController.textView.string.contains("Hello") }
		try send([.mouseMoved], at: "Hello", in: old.publicChat, window)
		XCTAssertEqual(buttons(in: old.publicChat.transcriptController.textView).count, 0)
		mira.close()
	}

	/// Reacts with a click on a reaction, the panel and the menu, without moving what the user reads.
	func testReactions() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, server) = try await connect(model)

		try await server.order("account mira react=1")

		let mira = try await logIn("Mira", to: server, login: "mira"), guest = try await logIn("Noor", to: server)
		let chat = session.publicChat, controller = chat.transcriptController, textView = controller.textView
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		for number in 1...60 {
			mira.submit(FormattedText("Line \(number)."), in: mira.publicChat)
		}

		// The chat has opened at the first of these lines, which are unread.
		try await wait { textView.string.hasSuffix("Line 60.") && session.canReact && mira.canReact }
		controller.scrollToEnd()
		try await wait { controller.isAtEnd }

		func line(_ number: Int) throws -> Transcript.Entry {
			try XCTUnwrap(chat.transcript.entries.first { $0.content.text.string == "Line \(number)." })
		}

		// The end stays in view when something appears below the last line.
		let last = try XCTUnwrap(line(60).number)

		// Mira can get the line later.
		try await wait { mira.canReact(to: last) }
		mira.react(with: "👍", to: last)
		try await wait { textView.string.hasSuffix("Line 60.\n\u{A0}👍\u{202F}1\u{A0}") && controller.isAtEnd }
		try click("👍", in: chat, window)
		try await wait { textView.string.hasSuffix("👍\u{202F}2\u{A0}") }
		XCTAssertEqual(try line(60).reactions, [Reaction(emoji: "👍", count: 2, isOwn: true)])

		// What the user reads further up stays where it is.
		let start = (textView.string as NSString).range(of: "Line 20.").location

		textView.scrollRangeToVisible(NSRange(location: start, length: 1))
		try await wait { !controller.isAtEnd }

		let oldPlace = place(of: "Line 25.", in: textView)

		mira.react(with: "🦉", to: try XCTUnwrap(line(5).number))
		mira.react(with: "🦉", to: try XCTUnwrap(line(2).number))
		try await wait { textView.string.components(separatedBy: "🦉").count == 3 }
		XCTAssertEqual(place(of: "Line 25.", in: textView), oldPlace, accuracy: 1)

		// Also in a line that is higher than the view, whose end changes.
		let words = (1...600).map { "word\($0)" }.joined(separator: " ")

		mira.submit(FormattedText(words), in: mira.publicChat)
		try await wait { textView.string.contains("word600") }

		let long = try XCTUnwrap(chat.transcript.entries.last?.number)

		textView.scrollRangeToVisible((textView.string as NSString).range(of: "word300"))
		try await wait { !controller.isAtEnd }

		let place = place(of: "word300", in: textView)

		try await wait { mira.canReact(to: long) }
		mira.react(with: "🦉", to: long)
		try await wait { textView.string.components(separatedBy: "🦉").count == 4 }
		XCTAssertEqual(self.place(of: "word300", in: textView), place, accuracy: 1)
		mira.delete(try XCTUnwrap(mira.publicChat.transcript.entries.last))
		try await wait { !textView.string.contains("word600") }

		// The menu has the usual ones, and the button beside the line opens the panel.
		controller.scrollToEnd()
		try send([.mouseMoved], at: "Line 60.", in: chat, window)
		XCTAssertEqual(buttons(in: textView).map(\.toolTip), ["Reply", "React"])

		let item = try XCTUnwrap(menu(at: "Line 60.", in: chat, window)?.items.first { $0.title == "React" }?.submenu)

		XCTAssertEqual(item.items.map(\.title), CommonEmoji.all + ["More Emoji…"])
		XCTAssertEqual(item.items.map(\.state), [.on] + Array(repeating: .off, count: 6))
		item.performActionForItem(at: 3)
		try await wait { try! line(60).reactions.map(\.emoji) == ["👍", "🎉"] }

		// The picker of the system types into a view of its own, and then the field has the focus again.
		let field = window.firstResponder
		let catcher = try XCTUnwrap(EmojiCatcher.catchEmoji(in: textView, at: .zero) { [last] in session.react(with: $0, to: last) })

		XCTAssertTrue(window.firstResponder === catcher)
		catcher.insertText("🐙", replacementRange: NSRange(location: NSNotFound, length: 0))
		XCTAssertTrue(window.firstResponder === field)
		XCTAssertNil(catcher.superview)
		try await wait { try! line(60).reactions.map(\.emoji) == ["👍", "🎉", "🐙"] }

		// A guest sees them, and can't add any.
		XCTAssertFalse(guest.canReact)
		try await wait { guest.reactions(to: last).count == 3 }
		XCTAssertNil(alerts.current)
	}

	private func place(of text: String, in textView: NSTextView) -> CGFloat {
		guard let manager = textView.layoutManager else { return 0 }

		let glyph = manager.glyphIndexForCharacter(at: (textView.string as NSString).range(of: text).location)

		return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - textView.visibleRect.minY
	}

	private func menu(at text: String, in chat: Chat, _ window: NSWindow) throws -> NSMenu? {
		let textView = chat.transcriptController.textView
		let point = try point(of: text, in: textView)

		return textView.menu(for: try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: textView.convert(point, to: nil), modifierFlags: [], timestamp: 0,
			windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
	}

	/// How long thousands of lines with replies and reactions take, and one more reaction among them.
	func testManyRepliesAndReactions() throws {
		let model = try makeModel(bookmarks: [])
		let look = model.settings.chatLook
		var transcript = Transcript()
		let controller = TranscriptController()
		let people = (0..<5).map { Person(nick: "User \($0)", login: "user\($0)", isMember: true) }

		func items(_ range: Range<Int>, isPlain: Bool) -> [Transcript.Item] {
			range.map { index in
				let person = people[index % 5]
				var item = Transcript.Item(content: .said("Line \(index)", by: person.nick), person: person, date: .now, number: EntryID(index + 1))

				if !isPlain {
					item.answeredNumber = index > 10 ? EntryID(index - 5) : nil
					item.reactions = [Reaction(emoji: "👍", count: 3, isOwn: index % 2 == 0), Reaction(emoji: "🎉", count: 1, isOwn: false)]
				}

				return item
			}
		}

		func makeView() -> TranscriptView { TranscriptView(transcript: transcript, look: look, controller: controller) }

		let hostingView = NSHostingView(rootView: makeView())

		_ = openWindow(hostingView, width: 700, height: 500)

		func measure(_ change: () -> Void) -> Duration {
			let start = ContinuousClock.now

			change()
			hostingView.rootView = makeView()
			hostingView.layoutSubtreeIfNeeded()
			hostingView.display()

			return ContinuousClock.now - start
		}

		let plain = measure { transcript.insert(items(0..<4000, isPlain: true)) }

		transcript.clear()
		_ = measure {}

		let rich = measure { transcript.insert(items(0..<4000, isPlain: false)) }
		var change = Duration.zero, next = Duration.zero

		for index in 0..<20 {
			let message = try ReactionChange(Fields("\(3900 + index)\u{1C}🦉\u{1C}1\u{1C}Mira\u{1C}mira\u{1C}1"))

			change += measure { transcript.changeReactions(message, isOwn: false) }
			next += measure { items(4000 + index..<4001 + index, isPlain: false).forEach { transcript.append($0) } }
		}

		print("4000 plain lines:", plain, "with replies and reactions:", rich, "one reaction:", change / 20, "one more line:", next / 20)
		XCTAssertEqual(controller.textView.string.components(separatedBy: "🦉").count, 21)
		XCTAssertLessThan(rich, plain * 20)
		XCTAssertLessThan(change / 20, rich / 10)
		XCTAssertLessThan(next / 20, rich / 10)
	}

	/// Shift-Return begins a new line if the server keeps the lines together, and sends the text to others.
	func testSeveralLines() async throws {
		let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))

		defer { pasteboard.releaseGlobally() }

		for version in [TestServer.Version.simulated, .plain] {
			let model = try makeModel(bookmarks: [])
			let (session, _) = try await connect(model, version: version)
			let chat = session.publicChat
			let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

			try await wait { (window.firstResponder as? NSTextView)?.isEditable == true && session.takesLinesInChat == (version == .simulated) }

			let field = try XCTUnwrap(window.firstResponder as? NSTextView), scrollView = try XCTUnwrap(field.enclosingScrollView)
			let height = scrollView.frame.height

			field.insertText("one", replacementRange: field.selectedRange())
			try press("\r", 36, .shift, in: window)

			if version == .simulated {
				try await wait { chat.draft.string == "one\n" && scrollView.frame.height > height }
				pasteboard.clearContents()
				pasteboard.setString("two\nthree", forType: .string)
				XCTAssertTrue(field.readSelection(from: pasteboard))
				try await wait { chat.draft.string == "one\ntwo\nthree" }
				try press("\r", 36, in: window)
				try await wait { chat.transcript.entries.last?.plainText == "Alex: one\ntwo\nthree" && scrollView.frame.height == height }

				// In a compact chat, the lines after the first one are indented.
				let textView = chat.transcriptController.textView

				model.settings.chatAppearance.isCompact = true
				try await wait { textView.string.hasSuffix("Alex: one\ntwo\nthree") }
				XCTAssertEqual(["Alex: one", "two", "three"].map { line in
					let start = (textView.string as NSString).range(of: line, options: .backwards).location

					return (textView.textStorage?.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent
				}, [0, 12, 12] as [CGFloat?])
				model.settings.chatAppearance.isCompact = false

				// The field doesn't take the place of the chat.
				chat.draft = FormattedText(String(repeating: "line\n", count: 60))
				try await wait { scrollView.frame.height == 150 }
			} else {
				try await wait { chat.transcript.entries.last?.plainText == "Alex: one" }
			}

			model.close(session)
		}
	}
}
