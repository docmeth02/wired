import SwiftUI
import XCTest

@testable import WiredMacKit

/// What the settings change when the user has finished typing, and what servers are told about it.
final class UnfinishedEditTests: ViewTestCase {
	/// A server that keeps what it is told about the profile, and the logins.
	@MainActor
	private final class Listener {
		let server: TestServer
		var commands: [String] = []
		var logins: [String] = []
		/// Called before the server answers anything else.
		var didReceive: (String) -> Void = { _ in }

		init(_ server: TestServer) {
			self.server = server
			_ = server.answer { [weak self] command in
				if ["NICK", "STATUS", "ICON"].contains(command.prefix { $0 != " " }) {
					self?.commands.append(command)
					self?.didReceive(command)
				} else if command.hasPrefix("USER ") {
					self?.logins.append(String(command.dropFirst(5)))
				}

				return []
			}
		}
	}

	/// A window that looks to SwiftUI as if the user worked in it, although it is never in front.
	private final class KeyWindow: NSWindow {
		private var isUsed = true

		@objc(_hasActiveAppearance) private var hasActiveAppearance: Bool { isUsed }
		@objc(hasKeyAppearance) private var hasKeyAppearance: Bool { isUsed }
		@objc(hasMainAppearance) private var hasMainAppearance: Bool { isUsed }

		func getFocus() {
			isUsed = true
			NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self)
			NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: self)
		}

		func loseFocus() {
			isUsed = false
			NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: self)
			NotificationCenter.default.post(name: NSWindow.didResignMainNotification, object: self)
		}

		override func close() {
			super.close()
			loseFocus()
		}
	}

	/// More than the time after which the text was once sent.
	private static let pause = Duration.milliseconds(1100)

	override func setUp() async throws {
		try await super.setUp()
		showAllToAccessibility()
	}

	private func startListener() async throws -> Listener {
		Listener(try await startServer(.scripted))
	}

	private func connect(_ model: AppModel, to listener: Listener) async throws -> Session {
		let count = model.sessions.count

		model.form = AppModel.Form(address: listener.server.address.hostAndPort)
		model.connect()
		try await wait { model.sessions.count > count && model.sessions.last?.publicChat.isLoading == false }

		return try XCTUnwrap(model.sessions.last)
	}

	private func openSettings(_ model: AppModel, page: SettingsView.Page) -> KeyWindow {
		let window = KeyWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: SettingsView.size), styleMask: [.titled, .closable],
			backing: .buffered, defer: false)

		model.settingsPage = page
		window.isReleasedWhenClosed = false
		window.animationBehavior = .none
		window.alphaValue = 0
		window.contentView = NSHostingView(rootView: SettingsView(model: model))
		window.orderBack(nil)

		addTeardownBlock { @MainActor in
			window.close()
		}

		return window
	}

	/// The last fields of the profile and of a bookmark, from below.
	private enum Field: Int {
		case status, nick, password, login

		/// The only one of its page.
		static let word = status
	}

	private func focus(_ field: Field, in window: NSWindow) async throws {
		func fields(in view: NSView?) -> [NSTextField] {
			view.map { view in (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields) } ?? []
		}

		func find() -> NSTextField? {
			let sorted = fields(in: window.contentView).sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }

			return sorted.count > field.rawValue ? sorted[field.rawValue] : nil
		}

		try await wait { find() != nil }
		window.makeFirstResponder(find())
		try await wait { window.firstResponder is NSTextView }
		// SwiftUI notices the focus a moment later.
		try await Task.sleep(for: .milliseconds(100))
	}

	/// Replaces the text of a field and leaves the cursor in it.
	private func type(_ text: String, in field: Field, of window: NSWindow, pause: Duration = .milliseconds(10)) async throws {
		try await focus(field, in: window)

		let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

		editor.selectAll(nil)
		editor.insertText("", replacementRange: editor.selectedRange())

		for character in text {
			try await Task.sleep(for: pause)
			editor.insertText(String(character), replacementRange: editor.selectedRange())
		}

		try await Task.sleep(for: max(pause, .milliseconds(100)))
	}

	/// Checks that a server gets these commands and no more.
	private func expect(_ commands: [String], from listener: Listener, line: UInt = #line) async throws {
		try await wait(line: line) { listener.commands.count >= commands.count }
		try await Task.sleep(for: .milliseconds(300))
		XCTAssertEqual(listener.commands, commands, line: line)
		listener.commands = []
	}

	/// Everyone would see each part of a nick.
	func testTyping() async throws {
		let listener = try await startListener()
		let model = try makeModel(bookmarks: [])
		let session = try await connect(model, to: listener)
		let window = openSettings(model, page: .profile)

		listener.commands = []
		try await type("Sam", in: .nick, of: window, pause: Self.pause)
		XCTAssertEqual(model.settings.profile.nick, "Alex")
		try await expect([], from: listener)
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		try await expect(["NICK Sam"], from: listener)

		try await type("Away", in: .status, of: window, pause: Self.pause)
		try await expect([], from: listener)
		try await focus(.nick, in: window)
		try await expect(["STATUS Away"], from: listener)

		// The same text again is nothing new.
		try await type("Sam", in: .nick, of: window)
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		try await focus(.status, in: window)
		try await expect([], from: listener)

		// Without a nick it is the name of the user, and nothing between.
		try await type("", in: .nick, of: window, pause: Self.pause)
		try await expect([], from: listener)
		try await focus(.status, in: window)
		try await expect(["NICK \(NSUserName())"], from: listener)

		// A picture doesn't wait for the text, and what was set in the chat stays.
		session.submit("/nick Lex", in: session.publicChat)
		try await expect(["NICK Lex"], from: listener)
		try await type("Back", in: .status, of: window)
		model.settings.profile.image = Data("picture".utf8)
		try await expect(["ICON 0|\(Data("picture".utf8).base64EncodedString())"], from: listener)
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		try await expect(["STATUS Back"], from: listener)
	}

	func testEndOfEditing() async throws {
		let listener = try await startListener()
		let model = try makeModel(bookmarks: [])

		_ = try await connect(model, to: listener)
		listener.commands = []

		let ends: [(name: String, action: (KeyWindow) throws -> Void)] = [
			("page", { _ in model.settingsPage = .files }),
			("window", { $0.loseFocus() }),
			("close", { $0.close() }),
			("command", { window in
				let menu = NSMenu()

				menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w").target = window

				XCTAssertTrue(menu.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
					timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false,
					keyCode: 13))))
			}),
			("quit", { _ in
				model.finishEditing()
				XCTAssertEqual(model.settings.profile.nick, "quit")
			})
		]

		for (name, end) in ends {
			let window = openSettings(model, page: .profile)

			try await type(name, in: .nick, of: window)
			XCTAssertNotEqual(model.settings.profile.nick, name)
			try end(window)
			try await wait { model.settings.profile.nick == name }
			window.close()
			try await expect(["NICK \(name)"], from: listener)
		}
	}

	/// Each server gets a change once, and only what it doesn't have a value of its own for.
	func testBookmarks() async throws {
		let listeners = [try await startListener(), try await startListener(), try await startListener()]
		let model = try makeModel(bookmarks: ["Harbor", "Owls"])

		for (index, listener) in listeners.prefix(2).enumerated() {
			model.settings.bookmarks[index].address = listener.server.address
		}

		model.settings.bookmarks[0].nick = "Skipper"

		for bookmark in model.settings.bookmarks {
			model.connect(to: bookmark)
			try await wait { model.sessions.last?.bookmarkID == bookmark.id && model.sessions.last?.publicChat.isLoading == false }
		}

		_ = try await connect(model, to: listeners[2])
		listeners.forEach { $0.commands = [] }

		var window = openSettings(model, page: .profile)

		try await type("Sam", in: .nick, of: window)
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		try await expect(["NICK Sam"], from: listeners[1])
		try await expect(["NICK Sam"], from: listeners[2])
		try await expect([], from: listeners[0])
		window.close()

		// Another bookmark is also an end.
		model.settingsBookmark = model.settings.bookmarks[0].id
		window = openSettings(model, page: .bookmarks)
		try await type("Captain", in: .nick, of: window, pause: Self.pause)
		try await type("At sea", in: .status, of: window)
		try await expect(["NICK Captain"], from: listeners[0])
		model.settingsBookmark = model.settings.bookmarks[1].id
		try await expect(["STATUS At sea"], from: listeners[0])
		XCTAssertEqual(model.settings.bookmarks.map(\.nick), ["Captain", ""])
		XCTAssertEqual(model.settings.bookmarks.map(\.status), ["At sea", ""])

		// Without a nick of its own, the server gets the one for all.
		model.settingsBookmark = model.settings.bookmarks[0].id
		try await Task.sleep(for: .milliseconds(200))
		try await type("", in: .nick, of: window, pause: Self.pause)
		try await expect([], from: listeners[0])
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		try await expect(["NICK Sam"], from: listeners[0])
		try await expect([], from: listeners[1])
		try await expect([], from: listeners[2])
	}

	/// The login has what the user is still typing, so that no change follows.
	func testConnectingWhileTyping() async throws {
		let listener = try await startListener()
		let model = try makeModel(bookmarks: [])
		let window = openSettings(model, page: .profile)

		try await type("Sam", in: .nick, of: window)

		let session = try await connect(model, to: listener)

		try await expect(["NICK Sam", "STATUS Keeping the lights on"], from: listener)

		try listener.server.closeConnection()
		try await wait { !session.isConnected }
		try await type("Kim", in: .nick, of: window)
		session.reconnect()
		try await wait { session.isConnected }
		try await expect(["NICK Kim", "STATUS Keeping the lights on"], from: listener)
	}

	/// What the user has changed while the server was still answering the login.
	func testChangeDuringLogin() async throws {
		let listener = try await startListener()
		let model = try makeModel(bookmarks: [])

		func change(_ nick: String, to newNick: String) {
			listener.didReceive = { command in
				if command == "NICK \(nick)" {
					XCTAssertTrue(model.sessions.allSatisfy { !$0.isConnected })
					model.settings.profile.nick = newNick
				}
			}
		}

		change("Alex", to: "Sam")

		let session = try await connect(model, to: listener)

		try await expect(["NICK Alex", "STATUS Keeping the lights on", "NICK Sam"], from: listener)

		change("Sam", to: "Kim")
		try listener.server.closeConnection()
		try await wait { !session.isConnected }
		session.reconnect()
		try await wait { session.isConnected }
		try await expect(["NICK Sam", "STATUS Keeping the lights on", "NICK Kim"], from: listener)
	}

	/// The password belongs to the login, and a part of a login could be that of somebody else.
	func testLogin() async throws {
		let listener = try await startListener()
		let passwords = TestPasswords()
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let model = AppModel(settings: settings, certificates: certificates, passwords: passwords, serviceBrowser: FakeBrowser())
		let bookmark = Bookmark(name: "Harbor", address: listener.server.address, login: "alex")

		func savedPassword() async throws -> String {
			let error = await model.finishSavingPasswords(within: .seconds(20)).value

			XCTAssertNil(error)

			return try passwords.password(for: settings.bookmarks[0])
		}

		settings.bookmarks = [bookmark]
		model.save("old", for: bookmark)

		let window = openSettings(model, page: .bookmarks)

		// The password is typed at once, and is for the new login.
		try await type("mira", in: .login, of: window, pause: .milliseconds(600))
		XCTAssertEqual(settings.bookmarks[0].login, "alex")
		try await type("secret", in: .password, of: window)
		XCTAssertEqual(settings.bookmarks[0].login, "mira")
		try await focus(.nick, in: window)

		var password = try await savedPassword()

		XCTAssertEqual(password, "secret")

		// The field tells whether there is a password for the login that is there now.
		for (login, hasPassword) in [("noor", false), ("mira", true)] {
			try await type(login, in: .login, of: window)
			try await focus(.nick, in: window)
			try await wait { self.removesPassword(in: window) == hasPassword }
		}

		// Whoever connects while typing means the new login, also if the menu still has the old one.
		let old = settings.bookmarks[0]

		try await type("noor", in: .login, of: window)
		model.connect(to: old)
		try await wait { model.sessions.last?.publicChat.isLoading == false }
		XCTAssertEqual(listener.logins, ["noor"])

		let session = try XCTUnwrap(model.sessions.last)

		try listener.server.closeConnection()
		try await wait { !session.isConnected }
		try await type("mira", in: .login, of: window)
		session.reconnect()
		try await wait { session.isConnected }
		XCTAssertEqual(listener.logins, ["noor", "mira"])
		XCTAssertEqual(session.credentials.password, "secret")

		password = try await savedPassword()
		XCTAssertEqual(password, "secret")
	}

	/// A part of a password is worth nothing, and must not replace the rest of it.
	func testPasswordInTwoParts() async throws {
		let passwords = TestPasswords()
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let model = AppModel(settings: settings, certificates: certificates, passwords: passwords, serviceBrowser: FakeBrowser())
		let bookmark = Bookmark(name: "Harbor", address: ServerAddress(host: "one.example.com"), login: "alex")

		func savedPassword() async throws -> String {
			try await Task.sleep(for: .milliseconds(200))
			try await wait { !model.isSavingPasswords }

			return try passwords.password(for: bookmark)
		}

		settings.bookmarks = [bookmark]
		model.save("old", for: bookmark)

		let window = openSettings(model, page: .bookmarks)

		// Another window, where nothing happens.
		try await type("har", in: .password, of: window)
		window.loseFocus()

		var password = try await savedPassword()

		XCTAssertEqual(password, "old")
		window.getFocus()
		try await Task.sleep(for: .milliseconds(100))
		window.firstResponder?.insertText("bor")
		try await focus(.nick, in: window)
		password = try await savedPassword()
		XCTAssertEqual(password, "harbor")

		// In the other window the user connects, which needs what is there.
		try await type("light", in: .password, of: window)
		window.loseFocus()
		model.unfinishedEdits.save()
		password = try await savedPassword()
		XCTAssertEqual(password, "light")
		window.getFocus()
		try await Task.sleep(for: .milliseconds(100))
		window.firstResponder?.insertText("house")
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		password = try await savedPassword()
		XCTAssertEqual(password, "lighthouse")

		// The server has refused it, and the user has entered the right one there.
		try await type("wrong", in: .password, of: window)
		model.unfinishedEdits.save()
		model.save("right", for: bookmark)
		try await focus(.nick, in: window)
		password = try await savedPassword()
		XCTAssertEqual(password, "right")

		try await type("closed", in: .password, of: window)
		window.close()
		password = try await savedPassword()
		XCTAssertEqual(password, "closed")
	}

	private func removesPassword(in window: NSWindow) -> Bool {
		func names(of object: NSObject) -> [String] {
			[object.accessibilityName].compactMap { $0 } + object.accessibilityElements.flatMap(names)
		}

		return names(of: window).contains(String(localized: "Remove Password"))
	}

	/// A part of a word is in many others.
	func testHighlightedWord() async throws {
		let recorder = EventRecorder()
		let server = try await startServer(.wired)
		let model = AppModel(settings: Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))), certificates: certificates,
			passwords: TestPasswords(), serviceBrowser: FakeBrowser(), eventPresenter: recorder)

		model.settings[.highlight].notifies = true
		model.settings.chatOptions.highlights = [Highlight(text: "", color: ChatAppearance.Color(red: 1, green: 0, blue: 0))]
		model.form = AppModel.Form(address: server.address.hostAndPort)
		model.connect()
		try await wait { model.sessions.last?.publicChat.isLoading == false }

		let chat = model.sessions[0].publicChat, mira = try await logIn("Mira", to: server)
		let window = openSettings(model, page: .chat)

		func receive(_ text: String) async throws {
			mira.submit(FormattedText(text), in: mira.publicChat)
			try await wait { chat.transcript.entries.last?.plainText == "Mira: \(text)" }
		}

		try await type("zi", in: .word, of: window, pause: Self.pause)
		try await receive("Amazing")
		XCTAssertEqual(recorder.texts, [])
		window.firstResponder?.insertText("ne")
		window.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline))
		try await wait { model.settings.chatOptions.highlights.map(\.text) == ["zine"] }
		try await receive("Amazing again")
		try await receive("The zine is ready")
		XCTAssertEqual(recorder.notices.map(\.text), ["Mira: The zine is ready"])
	}
}
