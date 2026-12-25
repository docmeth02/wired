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

		// It is only for the server and login that it was saved for.
		for change in [{ $0.address.host = "other.example.com" }, { $0.address.port = 3000 }, { $0.login = "other" }] as [(inout Bookmark) -> Void] {
			var changed = bookmark

			change(&changed)

			let password = try await keychain.password(for: changed)

			XCTAssertEqual(password, "")
		}

		var renamed = bookmark

		renamed.name = "Renamed"
		renamed.address.host = "TEST.example.com"

		let same = try await keychain.password(for: renamed)

		XCTAssertEqual(same, "sécond")
		try await keychain.setPassword("", for: bookmark)

		let removed = try await keychain.password(for: bookmark)

		XCTAssertEqual(removed, "")
	}

	/// Items of the first versions don't say whom they are for.
	func testOldKeychainItem() async throws {
		let service = "com.zanka.WiredMacTest.\(UUID().uuidString)"
		let keychain = Keychain(service: service)
		var bookmark = Bookmark(name: "Test", address: ServerAddress(host: "test.example.com"), login: "test")
		let status = SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: bookmark.id.uuidString,
			kSecAttrLabel: "Test", kSecAttrComment: "kept", kSecValueData: Data("old".utf8)] as CFDictionary, nil)

		guard status == errSecSuccess else { throw XCTSkip("The keychain is not available: \(status)") }

		addTeardownBlock { [bookmark] in
			try await keychain.setPassword("", for: bookmark)
		}

		let old = try await keychain.password(for: bookmark)

		XCTAssertEqual(old, "old")
		bookmark.address.host = "other.example.com"

		let other = try await keychain.password(for: bookmark)

		XCTAssertEqual(other, "")

		// A new password changes the item. If it were removed first, the old password could get lost.
		try await keychain.setPassword("new", for: bookmark)

		let new = try await keychain.password(for: bookmark)
		var attributes: CFTypeRef?

		XCTAssertEqual(new, "new")
		XCTAssertEqual(SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnAttributes: true] as CFDictionary,
			&attributes), errSecSuccess)
		XCTAssertEqual((attributes as? [CFString: Any])?[kSecAttrComment] as? String, "kept")
	}

	func testInvalidNumbers() throws {
		let defaults = try XCTUnwrap(UserDefaults(suiteName: applicationID))
		let settings = Settings(defaults: defaults)

		settings.chatAppearance = ChatAppearance(textSize: .nan, textColor: ChatAppearance.Color(red: .nan, green: .infinity, blue: 0.5))
		XCTAssertEqual(settings.chatAppearance.textSize, 14)
		XCTAssertEqual(settings.chatAppearance.textColor, ChatAppearance.Color(red: 0, green: 0, blue: 0.5))
		settings.chatOptions.highlights = [Highlight(text: "a", color: ChatAppearance.Color(red: .nan, green: 2, blue: -1))]
		XCTAssertEqual(Settings(defaults: defaults).chatOptions.highlights[0].color, ChatAppearance.Color(red: 0, green: 1, blue: 0))

		defaults.set(Data(#"{"textSize": 1e200, "isCompact": false}"#.utf8), forKey: "ChatAppearance")
		defaults.set(Data(#"{"showsTimes": true, "pauseMinutes": -5, "showsSmileys": false, "highlights": []}"#.utf8), forKey: "ChatOptions")
		XCTAssertEqual(Settings(defaults: defaults).chatAppearance.textSize, 36)
		XCTAssertEqual(Settings(defaults: defaults).chatOptions.pauseMinutes, 1)
	}

	/// A view may still save something into an item that the user has just removed.
	func testChangeOfRemovedItem() {
		let first = TrackerBookmark(name: "First", address: ServerAddress(host: "a.example.com"))
		let second = TrackerBookmark(name: "Second", address: ServerAddress(host: "b.example.com"))
		var trackers = [first, second]

		trackers[like: first].name = "New"
		XCTAssertEqual(trackers.map(\.name), ["New", "Second"])
		trackers.removeFirst()
		trackers[like: first].name = "Late"
		XCTAssertEqual(trackers, [second])
	}

	func testIgnoreRules() throws {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let user = try Person(User(Fields("1|7|0|0|0|Mira|mira|192.0.2.7|||".replacing("|", with: "\u{1C}"))))
		let rule = IgnoredUser(nick: "", login: "mira", address: "")

		// Without any field, it would be everybody.
		settings.ignoredUsers = [IgnoredUser(nick: "", login: "", address: "")]
		XCTAssertFalse(settings.ignores(user))

		settings.ignoredUsers = []
		settings.ignore(try Person(User(Fields("1|8|0|0|0||||||".replacing("|", with: "\u{1C}")))))
		settings.replace(nil, with: IgnoredUser(nick: "", login: "", address: ""))
		XCTAssertEqual(settings.ignoredUsers, [])
		settings.replace(nil, with: rule)
		XCTAssertTrue(settings.ignores(user))
		settings.replace(nil, with: rule)
		XCTAssertEqual(settings.ignoredUsers, [rule])

		let other = IgnoredUser(nick: "Mira", login: "", address: "192.0.2.8")

		settings.replace(rule, with: other)
		XCTAssertEqual(settings.ignoredUsers, [other])
		XCTAssertFalse(settings.ignores(user))
		settings.replace(other, with: nil)
		XCTAssertEqual(settings.ignoredUsers, [])
	}
}
