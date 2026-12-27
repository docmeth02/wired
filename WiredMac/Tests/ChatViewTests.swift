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
		let textView = chat.transcriptController.textView, manager = try XCTUnwrap(textView.layoutManager), container = try XCTUnwrap(textView.textContainer)
		let characters = (textView.string as NSString).range(of: text, options: .backwards)

		XCTAssertNotEqual(characters.location, NSNotFound, text)

		let frame = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil), in: container)
		let point = NSPoint(x: frame.minX + 3 + textView.textContainerOrigin.x, y: frame.midY + textView.textContainerOrigin.y)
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
