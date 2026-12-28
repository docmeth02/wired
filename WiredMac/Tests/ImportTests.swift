import AppKit
import XCTest

@testable import WiredMacKit

/// Invented preferences and passwords.
struct FakeOldClient: OldClient {
	var values = Data()
	var passwords: [String: String] = [:]
	/// The identifier of the bookmark at which the user refuses.
	var refused: String?

	init(_ preferences: [String: Any]) throws {
		values = try PropertyListSerialization.data(fromPropertyList: preferences, format: .binary, options: 0)
	}

	func preferences() -> [String: Any] {
		(try? PropertyListSerialization.propertyList(from: values, format: nil)) as? [String: Any] ?? [:]
	}

	func password(for bookmark: OldBookmark) async throws -> String? {
		if bookmark.identifier == refused { throw KeychainError(status: errSecUserCanceled) }

		return bookmark.password ?? passwords[bookmark.identifier]
	}

	/// What someone could have after some years with the original Wired Classic.
	static func usualPreferences() throws -> [String: Any] {
		[
			"WCNick": "Skipper", "WCStatus": "At sea", "WCCustomIcon": "R0lGODlhAQABAIAAAP8AAP///yH5BAAAAAAALAAAAAABAAEAAAICRAEAOw==",
			"WCConfirmDisconnect": false, "WCAutoReconnect": true, "WCDownloadFolder": "~/Harbor", "WCFilesStyle": 1,
			"WCTimestampChat": true, "WCTimestampChatInterval": 600, "WCTimestampEveryLine": "1", "WCShowSmileys": true,
			"WCHighlights": [["WCHighlightsPattern": "zine", "WCHighlightsColor": "NSColor 0.000000 1.000000 1.000000 1.000000"], ["WCHighlightsPattern": ""]],
			"WCIgnores": [["Nick": "Gull", "Login": "", "Address": ""], ["Nick": "", "Login": "", "Address": ""]],
			"WCEvents": [
				["WCEventsEvent": 8, "WCEventsPlaySound": true, "WCEventsSound": "Glass", "WCEventsBounceInDock": true, "WCEventsShowDialog": true],
				["WCEventsEvent": 4, "WCEventsPlaySound": false, "WCEventsSound": "Pop", "WCEventsPostInChat": false],
			],
			"WCNotificationEvents": [7, 8],
			"WCBookmarks": [
				["Name": "Harbor", "Address": "harbor.example.com", "Login": "alex", "Identifier": "one", "Nick": "Lex", "Status": "", "AutoJoin": true],
				["Name": "", "Address": "owls.example.com:3000", "Login": "", "Identifier": "two", "AutoReconnect": true],
				["Name": "Attic", "Address": "attic.example.com", "Login": "alex", "Password": "old"], ["Name": "Broken", "Address": ""],
			],
			"WCTrackerBookmarks": [["Name": "Lighthouse", "Address": "tracker.example.com"], ["Name": "Other", "Address": "tracker.example.com:3002"]],
			"WCCertificateFingerprints": ["harbor.example.com:2000": "aa:bb", "owls.example.com:3000": "cc:dd", "broken:0": "x", "[::1]:3000": 7],
			"NSWindow Frame Chat": "0 0 100 100",
		]
	}
}

final class ImportTests: ServerTestCase {
	private let passwords = TestPasswords()

	private func makeModel(_ client: FakeOldClient?) throws -> AppModel {
		AppModel(settings: Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))), certificates: certificates,
			passwords: passwords, serviceBrowser: FakeBrowser(), oldClient: client)
	}

	private func offered(by model: AppModel) throws -> OldSettings {
		guard case .importSettings(let old) = model.sheet else { throw CancellationError() }

		return old
	}

	/// Archives as the original Wired Classic did, for which Swift has no function.
	private func archive(_ object: NSObject) throws -> Data {
		let archiver = try XCTUnwrap(NSClassFromString("NSArchiver") as? NSObject.Type)

		return try XCTUnwrap(archiver.perform(NSSelectorFromString("archivedDataWithRootObject:"), with: object)?.takeUnretainedValue() as? Data)
	}

	func testImport() async throws {
		var preferences = try FakeOldClient.usualPreferences()

		preferences["WCChatFont"] = try archive(XCTUnwrap(NSFont(name: "Menlo-Regular", size: 11)))
		preferences["WCChatTextColor"] = try archive(NSColor(calibratedRed: 0, green: 1, blue: 0, alpha: 1))
		preferences["WCChatBackgroundColor"] = try archive(NSColor(calibratedWhite: 0, alpha: 1))

		var client = try FakeOldClient(preferences)

		client.passwords = ["one": "secret one", "two": "secret two"]

		let model = try makeModel(client)

		model.offerImport()
		await model.importSettings(try offered(by: model), parts: Set(OldSettings.Part.allCases))

		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		XCTAssertEqual(settings.profile.nick, "Skipper")
		XCTAssertEqual(settings.profile.status, "At sea")
		XCTAssertNotNil(settings.profile.image.flatMap(Icon.init))
		XCTAssertFalse(settings.confirmsDisconnect)
		XCTAssertTrue(settings.reconnectsAutomatically)
		XCTAssertTrue(settings.queuesTransfers)
		XCTAssertEqual(settings.downloadFolder.path, NSHomeDirectory() + "/Harbor")
		XCTAssertEqual(settings.filesStyle, .columns)
		XCTAssertEqual(settings.chatAppearance.fontName, "Menlo-Regular")
		XCTAssertEqual(settings.chatAppearance.textSize, 11)
		XCTAssertGreaterThan(try XCTUnwrap(settings.chatAppearance.textColor).green, 0.9)
		XCTAssertLessThan(try XCTUnwrap(settings.chatAppearance.backgroundColor).green, 0.1)
		XCTAssertEqual(settings.chatOptions.pauseMinutes, 10)
		XCTAssertTrue(settings.chatOptions.showsTimes)
		XCTAssertTrue(settings.chatOptions.showsSmileys)
		XCTAssertEqual(settings.chatOptions.highlights.map(\.text), ["zine"])
		XCTAssertGreaterThan(settings.chatOptions.highlights[0].color.red, 0.9)
		XCTAssertEqual(settings.ignoredUsers, [IgnoredUser(nick: "Gull", login: "", address: "")])
		XCTAssertEqual(settings[.message], EventOptions(sound: "Glass", notifies: true, bouncesInDock: true))
		XCTAssertEqual(settings[.joined], EventOptions())
		XCTAssertTrue(settings[.chat].notifies)
		XCTAssertEqual(settings[.privateChat], settings[.chat])
		XCTAssertFalse(settings[.news].notifies)
		XCTAssertTrue(settings.opensMessages)

		XCTAssertEqual(settings.bookmarks.map(\.name), ["Harbor", "owls.example.com:3000", "Attic"])
		XCTAssertEqual(settings.bookmarks.map(\.login), ["alex", "guest", "alex"])
		XCTAssertEqual(settings.bookmarks.map(\.connectsAtStart), [true, false, false])
		XCTAssertEqual(settings.bookmarks.map(\.reconnectsAutomatically), [false, true, false])
		XCTAssertEqual(settings.profile(for: settings.bookmarks[0].id).nick, "Lex")
		XCTAssertEqual(settings.profile(for: settings.bookmarks[1].id).nick, "Skipper")
		XCTAssertEqual(settings.trackers.map(\.address.port), [2002, 3002])
		try await wait { settings.bookmarks.map { try? self.passwords.password(for: $0) } == ["secret one", "secret two", "old"] }

		// The certificates count from the first connection on.
		let isNew = try await certificates.check("aa:bb", of: ServerAddress(host: "harbor.example.com"))

		XCTAssertFalse(isNew)

		do {
			_ = try await certificates.check("other", of: ServerAddress(host: "owls.example.com", port: 3000))
			XCTFail("no error")
		} catch {}

		// It is offered only once, and nothing is there twice after another import.
		model.sheet = nil
		model.offerImport()
		XCTAssertNil(model.sheet)
		model.askForImport()
		await model.importSettings(try offered(by: model), parts: Set(OldSettings.Part.allCases))
		XCTAssertEqual(model.settings.bookmarks.count, 3)
		XCTAssertEqual(model.settings.trackers.count, 2)
		XCTAssertEqual(model.settings.ignoredUsers.count, 1)
		XCTAssertEqual(model.settings.chatOptions.highlights.count, 1)
	}

	/// The user refuses the first password.
	func testRefusedPasswords() async throws {
		var client = try FakeOldClient(FakeOldClient.usualPreferences())

		client.passwords = ["one": "secret one", "two": "secret two"]
		client.refused = "one"

		let model = try makeModel(client)

		model.offerImport()
		await model.importSettings(try offered(by: model), parts: Set(OldSettings.Part.allCases))
		XCTAssertEqual(model.settings.bookmarks.count, 3)
		XCTAssertEqual(model.settings.profile.nick, "Skipper")
		XCTAssertEqual(passwords.passwords, [:])
		XCTAssertEqual(model.alerts.failure?.title, "Not All Passwords Were Imported")

		// Another import, at which the user agrees, completes the bookmarks.
		client.refused = nil

		let next = try makeModel(client)

		next.askForImport()
		await next.importSettings(try offered(by: next), parts: [.bookmarks, .passwords])
		XCTAssertEqual(next.settings.bookmarks.count, 3)
		try await wait { next.settings.bookmarks.map { try? self.passwords.password(for: $0) } == ["secret one", "secret two", "old"] }
	}

	func testParts() async throws {
		let model = try makeModel(FakeOldClient(FakeOldClient.usualPreferences()))

		_ = try await certificates.check("known", of: ServerAddress(host: "harbor.example.com"))
		model.offerImport()

		let old = try offered(by: model)

		await model.importSettings(old, parts: [.trackers, .passwords])
		XCTAssertEqual(model.settings.trackers.count, 2)
		XCTAssertEqual(model.settings.bookmarks, [])
		XCTAssertEqual(model.settings.profile.nick, NSUserName())
		XCTAssertFalse(model.settings.queuesTransfers)

		// What is already trusted stays.
		await model.importSettings(old, parts: [.certificates])

		let isNew = try await certificates.check("known", of: ServerAddress(host: "harbor.example.com"))

		XCTAssertFalse(isNew)
	}

	func testDamagedPreferences() async throws {
		var preferences = try FakeOldClient.usualPreferences().mapValues { _ in 7 as Any }

		preferences["WCChatFont"] = Data("\u{4}\u{b}streamtyped nonsense".utf8)
		preferences["WCChatTextColor"] = Data("nonsense".utf8)
		preferences["WCBookmarks"] = ["text", 7, ["Address": 7], ["Address": "a.example.com", "Name": 7, "AutoJoin": "x"]] as [Any]
		preferences["WCEvents"] = [["WCEventsEvent": "x"], ["WCEventsEvent": 99], 7] as [Any]
		preferences["WCNotificationEvents"] = ["x"]
		preferences["WCTimestampChatInterval"] = Double.infinity

		let model = try makeModel(FakeOldClient(preferences))

		model.offerImport()
		await model.importSettings(try offered(by: model), parts: Set(OldSettings.Part.allCases))
		XCTAssertEqual(model.settings.bookmarks.map(\.name), ["a.example.com"])
		XCTAssertNil(model.settings.chatAppearance.fontName)
		XCTAssertNil(model.settings.chatAppearance.textColor)
	}

	/// "nan" and "inf" are numbers for the system.
	func testNumbersThatAreNone() async throws {
		var preferences = try FakeOldClient.usualPreferences()

		for number in ["nan", "inf", "-inf", "1e300"] {
			preferences["WCTimestampChatInterval"] = number
			preferences["WCFilesStyle"] = number
			preferences["WCNotificationEvents"] = [Double.nan, Double.infinity]
			preferences["WCHighlights"] = [["WCHighlightsPattern": number, "WCHighlightsColor": "NSColor \(number) nan \(number) 1"]]

			let model = try makeModel(FakeOldClient(preferences))

			model.askForImport()
			await model.importSettings(try offered(by: model), parts: [.settings])
			XCTAssertTrue((1...120).contains(model.settings.chatOptions.pauseMinutes ?? 0))
		}

		XCTAssertEqual(try makeModel(nil).settings.chatOptions.highlights.count, 4)
	}

	/// The keychain has a password, but doesn't give it out now.
	func testPasswordsAreNotReplaced() async throws {
		struct LockedPasswords: PasswordStore {
			let changed: @Sendable () -> Void

			func password(for bookmark: Bookmark) throws -> String { throw KeychainError(status: errSecInteractionNotAllowed) }
			func setPassword(_ password: String, for bookmark: Bookmark) { changed() }
		}

		let change = expectation(description: "no password is changed")

		change.isInverted = true

		let client = try FakeOldClient(["WCBookmarks": [["Address": "a.example.com", "Login": "x", "Password": "old"]]])
		let model = AppModel(settings: Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))), certificates: certificates,
			passwords: LockedPasswords { change.fulfill() }, serviceBrowser: FakeBrowser(), oldClient: client)

		model.settings.bookmarks = [Bookmark(name: "a.example.com", address: ServerAddress(host: "a.example.com"), login: "x")]
		model.askForImport()
		await model.importSettings(try offered(by: model), parts: [.bookmarks, .passwords])
		await fulfillment(of: [change], timeout: 0.3)
		XCTAssertEqual(model.settings.bookmarks.count, 1)
	}

	func testSimilarBookmarks() async throws {
		func bookmark(_ name: String, _ identifier: String, nick: String = "") -> [String: Any] {
			["Name": name, "Address": "a.example.com", "Login": "x", "Identifier": identifier, "Nick": nick]
		}

		var client = try FakeOldClient(["WCBookmarks": [
			bookmark("One", "1"), bookmark("Two", "2"), bookmark("Two", "3"), bookmark("Two", "4", nick: "Gull"),
		]])

		client.passwords = ["1": "first", "2": "second", "3": "third", "4": "fourth"]

		let model = try makeModel(client)
		let existing = Bookmark(name: "Two", address: ServerAddress(host: "a.example.com"), login: "x")

		model.settings.bookmarks = [existing]

		for _ in 0..<2 {
			model.askForImport()
			await model.importSettings(try offered(by: model), parts: [.bookmarks, .passwords])
			try await wait { self.passwords.passwords.count == 3 }
			XCTAssertEqual(model.settings.bookmarks.map(\.name), ["Two", "One", "Two"])
			XCTAssertEqual(try model.settings.bookmarks.map(passwords.password), ["second", "first", "fourth"])
		}
	}

	func testNothingToImport() throws {
		for client in [nil, try FakeOldClient([:]), try FakeOldClient(["AppleLanguages": ["en"]])] {
			let model = try makeModel(client)

			model.settings.offeredImport = false
			model.offerImport()
			XCTAssertNil(model.sheet)
			model.askForImport()
			XCTAssertNil(model.sheet)
			XCTAssertEqual(model.alerts.failure?.title, "Nothing to Import")
		}
	}
}
