import XCTest

@testable import WiredMacKit

@MainActor
final class SettingsTests: ServerTestCase {
	private func makeDefaults() throws -> UserDefaults {
		try XCTUnwrap(UserDefaults(suiteName: applicationID))
	}

	func testUnreadableBookmarkIsKept() throws {
		let defaults = try makeDefaults()
		let bookmark = Bookmark(name: "Harbor", address: ServerAddress(host: "harbor.example.com"), login: "guest")
		let readable = String(decoding: try JSONEncoder().encode(bookmark), as: UTF8.self)

		let badPort = readable.replacing("2000", with: "-1")

		defaults.set(Data(#"[{"name": 7, "new": true}, \#(readable), "text", \#(badPort)]"#.utf8), forKey: "Bookmarks")

		let settings = Settings(defaults: defaults)

		XCTAssertEqual(settings.bookmarks, [bookmark])
		settings.bookmarks[0].name = "Port"

		let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: "Bookmarks"))) as? [Any])

		XCTAssertEqual(saved.count, 4)
		XCTAssertEqual(saved[1] as? NSDictionary, ["name": 7, "new": true])
		XCTAssertEqual(saved[2] as? String, "text")
		XCTAssertEqual(Settings(defaults: defaults).bookmarks.map(\.name), ["Port"])
	}

	func testUnreadableValuesAreKept() throws {
		let defaults = try makeDefaults()

		defaults.set("nonsense", forKey: "Bookmarks")
		defaults.set(Data("nonsense".utf8), forKey: "Profile")

		let settings = Settings(defaults: defaults)

		XCTAssertEqual(settings.profile.nick, NSUserName())
		settings.bookmarks = []
		settings.profile.nick = "Alex"
		settings.profile.nick = "Sam"

		XCTAssertEqual(defaults.array(forKey: "UnreadableBookmarks") as? [String], ["nonsense"])
		XCTAssertEqual(defaults.array(forKey: "UnreadableProfile") as? [Data], [Data("nonsense".utf8)])
		XCTAssertEqual(Settings(defaults: defaults).profile.nick, "Sam")
	}

	/// Uses the real keychain, with items of its own.
	func testKeychain() async throws {
		let keychain = Keychain(service: "com.zanka.WiredMacTest.\(UUID().uuidString)")
		let bookmark = Bookmark(name: "Test", address: ServerAddress(host: "test.example.com"), login: "test")

		do {
			try await keychain.setPassword("first", for: bookmark)
		} catch let error as KeychainError {
			throw XCTSkip("The keychain is not available: \(error.failureReason ?? "\(error.status)")")
		}

		addTeardownBlock {
			try await keychain.setPassword("", for: bookmark)
		}

		let first = try await keychain.password(for: bookmark)

		XCTAssertEqual(first, "first")
		try await keychain.setPassword("sécond", for: bookmark)

		let second = try await keychain.password(for: bookmark)

		XCTAssertEqual(second, "sécond")
		try await keychain.setPassword("", for: bookmark)

		let removed = try await keychain.password(for: bookmark)

		XCTAssertEqual(removed, "")
	}
}
