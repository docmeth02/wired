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
