import SwiftUI
import Vision
import XCTest

@testable import WiredMacKit

/// Draws the window without showing it. If WIRED_MAC_IMAGES names a folder, the images are saved there.
final class ViewTests: ServerTestCase {
	private func makeModel(bookmarks: [String]) throws -> AppModel {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		settings.profile = Profile(nick: "Alex", status: "Keeping the lights on")
		settings.bookmarks = bookmarks.map { name in
			Bookmark(name: name, address: ServerAddress(host: "\(name.lowercased()).example.com"), login: "guest")
		}

		return AppModel(settings: settings, certificates: certificates, passwords: TestPasswords())
	}

	/// Checks that the texts can be read in the window.
	private func draw(_ model: AppModel, name: String, showing texts: String..., line: UInt = #line) async throws {
		try await draw(MainView(model: model), name: name, size: NSSize(width: 1180, height: 760), showing: texts, line: line)
		// The system draws the rows of a sidebar below a toolbar in a way that is missing in the image.
		try await draw(SidebarView(model: model), name: "\(name)-sidebar", size: NSSize(width: 220, height: 400))
	}

	private func draw(_ view: some View, name: String, size: NSSize, showing texts: [String] = [], line: UInt = #line) async throws {
		for appearance in [NSAppearance.Name.aqua, .darkAqua] {
			let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
				styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)

			window.isReleasedWhenClosed = false
			window.appearance = NSAppearance(named: appearance)

			let hostingView = NSHostingView(rootView: view)

			hostingView.sceneBridgingOptions = .all
			window.contentView = hostingView
			window.alphaValue = 0
			window.ignoresMouseEvents = true
			window.orderBack(nil)
			defer { window.close() }

			try await Task.sleep(for: .milliseconds(500))

			let view = try XCTUnwrap(window.contentView?.superview)
			let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			view.cacheDisplay(in: view.bounds, to: image)

			let background = try XCTUnwrap(image.colorAt(x: image.pixelsWide - 20, y: image.pixelsHigh - 20)?.usingColorSpace(.sRGB))

			XCTAssertEqual(background.brightnessComponent > 0.5, appearance == .aqua, "\(name) \(appearance.rawValue)")

			let shownText = texts.isEmpty ? "" : try image.readText()

			for text in texts {
				XCTAssertTrue(shownText.contains(text), "\(name): no \(text) in \(shownText)", line: line)
			}

			if let folder = ProcessInfo.processInfo.environment["WIRED_MAC_IMAGES"] {
				let file = URL(filePath: folder).appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png")

				try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
			}
		}
	}

	func testStart() async throws {
		try await draw(makeModel(bookmarks: []), name: "start-empty", showing: "Connect")
		try await draw(makeModel(bookmarks: ["Harbor", "Owls", "Attic"]), name: "start", showing: "Harbor", "Owls", "Attic")
	}

	/// All pages of a server, with what a scripted server says.
	func testSession() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: ["Owls"])

		model.form.address = server.address.hostAndPort
		model.connect()
		while let command = await server.nextCommand(), command != "HELLO" {}

		for message in [
			"200 Wired/1.4 (macOS; 27.0; arm64)|1.1|Harbor Lights|Field recordings, zines and quiet conversation|2026-12-24T13:31:00+01:00|14|149700000",
			"201 9", "202 Pong", "602 1|1|1|1|1|1|0|0|0|0|0|0|0|0|0|1|1|0|0|0|0|0|1",
			"310 1|7|0|1|0|Mira|mira|127.0.0.1|localhost|Mixing the harbor recordings|",
			"310 1|8|0|0|0|Noor|noor|127.0.0.1||Uploading photos|",
			"310 1|9|0|1|0|Alex|alex|127.0.0.1||Keeping the lights on|",
			"310 1|10|1|0|0|Tomás|tomas|127.0.0.1|localhost||",
			"310 1|11|1|0|0|Juniper|juniper|127.0.0.1||Just looking around|",
			"310 1|12|1|0|0|Okapi|okapi|127.0.0.1||Back at eight|",
			"311 1", "341 1|Mira|mira|127.0.0.1|2026-12-24T12:00:00+01:00|Listening session on Friday at 20:00",
			"300 1|7|Morning everyone. The new field recordings are in Audio/Field Recordings.",
			"300 1|10|Nice, grabbing them now",
			"300 1|11|Is the zine finished?",
			"300 1|7|Almost! The draft is in Documents, comments are welcome :-) The last pages still need somebody who reads them with care, and the table of contents is not up to date either.",
			"300 1|12|See http://www.example.com/harbor for the old issues",
			"301 1|10|puts the kettle on",
			"300 1|9|Thanks Mira, they sound wonderful!",
			"303 1|12", "302 1|12|1|0|0|Okapi|okapi|127.0.0.1||Back at eight|",
			"320 Mira|2026-12-24T10:58:00+01:00|The archive has moved to a larger disk. If you miss something, please send me a message.",
			"320 Tomás|2026-12-23T10:58:00+01:00|Listening session on Friday at 20:00 in the public chat.\nBring one track each, see https://www.example.com/tracks",
			"320 Noor|2026-12-21T11:58:00+01:00|Photos from the lighthouse walk are in Pictures. Thanks to everyone who came!",
			"321 Done",
			"309 7|The server restarts at midnight.",
			"305 10|Can I bring a friend on Friday?",
			"305 8|The photos from the lighthouse walk are in Pictures now.",
			"305 8|I left out the blurry ones. The best one is Lighthouse.jpg, maybe for the cover? See https://www.example.com/cover",
		] {
			try server.send(message)
		}

		try await wait { model.sessions.first?.messages.unreadCount == 4 }

		let session = model.sessions[0]
		let people = session.publicChat.people

		session.publicChat.selection = people[0].id
		XCTAssertEqual(model.page, .session(session.id, .chat))
		try await draw(model, name: "chat", showing: "Mixing the har", "Tomás", "puts the kettle on", "Listening session on Friday")

		model.settings.chatAppearance = ChatAppearance(fontName: "Menlo", textSize: 12,
			textColor: ChatAppearance.Color(red: 0.6, green: 1, blue: 0.7), backgroundColor: ChatAppearance.Color(red: 0, green: 0.1, blue: 0.2),
			isCompact: true)
		try await draw(model, name: "chat-compact", showing: "Mira: Morning everyone")
		model.settings.chatAppearance = ChatAppearance()

		session.inspect(people[3])
		try server.send("308 10|1|0|0|Tomás|tomas|127.0.0.1|localhost|Wired Client/1.4 (macOS; 27.0; arm64) (Darwin 27)|TLS_AES_256_GCM_SHA384|256|2026-12-24T13:31:00+01:00|2026-12-24T14:31:00+01:00|/Audio/Mixtape 14.m4a\u{1E}2700000\u{1E}39100000\u{1E}391200|||")
		try await wait { session.inspectedInfo != nil }
		try await draw(model, name: "user-info", showing: "Mixtape 14.m4a", "Wired Client 1.4 on macOS 27.0 (arm64)", "256 bits")
		session.inspect(nil)

		session.messages.selection = session.messages.conversations[0].id
		session.reply("Yes, that one!", to: session.messages.conversations[0])
		model.show(.messages, of: session)
		try await draw(model, name: "messages", showing: "Yes, that one!", "Broadcast to everyone")
		model.show(.news, of: session)
		try await draw(model, name: "news", showing: "The archive has moved", "Photos from the lighthouse walk")

		try server.send("331 40|7")
		try server.send("331 41|8")
		try await wait { session.invitations.count == 2 }
		session.accept(session.invitations[0])

		for message in [
			"310 40|7|0|1|0|Mira|mira|127.0.0.1|localhost||", "310 40|9|0|1|0|Alex|alex|127.0.0.1|||", "311 40",
			"300 40|7|I wanted to ask you about the zine before Friday", "300 40|9|Sure, what do you need?",
			"300 40|7|Two pages about the lighthouse walk would be great",
		] {
			try server.send(message)
		}

		try await wait { session.privateChats[0].transcript.entries.count == 3 }
		XCTAssertEqual(model.page, .session(session.id, .privateChat(session.privateChats[0].id)))
		try await draw(model, name: "private-chat", showing: "Sure, what do you need?", "Private Chat")

		for (sheet, name) in [
			(AppModel.Sheet.serverInfo(session), "server-info"), (.topic(session, session.publicChat), "topic"),
			(.newsPost(session), "news-post"), (.broadcast(session), "broadcast"),
		] {
			try await draw(SheetView(sheet: sheet).background(.background), name: name, size: NSSize(width: 500, height: 440))
		}

		model.show(.chat, of: session)
		try server.closeConnection()
		try await wait { !session.isConnected }
		try await draw(model, name: "lost", showing: "Lost connection to Harbor Lights")
		model.close(session)
	}

	func testChatKeys() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 }

		let session = model.sessions[0]
		let chat = session.publicChat
		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 500), styleMask: .titled,
			backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: MainView(model: model))
		defer { window.close() }
		chat.clear()

		// The field has the focus from the beginning.
		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		func type(_ text: String, _ action: Selector? = nil, result: String, line: UInt = #line) async throws {
			field.insertText(text, replacementRange: field.selectedRange())

			if let action {
				field.doCommand(by: action)
			}

			try await wait(line: line) { field.string == result && chat.draft == result }
		}

		try await type("al", #selector(NSResponder.insertTab), result: "Alex: ")
		try await type("hi", #selector(NSResponder.insertNewline), result: "")
		try await type("waves", #selector(NSResponder.insertNewlineIgnoringFieldEditor), result: "")
		try await type("half", #selector(NSResponder.moveUp), result: "/me waves")
		try await type("", #selector(NSResponder.moveUp), result: "Alex: hi")
		try await type("", #selector(NSResponder.moveDown), result: "/me waves")
		try await type("", #selector(NSResponder.moveDown), result: "half")
		try await type("", #selector(NSResponder.cancelOperation), result: "")
		try await type(String(repeating: "x", count: 5000), result: String(repeating: "x", count: 4096))
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// Up and down first move through the lines.
		chat.draft = "one\ntwo"
		try await wait { field.string == chat.draft }
		try await type("", #selector(NSResponder.moveUp), result: "one\ntwo")
		try await type("", #selector(NSResponder.moveUp), result: "/me waves")
		try await type("", #selector(NSResponder.moveDown), result: "one\ntwo")
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// A text that is too long is cut where it is pasted.
		chat.draft = String(repeating: "x", count: 4090) + "end"
		try await wait { field.string == chat.draft }
		field.setSelectedRange(NSRange(location: 2, length: 1))
		try await type("abcdefgh", result: "xxabcd" + String(repeating: "x", count: 4087) + "end")
		XCTAssertEqual(field.selectedRange(), NSRange(location: 6, length: 0))
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// Only what was typed after the last change by the program can be undone.
		let undoManager = try XCTUnwrap(field.undoManager)

		XCTAssertFalse(undoManager.canUndo)
		try await type("ab", result: "ab")
		undoManager.undo()
		try await type("", result: "")

		// An input method is not disturbed by what others do.
		field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
		chat.note("Something happens")
		session.publicChat.people[0].change(nil as Icon?)
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertTrue(field.hasMarkedText())
		XCTAssertEqual(field.string, "にほ")
		field.unmarkText()
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		try await wait { chat.transcript.entries.count == 3 }
		XCTAssertEqual(chat.transcript.entries.map(\.plainText), ["Alex: Alex: hi", "Alex waves", "Something happens"])
		model.close(session)
	}

	/// Another page and back does not lose the place in the chat.
	func testTranscriptIsKept() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 }

		let session = model.sessions[0]
		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 500), styleMask: .titled,
			backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		window.contentView = NSHostingView(rootView: MainView(model: model))
		defer { window.close() }
		(0..<500).forEach { session.publicChat.note("Line \($0)") }

		let textView = session.publicChat.transcriptController.textView
		let selection = NSRange(location: 1000, length: 5)

		try await wait { textView.string.contains("Line 499") && textView.window != nil && textView.visibleRect.height > 100 }
		textView.setSelectedRange(selection)
		textView.scrollRangeToVisible(selection)

		let position = textView.visibleRect.minY

		model.show(.news, of: session)
		try await wait { textView.window == nil }
		session.publicChat.note("Line 500")
		model.show(.chat, of: session)
		try await wait { textView.window != nil && textView.string.contains("Line 500") }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(textView.selectedRange(), selection)
		XCTAssertEqual(textView.visibleRect.minY, position, accuracy: 20)
		XCTAssertGreaterThan(textView.visibleRect.height, 100)
		model.close(session)
	}

	/// A long chat must not hold up the window.
	func testLongTranscript() async throws {
		let controller = TranscriptController()
		var transcript = Transcript()

		func append(_ count: Int) {
			for number in 0..<count {
				transcript.append(.said("Message \(number) with some words, see http://www.example.com/\(number) for more", by: "Mira"))
			}
		}

		func makeView() -> some View {
			TranscriptView(transcript: transcript, appearance: ChatAppearance(), controller: controller)
		}

		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 500), styleMask: .titled,
			backing: .buffered, defer: false)
		let hostingView = NSHostingView(rootView: makeView())

		window.isReleasedWhenClosed = false
		window.contentView = hostingView
		defer { window.close() }
		hostingView.layoutSubtreeIfNeeded()

		func measure(_ change: () -> Void) async throws -> Duration {
			let start = ContinuousClock.now

			change()
			hostingView.rootView = makeView()
			hostingView.layoutSubtreeIfNeeded()
			hostingView.display()

			return ContinuousClock.now - start
		}

		let first = try await measure { append(9000) }
		let textView = controller.textView
		var next = Duration.zero

		for _ in 0..<20 {
			next += try await measure { append(1) }
		}

		let resizing = try await measure { window.setContentSize(NSSize(width: 600, height: 500)) }

		print("9000 messages:", first, "one more:", next / 20, "other width:", resizing)
		// Only what is new is formatted, however fast this computer is at the moment.
		XCTAssertLessThan(next / 20, first / 5)
		XCTAssertEqual(textView.visibleRect.maxY, textView.bounds.maxY, accuracy: 10)

		// Who reads older text stays there.
		func firstVisibleCharacter() -> Int {
			let layoutManager = textView.layoutManager!
			let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: textView.visibleRect, in: textView.textContainer!)

			return layoutManager.characterIndexForGlyph(at: glyphs.location)
		}

		textView.scrollRangeToVisible(NSRange(location: 5000, length: 0))
		hostingView.display()

		let position = firstVisibleCharacter()

		_ = try await measure { append(1) }
		XCTAssertGreaterThan(position, 3000)
		XCTAssertLessThan(position, 5000)
		XCTAssertEqual(firstVisibleCharacter(), position)

		// Also when the oldest text is dropped.
		func firstVisibleText() -> String {
			(textView.string as NSString).substring(with: NSRange(location: firstVisibleCharacter(), length: 60))
		}

		textView.scrollRangeToVisible((textView.string as NSString).range(of: "Message 8000 "))
		hostingView.display()

		let text = firstVisibleText()

		_ = try await measure { append(3000) }
		XCTAssertLessThan(transcript.entries.first?.id ?? 0, 8000)
		XCTAssertGreaterThan(transcript.entries.first?.id ?? 0, 0)
		XCTAssertEqual(firstVisibleText(), text)

		// The pictures are not part of the text.
		XCTAssertFalse(textView.string.unicodeScalars.contains("\u{FFFC}"))

		_ = try await measure { transcript.clear() }
		XCTAssertEqual(textView.string, "")
	}
}

private extension NSBitmapImageRep {
	/// The text that can be read in the image, in one line.
	func readText() throws -> String {
		let request = VNRecognizeTextRequest()

		request.recognitionLanguages = ["en-US"]
		request.usesLanguageCorrection = false
		try VNImageRequestHandler(cgImage: try XCTUnwrap(cgImage)).perform([request])

		return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
	}
}
