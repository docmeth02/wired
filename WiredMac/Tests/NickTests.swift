import SwiftUI
import XCTest

@testable import WiredMacKit

/// When servers are told about another nick, status or picture.
final class NickTests: ViewTestCase {
	/// A server that keeps what it is told about the profile.
	@MainActor
	private final class Listener {
		let server: TestServer
		var commands: [String] = []
		/// Called before the server answers anything else.
		var didReceive: (String) -> Void = { _ in }

		init(_ server: TestServer) {
			self.server = server
			_ = server.answer { [weak self] command in
				if ["NICK", "STATUS", "ICON"].contains(command.prefix { $0 != " " }) {
					self?.commands.append(command)
					self?.didReceive(command)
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

	private enum Field: Int {
		case status, nick
	}

	/// Both are the last ones of their page.
	private func focus(_ field: Field, in window: NSWindow) async throws {
		func fields(in view: NSView?) -> [NSTextField] {
			view.map { view in (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields) } ?? []
		}

		func find() -> NSTextField? {
			let sorted = fields(in: window.contentView).sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }

			return sorted.count >= 2 ? sorted[field.rawValue] : nil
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
}
