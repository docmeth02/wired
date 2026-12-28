import SwiftUI
import XCTest

@testable import WiredMacKit

/// The names of emoji where text is written.
final class EmojiTests: ViewTestCase {
	@MainActor
	private final class Keys {
		var sent: [String] = []
		var completedCount = 0
		var upCount = 0
	}

	private struct FieldView: View {
		@Bindable var chat: Chat
		let settings: WiredMacKit.Settings
		let focus: FormattingFocus
		let characterLimit: Int
		let keys: Keys

		var body: some View {
			VStack {
				Spacer()
				InputField(text: $chat.draft, prompt: "Prompt", takesFormatting: chat.takesFormatting, characterLimit: characterLimit) { key in
					switch key {
					case .send:
						keys.sent.append(chat.draft.string)
						chat.draft = FormattedText()
					case .complete: keys.completedCount += 1
					case .previous: keys.upCount += 1
					default: return false
					}

					return true
				}
			}
			.environment(focus)
			.environment(\.replacesEmojiNames, settings.replacesEmojiNames)
			.background(.background)
		}
	}

	private struct Field {
		let chat: Chat
		let settings: WiredMacKit.Settings
		let focus: FormattingFocus
		let keys: Keys
		let view: NSTextView
		let window: NSWindow

		@MainActor var content: String { "\(chat.draft.string.debugDescription.dropFirst().dropLast())|\(chat.draft.attribute)" }

		/// The list with the suggestions, if it is open.
		@MainActor var list: NSWindow? { window.childWindows?.first }

		/// What VoiceOver finds in the list.
		@MainActor var suggestions: [String] {
			var names: [String] = []

			func walk(_ element: NSObject) {
				if element.accessibilityText("accessibilityRole", .role) == NSAccessibility.Role.button.rawValue, let name = element.accessibilityName {
					names.append(name)
				}

				element.accessibilityElements.forEach(walk)
			}

			list.map(walk)

			return names
		}

		/// Sends a key for each character.
		@MainActor func type(_ text: String) throws {
			for character in text {
				try press(String(character), 0)
			}
		}

		@MainActor func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
			window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
				context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
		}

		@MainActor func clear() {
			view.selectAll(nil)
			view.deleteBackward(nil)
		}
	}

	private static let up = "\u{F700}", down = "\u{F701}", escape = "\u{1B}"

	private func makeField(takesFormatting: Bool = true, characterLimit: Int = .max, width: Double = 500) async throws -> Field {
		let chat = Chat(1) { _ in false }, focus = FormattingFocus(), keys = Keys()
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		chat.takesFormatting = takesFormatting

		let window = openWindow(NSHostingView(rootView: FieldView(chat: chat, settings: settings, focus: focus, characterLimit: characterLimit, keys: keys)),
			width: width, height: 260)

		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true && (focus.formatter != nil) == takesFormatting }

		return Field(chat: chat, settings: settings, focus: focus, keys: keys, view: try XCTUnwrap(window.firstResponder as? NSTextView), window: window)
	}

	// MARK: - Names

	func testTable() {
		let start = ContinuousClock.now
		let names = EmojiNames(EmojiTable.text)
		let duration = start.duration(to: .now)

		print("The table was read in \(duration).")
		XCTAssertLessThan(duration, .milliseconds(200))
		XCTAssertLessThan(EmojiTable.text.utf8.count, 80_000)

		for (name, emoji) in [("smile", "😄"), ("+1", "👍"), ("thumbsup", "👍"), ("Heart", "❤️"), ("de", "🇩🇪"), ("100", "💯"), ("black_bird", "🐦‍⬛")] {
			XCTAssertEqual(names[name], emoji)
		}

		XCTAssertNil(names["smil"])
		XCTAssertNil(names[""])

		// All of them can be sent, typed and shown.
		let font = NSFont.systemFont(ofSize: 15)

		func width(_ emoji: String) -> Double { NSAttributedString(string: emoji, attributes: [.font: font]).size().width }

		for line in EmojiTable.text.split(separator: "\n") {
			let words = line.split(separator: " ").map(String.init)

			XCTAssertTrue(Reaction.isValid(words[0]), words[0])
			XCTAssertEqual(width(words[0]), width("😄"), accuracy: 0.5, words[0])
			XCTAssertGreaterThan(words.count, 1)

			for name in words.dropFirst() {
				XCTAssertEqual(EmojiNames.range(in: ":\(name)" as NSString, before: name.utf16.count + 1), NSRange(location: 0, length: name.utf16.count + 1), name)
			}
		}
	}

	func testSuggestions() {
		func names(_ text: String) -> [String] { EmojiNames.all.suggestions(for: text, count: 6).map(\.name) }

		XCTAssertEqual(names("smile").prefix(2), ["smile", "smiley"])
		XCTAssertEqual(names("SM").count, 6)
		XCTAssertEqual(names("+1"), ["+1"])
		// The other name of an emoji doesn't take a place of its own.
		XCTAssertEqual(names("thumbs"), ["thumbsup", "thumbsdown"])
		// Another word of the name can begin with it.
		XCTAssertTrue(names("hole").contains("rabbit") == false && names("bird").contains("black_bird"))
		XCTAssertEqual(names("xyz"), [])
	}

	func testBeginningOfNames() {
		func name(_ text: String) -> String? {
			EmojiNames.range(in: text as NSString, before: (text as NSString).length).map { (text as NSString).substring(with: $0) }
		}

		for text in [":smile", "a :smile", "a\n:smile", "(:smile", "[:smile", "„:smile", "“:smile", "\":smile", "（:smile", "😄:smile", "❤️:smile", "👨‍👩‍👧:smile"] {
			XCTAssertEqual(name(text), ":smile", text)
		}

		for text in ["12:30", "a:smile", "http://a.example:80", "http://a.example/:smile", "http://a.example/(:smile", "00:1a:2b", "fe80::1", "::ffff", "[::1", "1:2", "x::smile", ":smi le", "1:smile", "smile", ":smile."] {
			XCTAssertNil(name(text), text)
		}
	}

	// MARK: - Typing

	func testReplacement() async throws {
		for takesFormatting in [true, false] {
			let field = try await makeField(takesFormatting: takesFormatting)

			for (typed, text) in [("Hi :smile: you", "Hi 😄 you"), (":+1::heart:(:Wave:)", "👍❤️(👋)"), (":nothing: :smile :", ":nothing: :smile :"), ("12:30:45", "12:30:45"),
				("00:ab:cd fe80::ab:1 ::ab: 1:100:3", "00:ab:cd fe80::ab:1 ::ab: 1:100:3"), ("http://a.example:80/:smile:", "http://a.example:80/:smile:"),
				(":) :D ;) :-) :P", ":) :D ;) :-) :P"), ("a:smile:", "a:smile:"), ("::smile:", "::smile:")] {
				try field.type(typed)
				XCTAssertEqual(field.view.string, text)
				XCTAssertEqual(field.chat.draft.string, text)
				field.clear()
			}

			XCTAssertNil(field.list)

			// In the middle of a text.
			field.view.insertText("one  two", replacementRange: field.view.selectedRange())
			field.view.setSelectedRange(NSRange(location: 4, length: 0))
			try field.type(":smile:!")
			XCTAssertEqual(field.view.string, "one 😄! two")
			field.clear()

			// What is pasted stays, also if it is only the last character.
			let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))

			defer { pasteboard.releaseGlobally() }

			for text in [":smile:", ":smile", ":"] {
				pasteboard.clearContents()
				pasteboard.setString(text, forType: .string)
				XCTAssertTrue(field.view.readSelection(from: pasteboard))
			}

			XCTAssertEqual(field.view.string, ":smile::smile:")
			XCTAssertNil(field.list)
			field.clear()

			// The setting counts at once.
			field.settings.replacesEmojiNames = false
			try await Task.sleep(for: .milliseconds(100))
			try field.type(":smile:")
			XCTAssertEqual(field.view.string, ":smile:")
			XCTAssertNil(field.list)
			field.settings.replacesEmojiNames = true
			field.window.close()
		}

		XCTAssertTrue(Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))).replacesEmojiNames)
	}

	/// Undo brings the name back as it was typed, and it stays then.
	func testUndo() async throws {
		let field = try await makeField(), undoManager = try XCTUnwrap(field.view.undoManager)

		func pause() async throws { try await Task.sleep(for: .milliseconds(50)) }

		try field.type("Hi :smile:")
		XCTAssertEqual(field.view.string, "Hi 😄")
		try await pause()
		undoManager.undo()
		XCTAssertEqual(field.content, "Hi :smile:|")
		XCTAssertNil(field.list)
		try field.type(" you")
		XCTAssertEqual(field.content, "Hi :smile: you|")
		field.clear()
		try await pause()

		// The last colon is a step of its own if something else was typed before it.
		try field.type("Hi :smile")
		field.view.setSelectedRange(NSRange(location: 0, length: 0))
		try field.type("O")
		try await pause()
		field.view.setSelectedRange(NSRange(location: 10, length: 0))
		try field.type(":")
		XCTAssertEqual(field.view.string, "OHi 😄")
		try await pause()

		for _ in 0..<2 {
			undoManager.undo()
			XCTAssertEqual(field.view.string, "OHi :smile:")
			XCTAssertEqual(field.view.selectedRange(), NSRange(location: 11, length: 0))
			try await pause()
			undoManager.redo()
			XCTAssertEqual(field.view.string, "OHi 😄")
			XCTAssertEqual(field.view.selectedRange(), NSRange(location: 6, length: 0))
			try await pause()
		}

		for text in ["OHi :smile:", "OHi :smile", "Hi :smile"] {
			undoManager.undo()
			XCTAssertEqual(field.view.string, text)
			try await pause()
		}
	}

	func testFormatting() async throws {
		let field = try await makeField(), formatter = try XCTUnwrap(field.focus.formatter)

		formatter.toggle(.bold)
		try field.type("a :smile:b")
		formatter.toggle(.bold)
		try field.type(" :wave:")
		XCTAssertEqual(field.content, "a 😄b 👋|bold:0,7")
		field.clear()

		// Neither in code nor in links.
		formatter.removeFormatting()
		formatter.toggle(.code)
		try field.type(":smile:")
		XCTAssertEqual(field.view.string, ":smile:")
		field.clear()
		formatter.removeFormatting()
		formatter.toggle(.fixedWidth)
		try field.type("x :smile:")
		XCTAssertEqual(field.view.string, "x :smile:")
		field.clear()
		formatter.removeFormatting()
		try field.type("a :sm b")
		field.view.setSelectedRange(NSRange(location: 0, length: 7))
		formatter.setLink(LinkAddress("http://a.example/"))
		field.view.setSelectedRange(NSRange(location: 5, length: 0))
		try field.type("ile:")
		XCTAssertEqual(field.view.string, "a :smile: b")
		XCTAssertNil(field.list)
	}

	/// An input method shows what it has not finished, and that has to stay.
	func testInputMethod() async throws {
		let field = try await makeField()

		func mark(_ text: String) {
			field.view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
		}

		try field.type(":smi")
		XCTAssertNotNil(field.list)
		mark("に")
		XCTAssertTrue(field.view.hasMarkedText())
		XCTAssertNil(field.list)
		field.view.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
		XCTAssertEqual(field.view.string, ":smi日")
		field.clear()

		mark(":smile:")
		XCTAssertEqual(field.view.string, ":smile:")
		field.view.unmarkText()
		XCTAssertEqual(field.view.string, ":smile:")
	}

	/// What counts is what is sent, and there has to be room for the name while it is typed.
	func testLimit() async throws {
		let field = try await makeField(characterLimit: 10)

		try field.type("abc:smile: ")
		field.clear()
		try field.type("ab :smile:12345678")
		XCTAssertEqual(field.view.string, "ab 😄123456")
		field.clear()
		field.view.insertText("abc :smile", replacementRange: field.view.selectedRange())
		try field.type(":")
		XCTAssertEqual(field.view.string, "abc :smile")
		field.view.setSelectedRange(NSRange(location: 0, length: 0))
		field.view.insertText(":", replacementRange: NSRange(location: 0, length: 1))
		XCTAssertEqual(field.view.string, ":bc :smile")

		// A paste that is cut to a colon is not typed.
		field.clear()
		field.view.insertText("ab :smile", replacementRange: field.view.selectedRange())

		let pasteboard = NSPasteboard(name: NSPasteboard.Name("WiredMacTest-\(UUID().uuidString)"))

		defer { pasteboard.releaseGlobally() }

		pasteboard.clearContents()
		pasteboard.setString(":x", forType: .string)
		XCTAssertTrue(field.view.readSelection(from: pasteboard))
		XCTAssertEqual(field.view.string, "ab :smile:")
	}

	// MARK: - Suggestions

	func testKeysOfSuggestions() async throws {
		showAllToAccessibility()

		let field = try await makeField()

		try field.type("Hi :s")
		XCTAssertNil(field.list)
		try field.type("m")
		XCTAssertNotNil(field.list)
		XCTAssertFalse(field.list?.isKeyWindow == true || field.list?.canBecomeKey == true)
		try field.type("ile")
		try await wait { field.suggestions.prefix(2) == ["😄 smile", "😃 smiley"] }

		// The arrows go around, and Return takes one instead of sending the text.
		try field.press(Self.down, 125)
		try field.press(Self.down, 125)
		try field.press(Self.up, 126)
		try field.press("\r", 36)
		XCTAssertEqual(field.view.string, "Hi 😃")
		XCTAssertNil(field.list)
		XCTAssertEqual(field.keys.sent, [])
		XCTAssertEqual(field.keys.upCount, 0)
		try field.press("\r", 36)
		XCTAssertEqual(field.keys.sent, ["Hi 😃"])
		XCTAssertEqual(field.view.string, "")

		try field.type(":rabbit2")
		try field.press("\t", 48)
		XCTAssertEqual(field.view.string, "🐇")
		XCTAssertEqual(field.keys.completedCount, 0)
		XCTAssertTrue(field.window.firstResponder === field.view)
		field.clear()

		// Escape only closes the list, which stays closed for this name.
		try field.type(":smi")
		try field.press(Self.escape, 53)
		XCTAssertNil(field.list)
		XCTAssertEqual(field.view.string, ":smi")
		try field.type("l")
		XCTAssertNil(field.list)
		try field.press("\r", 36)
		XCTAssertEqual(field.keys.sent.last, ":smil")
		try field.type(":smi")
		XCTAssertNotNil(field.list)

		// It follows the text and closes when it doesn't fit any more.
		try field.press("\u{7F}", 51)
		XCTAssertNotNil(field.list)
		try field.press("\u{7F}", 51)
		XCTAssertNil(field.list)
		try field.type("mi")
		XCTAssertNotNil(field.list)
		try field.type("xx")
		XCTAssertNil(field.list)
		field.clear()

		let actions: [() -> Void] = [
			{ field.view.setSelectedRange(NSRange(location: 1, length: 0)) },
			{ field.view.selectAll(nil) },
			{ field.window.makeFirstResponder(nil) },
			{ NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: field.window) },
			{ field.chat.draft = "other"; field.view.doCommand(by: #selector(NSResponder.moveRight)) },
		]

		for close in actions {
			field.window.makeFirstResponder(field.view)
			try field.type(":smi")
			XCTAssertNotNil(field.list)
			try await Task.sleep(for: .milliseconds(50))
			close()
			XCTAssertNil(field.list)
			field.clear()
			try await Task.sleep(for: .milliseconds(50))
		}
	}

	/// The list stays within the sides of the window, and a click takes an emoji. The images are for people.
	func testListOfSuggestions() async throws {
		showAllToAccessibility()

		let field = try await makeField(width: 420)
		let folder = ProcessInfo.processInfo.environment["WIRED_MAC_IMAGES"].map { URL(filePath: $0) }

		for (name, text) in [("start", ":hea"), ("edge", "This goes to the end of the line and then :hea"),
			("wrapped", "This goes to the end of the line and then to the next :hea")] {
			for appearance in [NSAppearance.Name.aqua, .darkAqua] {
				field.window.appearance = NSAppearance(named: appearance)
				try field.type(text)
				try await wait { field.suggestions.count == 6 }

				// The field can have become higher.
				try await Task.sleep(for: .milliseconds(100))

				let list = try XCTUnwrap(field.list), frame = field.window.frame
				let line = field.view.firstRect(forCharacterRange: (field.view.string as NSString).range(of: ":hea"), actualRange: nil)

				XCTAssertGreaterThanOrEqual(list.frame.minX, frame.minX)
				XCTAssertLessThanOrEqual(list.frame.maxX, frame.maxX)
				XCTAssertGreaterThanOrEqual(list.frame.minY, line.maxY)
				XCTAssertLessThan(list.frame.minY, line.maxY + 10)
				XCTAssertEqual(list.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearance)

				if let folder {
					try await image(of: field.window, with: list).write(to: folder.appending(path: "emoji-\(name)-\(appearance == .aqua ? "light" : "dark").png"))
				}

				field.clear()
				XCTAssertNil(field.list)
			}
		}

		try field.type(":hea")

		let content = try XCTUnwrap(field.list?.contentView)

		XCTAssertTrue(content.acceptsFirstMouse(for: nil))
		try await wait { field.suggestions.first == "❤️ heart" }
	}

	private func image(of window: NSWindow, with list: NSWindow) async throws -> Data {
		try await Task.sleep(for: .milliseconds(100))

		let image = NSImage(size: window.frame.size)

		image.lockFocus()

		for part in [window, list] {
			let view = try XCTUnwrap(part === window ? part.contentView?.superview : part.contentView)
			let content = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			view.cacheDisplay(in: view.bounds, to: content)
			content.draw(in: part.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
		}

		image.unlockFocus()

		return try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]))
	}

	/// In a sheet, the keys for the list don't reach the buttons.
	func testSheets() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 && model.sessions.first?.privileges.setTopic == true }

		let session = model.sessions[0]
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		func open(_ sheet: AppModel.Sheet) async throws -> (NSWindow, NSTextView) {
			model.sheet = sheet
			try await wait { (window.attachedSheet?.firstResponder as? NSTextView)?.isEditable == true }

			return (try XCTUnwrap(window.attachedSheet), try XCTUnwrap(window.attachedSheet?.firstResponder as? NSTextView))
		}

		func press(_ characters: String, _ keyCode: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = [], in sheet: NSWindow) throws {
			let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: sheet.windowNumber,
				context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))

			if modifiers.isEmpty || !sheet.performKeyEquivalent(with: event) {
				sheet.sendEvent(event)
			}
		}

		for (sheet, send) in [(AppModel.Sheet.topic(session, session.publicChat), NSEvent.ModifierFlags()), (.newsPost(session), .command)] {
			let (sheetWindow, field) = try await open(sheet)

			field.selectAll(nil)
			try ":smile: :wav".forEach { try press(String($0), in: sheetWindow) }
			XCTAssertEqual(sheetWindow.childWindows?.count, 1)
			try press(Self.escape, 53, in: sheetWindow)
			XCTAssertEqual(sheetWindow.childWindows?.count ?? 0, 0)
			XCTAssertEqual(field.string, "😄 :wav")
			try "e:".forEach { try press(String($0), in: sheetWindow) }
			try " :hea".forEach { try press(String($0), in: sheetWindow) }
			try press("\r", 36, in: sheetWindow)
			XCTAssertEqual(field.string, "😄 👋 ❤️")
			XCTAssertNotNil(model.sheet)
			// The button gets to know the text with the next frame.
			try await Task.sleep(for: .milliseconds(100))
			try press("\r", 36, send, in: sheetWindow)
			try await wait { model.sheet == nil && window.attachedSheet == nil }
		}

		let (topicWindow, topicField) = try await open(.topic(session, session.publicChat))

		topicField.insertText("other", replacementRange: topicField.selectedRange())
		try press(Self.escape, 53, in: topicWindow)
		try await wait { model.sheet == nil && window.attachedSheet == nil }

		// Escape closes the sheet, and the text stays for the next time.
		for text in ["", "later"] {
			let (sheetWindow, field) = try await open(.newsPost(session))

			field.insertText(text, replacementRange: field.selectedRange())
			try press(Self.escape, 53, in: sheetWindow)
			try await wait { model.sheet == nil && window.attachedSheet == nil }
			XCTAssertEqual(session.news.draft, text)
		}

		try await wait { session.publicChat.topic?.text.string == "😄 👋 ❤️" && session.news.items.first?.post.text == "😄 👋 ❤️" }
		model.close(session)
	}
}
