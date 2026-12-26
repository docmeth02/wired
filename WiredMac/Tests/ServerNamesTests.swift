import XCTest

@testable import WiredMacKit

final class ServerNamesTests: XCTestCase {
	func testLabel() {
		for (bookmark, server, chosen, label) in [
			("Home", "Harbor", nil, "Home"), ("", "Harbor", nil, "Harbor"), ("", "Wired Server", nil, "a.example.com"), ("", "", nil, "a.example.com"),
			("Wired Server", "Harbor", nil, "Wired Server"), ("", "Wired Server", .server, "Wired Server"), ("Home", "", .server, "Home"),
			("Home", "Harbor", .address, "a.example.com"), ("", "Harbor", .bookmark, "Harbor"),
		] as [(String, String, ServerNames.Kind?, String)] {
			XCTAssertEqual(ServerNames(bookmark: bookmark, server: server, address: "a.example.com", chosen: chosen).label, label)
		}
	}

	/// Clicks go through all names that differ, and come back to the first.
	func testNext() {
		func labels(_ bookmark: String, _ server: String) -> [String] {
			var names = ServerNames(bookmark: bookmark, server: server, address: "a.example.com")

			return (0..<4).map { _ in
				defer { names.chosen = names.next }

				return names.label
			}
		}

		XCTAssertEqual(labels("Home", "Harbor"), ["Home", "Harbor", "a.example.com", "Home"])
		XCTAssertEqual(labels("Harbor", "Harbor"), ["Harbor", "a.example.com", "Harbor", "a.example.com"])
		XCTAssertEqual(labels("", "Wired Server"), ["a.example.com", "Wired Server", "a.example.com", "Wired Server"])
		XCTAssertEqual(labels("a.example.com", ""), Array(repeating: "a.example.com", count: 4))
	}

	func testBookmark() throws {
		// One that was saved before there were these names, and one with something that only a newer version knows.
		let old = #"{"id": "6F1C4D4B-7B0C-4B0E-9B0B-0C6E5A0F1A11", "name": "Home", "address": {"host": "a.example.com", "port": 2000}, "login": ""}"#
		let new = old.dropLast() + #", "serverName": "Harbor", "display": {"name": "motto", "isCollapsed": true}}"#
		var bookmark = try JSONDecoder().decode(Bookmark.self, from: Data(old.utf8))

		XCTAssertEqual(bookmark.label, "Home")
		XCTAssertEqual(try JSONDecoder().decode(Bookmark.self, from: Data(new.utf8)).display, ServerDisplay())

		// Nobody had chosen this name, unless a newer version has saved it.
		let factory = old.replacing("Home", with: "Wired Server")

		XCTAssertEqual(try JSONDecoder().decode(Bookmark.self, from: Data(factory.utf8)).label, "a.example.com")
		XCTAssertEqual(try JSONDecoder().decode(Bookmark.self, from: Data((factory.dropLast() + #", "serverName": ""}"#).utf8)).label, "Wired Server")

		bookmark.serverName = "Harbor"
		bookmark.display = ServerDisplay(name: .address, isCollapsed: true)
		XCTAssertEqual(bookmark.label, "a.example.com")
		XCTAssertEqual(try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(bookmark)), bookmark)

		bookmark.name = ""
		XCTAssertEqual(bookmark.label, "Harbor")
		XCTAssertTrue(bookmark.display.isCollapsed)

		// The name belongs to the server.
		bookmark.address.host = "b.example.com"
		XCTAssertEqual(bookmark.label, "b.example.com")
	}
}
