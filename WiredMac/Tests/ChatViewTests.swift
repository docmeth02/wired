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

	/// Moves the pointer in small steps. The buttons say in their names which entry they belong to.
	@MainActor
	private final class PointerWalk {
		let textView: NSTextView
		private let window: NSWindow
		private(set) var place = NSPoint.zero

		init(_ textView: NSTextView, _ window: NSWindow) {
			(self.textView, self.window) = (textView, window)
			// The system does this when the window is shown.
			textView.updateTrackingAreas()
		}

		var buttons: [NSButton] {
			func find(in view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? find(in: $0) } }

			return find(in: textView)
		}

		var names: [String] { buttons.compactMap { $0.toolTip } }

		func frame(of button: NSButton) -> NSRect { textView.convert(button.bounds, from: button) }

		private func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
			try XCTUnwrap(NSEvent.mouseEvent(with: type, location: textView.convert(point, to: nil), modifierFlags: [], timestamp: 0,
				windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
		}

		func menu(at point: NSPoint) throws -> [String] {
			textView.menu(for: try event(.rightMouseDown, at: point))?.items.map(\.title) ?? []
		}

		func jump(to point: NSPoint) throws {
			place = point

			let event = try event(.mouseMoved, at: point)

			textView.trackingAreas.forEach { ($0.owner as? NSResponder)?.mouseMoved(with: event) }
		}

		/// Returns where the buttons became others on the way.
		func walk(to point: NSPoint) throws -> [String] {
			let start = place, names = names, steps = max(1, Int((hypot(point.x - start.x, point.y - start.y) / 3).rounded(.up)))
			var changes: [String] = []

			for step in 1...steps {
				let share = Double(step) / Double(steps)

				try jump(to: NSPoint(x: start.x + (point.x - start.x) * share, y: start.y + (point.y - start.y) * share))

				if self.names != names, changes.isEmpty {
					changes.append("\(names) became \(self.names) at \(place)")
				}
			}

			return changes
		}
	}

	/// The text can move while the pointer stays where it is.
	func testButtonsInMovingText() throws {
		func item(_ id: Int) -> Transcript.Item {
			Transcript.Item(content: .said(FormattedText("Entry \(id).\nMore\nof \(id)."), by: "Mira"), person: Person(nick: "Mira", login: "mira", isMember: true),
				date: Date(timeIntervalSince1970: 1_800_000_000 + Double(id)), number: EntryID(id))
		}

		var transcript = Transcript()
		let controller = TranscriptController(), textView = controller.textView

		transcript.insert((101...140).map(item))

		func makeView() -> TranscriptView {
			TranscriptView(transcript: transcript, look: ChatLook(), actions: { id in
				[TranscriptAction(title: "\(transcript.entries.first { $0.id == id }?.number ?? 0)", symbol: "face.smiling") {}]
			}, controller: controller)
		}

		let hostingView = NSHostingView(rootView: makeView()), window = openWindow(hostingView, width: 900, height: 400)

		hostingView.layoutSubtreeIfNeeded()

		let walk = PointerWalk(textView, window), manager = try XCTUnwrap(textView.layoutManager), container = try XCTUnwrap(textView.textContainer)
		var seen = Set<String>()

		/// The pointer is 300 points below the upper edge of the text that can be seen.
		func check(_ name: String, line: UInt = #line) throws {
			let y = textView.visibleRect.minY + 300 - textView.textContainerOrigin.y

			for entry in transcript.entries {
				let number = "\(entry.number ?? 0)", range = (textView.string as NSString).range(of: "Entry \(number).\nMore\nof \(number).")
				let area = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)

				if area.minY + 1 < y, y < area.maxY - 1 {
					XCTAssertEqual(walk.names, [number], name, line: line)
					seen.insert(number)
				}
			}
		}

		XCTAssertTrue(controller.isAtEnd)
		try walk.jump(to: NSPoint(x: 100, y: textView.visibleRect.minY + 300))
		try check("at first")

		// New entries below, while the end stays in view.
		for id in 141...150 {
			transcript.append(item(id))
			hostingView.rootView = makeView()
			hostingView.layoutSubtreeIfNeeded()
			try check("after entry \(id)")
		}

		for step in 1...100 {
			textView.scroll(NSPoint(x: 0, y: textView.visibleRect.minY - 11))
			try check("after \(step) steps")
		}

		// Older ones above, while the text stays.
		transcript.insert((1...20).map(item))
		hostingView.rootView = makeView()
		hostingView.layoutSubtreeIfNeeded()
		try check("after older entries")
		XCTAssertGreaterThan(seen.count, 10)

		// Between two entries, on the way to the buttons, only another place of the text matters.
		let entry = (textView.string as NSString).range(of: "Entry 129.\nMore\nof 129.")
		let place = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: entry, actualCharacterRange: nil), in: container)
		let end = place.maxY + textView.textContainerOrigin.y

		textView.scroll(NSPoint(x: 0, y: end - 200))
		try walk.jump(to: NSPoint(x: 100, y: end + 40))
		XCTAssertEqual(walk.names, ["130"])
		try walk.jump(to: NSPoint(x: 100, y: end + 5))
		XCTAssertEqual(walk.names, ["130"])
		transcript.append(item(151))
		hostingView.rootView = makeView()
		hostingView.layoutSubtreeIfNeeded()
		XCTAssertTrue(textView.string.contains("Entry 151."))
		XCTAssertEqual(walk.names, ["130"])
		textView.scroll(NSPoint(x: 0, y: textView.visibleRect.minY - 11))
		XCTAssertEqual(walk.names, ["129"])

		// The text is kept while something else is shown.
		window.contentView = NSView()
		XCTAssertNil(textView.window)
		XCTAssertEqual(walk.names, [])
		window.contentView = hostingView
		hostingView.layoutSubtreeIfNeeded()
		textView.scroll(NSPoint(x: 0, y: textView.visibleRect.minY - 11))
		XCTAssertEqual(walk.names, [])
	}

	/// The buttons can be reached from everything that an entry has.
	func testWayToButtons() throws {
		func picture(_ id: Int) -> WiredMacKit.Picture {
			WiredMacKit.Picture(id: EntryID(id), kind: .gif, size: 1, name: "Buoy.gif", dimensions: PictureDimensions(width: 350, height: 350))
		}

		func item(_ id: Int, _ text: String = "", by nick: String = "Mira", pictures: Int = 0, _ change: (inout Transcript.Item) -> Void = { _ in }) -> Transcript.Item {
			var item = Transcript.Item(content: .said(FormattedText(text), by: nick), person: Person(nick: nick, login: nick, isMember: true),
				date: Date(timeIntervalSince1970: 1_800_000_000 + Double(id)), number: EntryID(id))

			item.pictures = (0..<pictures).map { picture(id * 10 + $0) }
			change(&item)

			return item
		}

		let items = [
			item(1, "Text above"), item(2, pictures: 1), item(3, pictures: 1), item(4, "Text beside", pictures: 1), item(5, pictures: 2),
			item(6, "With a quotation", pictures: 1) { $0.answeredNumber = 1 },
			item(7, pictures: 1) { $0.reactions = [Reaction(emoji: "👍", count: 2, isOwn: true)] },
			item(8, "Text below"), item(9, "By somebody else", by: "Noor"), item(10, by: "Noor", pictures: 1), item(11, by: "Mira", pictures: 1),
		]

		for (isCompact, count) in [(false, items.count), (true, items.count), (false, 2)] {
			var transcript = Transcript(), look = ChatLook()
			let controller = TranscriptController()

			look.appearance.isCompact = isCompact
			transcript.insert(Array(items.prefix(count)))

			let pictures = TranscriptPictures(view: { _, _, _ in AnyView(Color.red) }, dimensions: { picture, _ in picture.dimensions }, actions: { _, _ in [] }, state: { _, _ in "" })
			let view = TranscriptView(transcript: transcript, look: look, actions: { id in
				["Reply", "React"].map { TranscriptAction(title: "\($0) \(transcript.entries.first { $0.id == id }?.number ?? 0)", symbol: "face.smiling") {} }
			}, pictures: pictures, controller: controller)
			let hostingView = NSHostingView(rootView: view), window = openWindow(hostingView, width: 900, height: 5000)

			hostingView.layoutSubtreeIfNeeded()

			let textView = controller.textView, manager = try XCTUnwrap(textView.layoutManager), container = try XCTUnwrap(textView.textContainer)
			let storage = try XCTUnwrap(textView.textStorage), origin = textView.textContainerOrigin, walk = PointerWalk(textView, window)
			// What each entry shows, from its text to its pictures.
			var parts: [EntryID: [NSRect]] = [:], characters = 0

			func add(_ range: NSRange, to id: EntryID) {
				parts[id, default: []].append(manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
					.offsetBy(dx: origin.x, dy: origin.y))
			}

			storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
				guard value != nil else { return }

				for index in range.location..<NSMaxRange(range) {
					let all = items.prefix(count).flatMap { item in item.pictures.map { _ in item.number ?? 0 } }

					add(NSRange(location: index, length: 1), to: all[characters])
					characters += 1
				}
			}

			XCTAssertEqual(characters, items.prefix(count).reduce(0) { $0 + $1.pictures.count })

			for item in items.prefix(count) {
				for text in [item.content.text.string, item.reactions.isEmpty ? "" : "👍"] where !text.isEmpty {
					add((textView.string as NSString).range(of: text), to: item.number ?? 0)
				}
			}

			for (id, areas) in parts.sorted(by: { $0.key < $1.key }) {
				let names = ["Reply \(id)", "React \(id)"], title = "\(id) of \(count)\(isCompact ? ", compact" : "")"

				for area in areas {
					for start in [0.1, 0.5, 0.9].map({ NSPoint(x: area.midX, y: area.minY + area.height * $0) }) {
						try walk.jump(to: NSPoint(x: -100, y: -100))
						XCTAssertEqual(walk.names, [], title)
						try walk.jump(to: start)
						XCTAssertEqual(walk.names, names, "\(title) at \(start)")

						for index in 0..<walk.buttons.count {
							let button = walk.frame(of: walk.buttons[index])

							// To the middle and to the part above the entry, straight or first to the right.
							for target in [NSPoint(x: button.midX, y: button.midY), NSPoint(x: button.midX, y: button.minY + 2)] {
								try walk.jump(to: start)
								XCTAssertEqual(try walk.walk(to: target), [], "\(title), straight from \(start)")
								XCTAssertEqual(try walk.walk(to: start), [], "\(title), back to \(start)")
								XCTAssertEqual(try walk.walk(to: NSPoint(x: target.x, y: start.y)), [], "\(title), right from \(start)")
								XCTAssertEqual(try walk.walk(to: target), [], "\(title), up from \(start)")
							}
						}

						// The whole line counts.
						try walk.jump(to: start)
						XCTAssertEqual(try walk.walk(to: NSPoint(x: textView.bounds.maxX - 1, y: start.y)), [], "\(title), to the edge")
						XCTAssertEqual(try walk.walk(to: NSPoint(x: 1, y: start.y)), [], "\(title), to the other edge")

						for x in [area.midX, textView.bounds.maxX - 1] {
							XCTAssertEqual(try walk.menu(at: NSPoint(x: x, y: start.y)).prefix(2), names[...], "\(title), menu at \(x)")
						}
					}
				}
			}

			// Another entry gets them when the pointer is clearly there.
			for (id, next) in [(EntryID(1), EntryID(2)), (2, 3), (4, 5), (8, 9)] where next <= count {
				let upper = try XCTUnwrap(parts[id]?.last), lower = try XCTUnwrap(parts[next]?.first)

				try walk.jump(to: NSPoint(x: upper.midX, y: upper.midY))
				_ = try walk.walk(to: NSPoint(x: lower.midX, y: lower.midY))
				XCTAssertEqual(walk.names, ["Reply \(next)", "React \(next)"])
				_ = try walk.walk(to: NSPoint(x: upper.midX, y: upper.midY))
				XCTAssertEqual(walk.names, ["Reply \(id)", "React \(id)"])
			}
		}
	}

	/// The buttons are close to a picture, but don't cover anything, and have one place beside text.
	func testPlaceOfButtons() throws {
		let hebrew = "\u{5E9}\u{5DC}\u{5D5}\u{5DD}", mira = Person(nick: "Mira", login: "mira", isMember: true)

		func long(_ id: Int) -> String { "\(id) " + String(repeating: "All the ships of the harbor. ", count: 40) }

		func item(_ id: Int, _ text: String = "", pictures: [(width: Int, height: Int)] = [], answering answered: EntryID? = nil, reactions: [Reaction] = []) -> Transcript.Item {
			var item = Transcript.Item(content: .said(FormattedText(text), by: "Mira"), person: mira,
				date: Date(timeIntervalSince1970: 1_800_000_000 + Double(id)), number: EntryID(id))

			item.pictures = pictures.enumerated().map { index, size in
				WiredMacKit.Picture(id: EntryID(id * 10 + index), kind: .gif, size: 1, name: "Picture.gif", dimensions: PictureDimensions(width: size.width, height: size.height))
			}
			(item.answeredNumber, item.reactions) = (answered, reactions)

			return item
		}

		let small = (width: 200, height: 120), reaction = Reaction(emoji: "👍", count: 2, isOwn: true)
		let items = [
			item(1, "Above"), item(2, pictures: [small]), item(3, "Another one"), item(4, "Wider than the picture, as this is a long line", pictures: [small]),
			item(5, long(5), pictures: [small]), item(6, pictures: [small], answering: 1), item(7, pictures: [small], reactions: [reaction]),
			item(8, pictures: [small, small]), item(9, pictures: [(1600, 400)]), item(10, pictures: [small]), item(11, long(11)), item(12, pictures: [small]),
			item(13, hebrew, pictures: [small]), item(14, pictures: [small], answering: 5), item(15, pictures: [small, (120, 120)]), item(16, long(16)), item(17, "Below"),
		]
		var transcript = Transcript()

		transcript.insert(items)

		for (isCompact, width) in [(false, 900.0), (true, 900), (false, 330), (true, 330)] {
			var look = ChatLook()
			let controller = TranscriptController(), textView = controller.textView
			let pictures = TranscriptPictures(view: { _, _, _ in AnyView(Color.red) }, dimensions: { picture, _ in picture.dimensions }, actions: { _, _ in [] }, state: { _, _ in "" })

			look.appearance.isCompact = isCompact

			let hostingView = NSHostingView(rootView: TranscriptView(transcript: transcript, look: look, actions: { id in
				["Reply", "React"].map { TranscriptAction(title: "\($0) \(transcript.entries.first { $0.id == id }?.number ?? 0)", symbol: "face.smiling") {} }
			}, pictures: pictures, controller: controller))
			let window = openWindow(hostingView, width: width, height: 6000)

			hostingView.layoutSubtreeIfNeeded()

			let walk = PointerWalk(textView, window), manager = try XCTUnwrap(textView.layoutManager), container = try XCTUnwrap(textView.textContainer)
			let string = textView.string as NSString, usualEnd = min(textView.bounds.maxX, textView.textContainerOrigin.x + 760) - 12
			// Everything that can be seen, character by character.
			let areas = (0..<string.length).compactMap { index -> (character: Int, area: NSRect)? in
				guard let scalar = Unicode.Scalar(string.character(at: index)), !CharacterSet.whitespacesAndNewlines.contains(scalar) else { return nil }

				let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)

				return (index, manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y))
			}
			let places = areas.filter { string.character(at: $0.character) == 0xFFFC }.map(\.area)
			var firstPicture = 0, size: NSSize?

			XCTAssertEqual(places.count, items.reduce(0) { $0 + $1.pictures.count })

			for item in items {
				let id = item.number ?? 0, title = "\(id) with \(width)\(isCompact ? ", compact" : "")", own = places[firstPicture..<firstPicture + item.pictures.count]
				let text = item.content.text.string

				firstPicture += item.pictures.count

				let place = own.first ?? {
					let start = string.range(of: text).location

					return areas.first { $0.character == start }?.area ?? .zero
				}()

				try walk.jump(to: NSPoint(x: -100, y: -100))
				try walk.jump(to: NSPoint(x: place.midX, y: place.midY))
				XCTAssertEqual(walk.names, ["Reply \(id)", "React \(id)"], title)

				let frame = try XCTUnwrap(walk.buttons.first?.superview?.superview.map { textView.convert($0.bounds, from: $0) }, title)

				// Also when they are shown for the first time.
				XCTAssertEqual(frame.size, size ?? frame.size, title)
				XCTAssertGreaterThan(frame.width, 2 * 26, title)
				size = frame.size
				XCTAssertLessThanOrEqual(frame.maxX, usualEnd + 0.5, title)

				if item.pictures.isEmpty {
					XCTAssertEqual(frame.maxX, usualEnd, accuracy: 0.5, title)
					continue
				}

				let start = text.isEmpty ? NSNotFound : string.range(of: text).location
				let textEnd = areas.filter { start <= $0.character && $0.character < start + (text as NSString).length }.map(\.area.maxX).max() ?? 0
				let end = max(own.map(\.maxX).max() ?? 0, textEnd)

				if width == 900, [2, 4, 6, 7, 8, 13, 15].contains(id) {
					XCTAssertEqual(frame.minX, end + 8, accuracy: 4, title)
				} else if width == 900, [5, 14].contains(id) || end + 8 + frame.width > usualEnd {
					XCTAssertEqual(frame.maxX, usualEnd, accuracy: 0.5, title)
				}

				if frame.maxX < usualEnd - 0.5 {
					XCTAssertEqual(areas.filter { $0.area.insetBy(dx: 0, dy: 2).intersects(frame) }.map(\.area), [], "\(title), \(frame)")
				}
			}
		}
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
	/// The arrows in the empty field edit what the user has said last, and those with the Option key bring back what was sent.
	func testArrows() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, server) = try await connect(model)
		let mira = try await logIn("Mira", to: server)
		let chat = session.publicChat
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true && session.takesLinesInChat && chat.people.count == 2 }

		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		func up(_ modifiers: NSEvent.ModifierFlags = []) throws { try press("\u{F700}", 126, modifiers.union([.function, .numericPad]), in: window) }
		func down(_ modifiers: NSEvent.ModifierFlags = []) throws { try press("\u{F701}", 125, modifiers.union([.function, .numericPad]), in: window) }

		func check(_ text: String, isEditing: Bool, line: UInt = #line) {
			XCTAssertEqual(field.string, text, line: line)
			XCTAssertEqual(chat.draft.string, text, line: line)
			XCTAssertEqual(chat.editing != nil, isEditing, line: line)
		}

		func count(_ text: String) -> Int { chat.transcript.entries.count { $0.plainText == text } }

		// Nothing is there yet.
		try up()
		check("", isEditing: false)

		for text in ["first", "/me waves", "two\nlines"] {
			session.submit(FormattedText(text), in: chat)
		}

		try await wait { chat.transcript.entries.last?.plainText == "Alex: two\nlines" }
		mira.submit("of others", in: mira.publicChat)
		try await wait { chat.transcript.entries.last?.plainText == "Mira: of others" }

		// The last own line has two lines, through which the cursor moves first.
		try up()
		check("two\nlines", isEditing: true)
		try up()
		check("two\nlines", isEditing: true)
		try up()
		check("waves", isEditing: true)
		try up()
		check("first", isEditing: true)
		try up()
		check("first", isEditing: true)
		try down()
		check("waves", isEditing: true)
		try down()
		check("two\nlines", isEditing: true)
		try down()
		check("", isEditing: false)

		// Without a change, nothing is sent.
		try up()
		try press("\r", 36, in: window)
		check("", isEditing: false)

		// A changed text stays where it is, and comes back after Escape with the Option key.
		try up()
		field.insertText("!", replacementRange: field.selectedRange())
		try up()
		try up()
		try down()
		try down()
		check("two\nlines!", isEditing: true)
		try press("\u{1B}", 53, in: window)
		check("", isEditing: false)
		XCTAssertEqual(count("Alex: two\nlines"), 1)
		try up(.option)
		check("two\nlines!", isEditing: false)
		try up(.option)
		check("two\nlines", isEditing: false)
		try up(.option)
		check("/me waves", isEditing: false)
		try down(.option)
		try down(.option)
		try down(.option)
		check("", isEditing: false)

		// An old text that was changed stays as well.
		try up(.option)
		field.insertText("?", replacementRange: field.selectedRange())
		try up(.option)
		try down(.option)
		try down()
		check("two\nlines!?", isEditing: false)
		try press("\u{1B}", 53, in: window)
		check("", isEditing: false)
		try up(.option)
		check("two\nlines!?", isEditing: false)
		try down(.option)

		// What was typed stays, and so do pictures.
		field.insertText("one two", replacementRange: field.selectedRange())
		try up(.option)
		check("one two", isEditing: false)
		XCTAssertEqual(field.selectedRange().location, 0)
		try down(.option)
		XCTAssertEqual(field.selectedRange().location, 7)
		try up()
		check("two\nlines!?", isEditing: false)
		try down()
		check("one two", isEditing: false)
		try press("\u{1B}", 53, in: window)
		check("", isEditing: false)
		chat.pictures.add([.data(try TestPicture.photo(.png), name: "Harbor.png")], maximumCount: 1, maximumBytes: 1_000_000)
		try await wait { chat.pictures.items.count == 1 }
		try up()
		check("two\nlines", isEditing: true)
		field.insertText("!", replacementRange: field.selectedRange())
		try press("\r", 36, in: window)
		try await wait { chat.editing == nil && field.string.isEmpty && count("Alex: two\nlines! (edited)") == 1 }
		check("", isEditing: false)
		XCTAssertEqual(chat.pictures.items.count, 1)
		chat.pictures.removeAll()

		// Without the last line, it is the one before.
		session.delete(try XCTUnwrap(session.lastEditableLine(in: chat)))
		try await wait { count("Alex: two\nlines! (edited)") == 0 }
		try up()
		check("waves", isEditing: true)
		try press("\u{1B}", 53, in: window)
		mira.close()

		// Nothing can be edited in a private chat or on an old server, where the text comes back.
		session.startPrivateChat(with: session.publicChat.people[0])
		try await wait { session.privateChats.first?.isLoading == false && window.firstResponder !== field && (window.firstResponder as? NSTextView)?.isEditable == true }

		let privateChat = session.privateChats[0]

		session.submit("Hello", in: privateChat)
		try await wait { privateChat.transcript.entries.contains { $0.plainText == "Alex: Hello" } }
		try up()
		XCTAssertEqual(privateChat.draft, "Hello")
		XCTAssertNil(privateChat.editing)
		model.close(session)

		let (old, _) = try await connect(model, version: .plain)

		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }
		old.submit("Hello", in: old.publicChat)
		try await wait { old.publicChat.transcript.entries.last?.plainText == "Alex: Hello" }
		try up()
		XCTAssertEqual(old.publicChat.draft, "Hello")
		XCTAssertNil(old.publicChat.editing)
		try down()
		try up(.option)
		XCTAssertEqual(old.publicChat.draft, "Hello")
		model.close(old)
	}

	/// When the time for editing is over, the arrow says so instead of bringing back a text that would be sent again.
	func testArrowForOldLine() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, _) = try await connect(model)
		let chat = session.publicChat
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)
		var spoken: [String] = []

		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		func up(_ modifiers: NSEvent.ModifierFlags = []) throws { try press("\u{F700}", 126, modifiers.union([.function, .numericPad]), in: window) }

		chat.announcer = Announcer(pause: {}, speak: { spoken.append($0) })
		session.submit("first", in: chat)
		session.submit("second", in: chat)
		try await wait { chat.transcript.entries.last?.plainText == "Alex: second" }
		XCTAssertFalse(session.isLastLineTooOld(in: chat))

		// The one before it could still be edited, but isn't the last one.
		var item = try XCTUnwrap(chat.transcript.entries.last).item

		item.date -= 3600
		chat.changeStoredLine(item)
		try up()

		let note = try XCTUnwrap(chat.refusal)

		XCTAssertTrue(note.contains("Option-Up"))
		XCTAssertEqual(field.string, "")
		XCTAssertNil(chat.editing)
		try await wait { spoken == [note] }
		try press("\r", 36, in: window)
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(chat.transcript.entries.count { $0.plainText == "Alex: second" }, 1)

		// The note goes as soon as there is a text, and none comes to a text that is there.
		try up(.option)
		XCTAssertEqual(field.string, "second")
		XCTAssertNil(chat.refusal)
		try up()
		XCTAssertEqual(field.string, "first")
		XCTAssertNil(chat.refusal)
		try press("\u{1B}", 53, in: window)

		// After a start, nothing was sent that could come back.
		chat.history = InputHistory()
		try up()
		XCTAssertEqual(chat.refusal?.contains("Option-Up"), false)

		// The next line can be edited again.
		session.submit("third", in: chat)
		XCTAssertNil(chat.refusal)
		try await wait { chat.transcript.entries.last?.plainText == "Alex: third" }
		try up()
		XCTAssertEqual(field.string, "third")
		XCTAssertNotNil(chat.editing)
		model.close(session)
	}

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
