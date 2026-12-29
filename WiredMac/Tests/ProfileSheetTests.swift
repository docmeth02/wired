import SwiftUI
import XCTest

@testable import WiredMacKit

/// Changing the own profile in the real sheet, whose fields come and go while one of them has the focus.
final class ProfileSheetTests: ViewTestCase {
	/// Whose profile is shown, if any.
	@MainActor @Observable
	fileprivate final class Shown {
		var session: Session?

		init(_ session: Session) {
			self.session = session
		}
	}

	private struct Sheet: View {
		let shown: Shown

		var body: some View {
			if let session = shown.session {
				MemberProfileView(session: session, login: "admin", nick: "Alex")
					.id(session.id)
			}
		}
	}

	private static let link = ProfileLink(name: "Harbors", address: LinkAddress("https://example.org/harbors")!)

	override func setUp() async throws {
		try await super.setUp()
		showAllToAccessibility()
	}

	private func logIn(to server: TestServer, links: Int) async throws -> Session {
		let session = try await logIn("Alex", to: server, login: "admin")

		try await wait { session.canEditProfile }
		try await session.perform([.setProfile(ProfileChanges(text: "I record harbors.",
			links: (0..<links).map { ProfileLink(name: "Link \($0)", address: Self.link.address) }))])

		return session
	}

	private func links(of session: Session) async throws -> [String] {
		try await session.profile(of: "admin").links.map(\.name)
	}

	private func open(_ shown: Shown) -> NSWindow {
		openWindow(NSHostingView(rootView: Sheet(shown: shown)), width: 540, height: 900)
	}

	private func elements(_ object: NSObject) -> [NSObject] {
		[object] + object.accessibilityElements.flatMap(elements)
	}

	private func buttons(_ name: String, in window: NSWindow) -> [NSObject] {
		elements(window).filter { $0.accessibilityName == name && $0.responds(to: NSSelectorFromString("accessibilityPerformPress")) }
	}

	private func press(_ name: String, at index: Int = 0, in window: NSWindow, line: UInt = #line) async throws {
		try await wait(line: line) { self.buttons(name, in: window).count > index }
		buttons(name, in: window)[index].perform(NSSelectorFromString("accessibilityPerformPress"))
		// The view changes a moment later, and that is when it has to survive.
		try await Task.sleep(for: .milliseconds(150))
	}

	private func fields(in window: NSWindow) -> [NSTextField] {
		func fields(in view: NSView?) -> [NSTextField] {
			view.map { view in (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields) } ?? []
		}

		return fields(in: window.contentView)
	}

	/// The fields of a link are its name and its address. The cursor stays in the field.
	private func type(_ text: String, at index: Int, in window: NSWindow, line: UInt = #line) async throws {
		try await wait(line: line) { self.fields(in: window).count > index }
		window.makeFirstResponder(fields(in: window)[index])
		try await wait(line: line) { (window.firstResponder as? NSTextView)?.isFieldEditor == true }

		let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

		editor.selectAll(nil)
		editor.insertText(text, replacementRange: editor.selectedRange())
		try await Task.sleep(for: .milliseconds(100))
	}

	func testEndOfEditing() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let session = try await logIn(to: server, links: 2)
		let window = open(Shown(session))

		for hasFocus in [false, true] {
			for button in ["Cancel", "Save"] {
				try await press("Edit…", in: window)
				try await wait { self.fields(in: window).count == 4 }

				if hasFocus {
					try await type("\(button) this", at: 0, in: window)
				}

				try await press(button, in: window)
				try await wait { self.fields(in: window).isEmpty && !self.buttons("Edit…", in: window).isEmpty }
			}
		}

		let links = try await links(of: session)

		XCTAssertEqual(links, ["Save this", "Link 1"])
	}

	func testLinks() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let session = try await logIn(to: server, links: 3)
		let window = open(Shown(session))

		// The first one is removed while its field has the focus, and what was typed in the others stays.
		try await press("Edit…", in: window)
		try await type("Second", at: 2, in: window)
		try await type("First", at: 0, in: window)
		try await press("Remove Link", in: window)
		try await wait { self.fields(in: window).count == 4 }
		XCTAssertEqual(fields(in: window).map(\.stringValue), ["Second", Self.link.address.string, "Link 2", Self.link.address.string])

		// Then the last one.
		try await type("Third", at: 2, in: window)
		try await press("Remove Link", at: 1, in: window)
		try await wait { self.fields(in: window).count == 2 }
		try await type("example.org", at: 1, in: window)
		try await press("Remove Link", in: window)
		try await wait { self.fields(in: window).isEmpty }

		for index in 0..<MemberProfile.maximumLinks {
			try await press("Add Link", in: window)
			try await type("New \(index)", at: 2 * index, in: window)
			try await type("example.org/\(index)", at: 2 * index + 1, in: window)
		}

		XCTAssertTrue(buttons("Add Link", in: window).isEmpty)
		try await press("Save", in: window)
		try await wait { self.fields(in: window).isEmpty && !self.buttons("Edit…", in: window).isEmpty }

		let links = try await links(of: session)

		XCTAssertEqual(links, (0..<MemberProfile.maximumLinks).map { "New \($0)" })
	}

	/// What was typed stays until it can be saved.
	func testProblems() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn(to: server, links: 1)
		let shown = Shown(session), window = open(shown)

		try await press("Edit…", in: window)
		try await type("not an address", at: 1, in: window)
		try await press("Save", in: window)
		XCTAssertEqual(fields(in: window).map(\.stringValue), ["Link 0", "not an address"])
		try await type("example.org/new", at: 1, in: window)

		// Without a connection nothing can be saved, but nothing is lost.
		try await server.order("restart")
		try await wait { !session.isConnected }
		try await Task.sleep(for: .milliseconds(200))
		try await press("Save", in: window)
		XCTAssertTrue(buttons("Edit…", in: window).isEmpty)
		session.reconnect()
		try await wait { session.isConnected && session.canEditProfile && self.fields(in: window).count == 2 }
		XCTAssertEqual(fields(in: window).map(\.stringValue), ["Link 0", "example.org/new"])
		try await press("Save", in: window)
		try await wait { !self.buttons("Edit…", in: window).isEmpty }

		let profile = try await session.profile(of: "admin")

		XCTAssertEqual(profile.links.map(\.address.string), ["https://example.org/new"])

		// The profile of another server begins again.
		let other = try await logIn("Mira", to: server, login: "admin")

		try await wait { other.canEditProfile }
		shown.session = other
		// Until then, the buttons are those of the first one.
		try await Task.sleep(for: .milliseconds(200))
		try await press("Edit…", in: window)
		try await type("Other", at: 0, in: window)
		shown.session = nil
		try await wait { self.fields(in: window).isEmpty }

		shown.session = other
		try await press("Edit…", in: window)
		try await type("Closed", at: 0, in: window)
		window.close()
		try await Task.sleep(for: .milliseconds(200))

		let links = try await links(of: other)

		XCTAssertEqual(links, ["Link 0"], "nothing is saved that way")
	}
}
