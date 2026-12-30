import SwiftUI
import XCTest
@testable import WiredMacKit

/// Answers like a server that lets users with the right change its settings.
@MainActor
final class ScriptedSettings {
	static let agreement = "x1 draft=1 rights=1 settings=1"
	static let usual = [
		"name|Harbor|default=Wired Server", "description|Recordings of harbors|default=", "banner|", "idle-time|600|default=600", "ban-time|1800|default=1800",
		"new-accounts|invite|default=invite", "new-accounts-group|Users|default=", "history-time|604800|default=604800",
		"history-size|100000000|default=100000000", "connects-time|720|default=720", "news-limit|0|default=0", "pictures|1|default=1",
		"picture-size|10000000|default=10000000", "message-pictures|4|default=4", "picture-space|2500000|default=0", "attachments|1|default=1",
		"index-time|3600|default=0", "total-downloads|10|default=10", "total-uploads|0|default=0", "client-downloads|2|default=2",
		"client-uploads|2|default=2", "total-download-speed|0|default=0", "total-upload-speed|102400|default=0", "port|2003|fixed=1",
		"zeroconf|0|fixed=1", "legacy-tls|0|fixed=1", "login-timeout|30|fixed=1", "bandwidth|128000|fixed=1",
		"tracker|wiredtracker://a.example.org/Music\u{1D}wiredtracker://b.example.org/|fixed=1", "search-method|index|fixed=1", "events-time|720|fixed=1",
		"quiet-hours|22-6|fixed=1",
	]

	private(set) var asked: [String] = []
	var settings = usual
	/// The end of the answer to "SETTINGS".
	var end = "0|file=writable"
	/// What is said instead of doing it.
	var refusal: String?

	func answer(_ command: String) -> [String] {
		guard command == "SETTINGS" || command.hasPrefix("SETSETTINGS ") else { return [] }

		asked.append(command)

		guard command != "SETTINGS" else { return settings.map { "650 \($0)" } + ["211 \(end)"] }

		if let refusal { return ["211 \(refusal)"] }

		return command.dropFirst("SETSETTINGS ".count).split(separator: "|").map { change in
			let parts = change.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)

			return set(String(parts[0]), to: parts[0] == "banner" ? "" : String(parts[1]))
		}
	}

	/// Returns the message about it.
	func set(_ name: String, to value: String) -> String {
		settings = settings.map { $0.hasPrefix("\(name)|") ? "\(name)|\(value)" : $0 }

		return "651 \(name)|\(value)"
	}
}

/// The settings of a server, for those who may change them.
final class ServerSettingsTests: ServerTestCase {
	private var server: TestServer!
	private let script = ScriptedSettings()

	private func logIn() async throws -> Session {
		server = try await startServer(.scripted)

		let work = server.answer(agreement: ScriptedSettings.agreement) { [script] in script.answer($0) }

		addTeardownBlock { work.cancel() }

		return try await logIn("Alex", to: server)
	}

	private func load() async throws -> ServerConfiguration {
		let session = try await logIn()

		session.configuration.load()
		try await wait { !session.configuration.settings.isEmpty }

		return session.configuration
	}

	private func banner(_ color: NSColor, size: NSSize = NSSize(width: 200, height: 32)) -> NSImage {
		NSImage(size: size, flipped: false) { bounds in
			color.setFill()
			bounds.fill()

			return true
		}
	}

	private func save(_ configuration: ServerConfiguration) async throws {
		configuration.save()

		if configuration.question != nil {
			configuration.question = nil
			configuration.saveAnyway()
		}

		XCTAssertTrue(configuration.isSaving)
		try await wait { !configuration.isSaving }
	}

	private func setRights(_ rights: String) throws {
		try server.send("602 \(Array(repeating: "1", count: 18).joined(separator: "|"))|0|0|0|0|1|effective=\(rights)")
	}

	func testValues() async throws {
		let configuration = try await load()
		let texts: [(ServerSetting.Key, String)] = [
			(.name, "Harbor"), (.idleTime, "10"), (.banTime, "30"), (.newAccounts, "invite"), (.historyTime, "7"), (.historySize, "100"),
			(.newsLimit, ""), (.pictureSpace, 2.5.formatted()), (.totalDownloads, "10"), (.totalUploads, ""), (.uploadSpeed, "100"), (.indexTime, "3600"),
		]

		for (key, text) in texts {
			XCTAssertEqual(configuration.text(key), text, key.rawValue)
		}

		XCTAssertTrue(configuration.isOn(.historyTime))
		XCTAssertTrue(configuration.isOn(.pictures))
		XCTAssertFalse(configuration.isOn(.newsLimit))
		XCTAssertFalse(configuration.hasChanges)
		XCTAssertFalse(configuration.canSave)
		XCTAssertEqual(configuration.file, .writable)
		XCTAssertEqual(configuration.others.map(\.name), ["port", "zeroconf", "legacy-tls", "login-timeout", "bandwidth", "tracker", "search-method",
			"events-time", "quiet-hours"])
		XCTAssertEqual(configuration.others.last?.title, "quiet-hours")
		XCTAssertEqual(configuration.others.last?.valueDescription, "22-6")
		XCTAssertEqual(configuration.others[5].valueDescription, "wiredtracker://a.example.org/Music\nwiredtracker://b.example.org/")
	}

	/// After a reconnect, the rights come before the server tells that the user is a member. That is no lost right.
	func testReconnecting() async throws {
		let session = try await logIn(), configuration = session.configuration

		configuration.load()
		try await wait { !configuration.settings.isEmpty }
		configuration.setText("Quay", for: .name)

		try server.closeConnection()
		try await wait { !session.isConnected }
		session.reconnect()
		try await wait { configuration.canLoad }
		XCTAssertEqual(configuration.text(.name), "Quay")

		configuration.load()
		try await wait { !configuration.isLoading }
		try await save(configuration)
		XCTAssertEqual(script.asked.last, "SETSETTINGS name=Quay")

		configuration.setText("Pier", for: .name)
		try setRights("read-history")
		try await wait { !configuration.canLoad }
		XCTAssertFalse(configuration.hasChanges)
	}

	/// All that is changed is sent at once, and nothing else.
	func testSaving() async throws {
		let configuration = try await load()

		configuration.setText("Quay", for: .name)
		configuration.setText("20", for: .totalUploads)
		configuration.setText("", for: .totalDownloads)
		configuration.setText(1.5.formatted(), for: .historyTime)
		configuration.setOn(true, for: .newsLimit)
		configuration.setText("7", for: .idleTime)
		configuration.setText("10", for: .idleTime)
		try await save(configuration)
		XCTAssertEqual(script.asked.last, "SETSETTINGS history-time=129600|name=Quay|news-limit=100|total-downloads=0|total-uploads=20")
		XCTAssertFalse(configuration.hasChanges)
		XCTAssertEqual(configuration.text(.name), "Quay")
		XCTAssertEqual(configuration.text(.historyTime), 1.5.formatted())
		XCTAssertFalse(configuration.isOn(.totalDownloads))
		XCTAssertTrue(configuration.changedByOthers.isEmpty)
	}

	/// The server can take something else than what was sent.
	func testAdjustedValue() async throws {
		let configuration = try await load()

		script.refusal = "0"
		configuration.setText("50", for: .pictureSize)
		try server.send("651 picture-size|2500000")
		try await wait { configuration.changedByOthers == [.pictureSize] }
		XCTAssertEqual(configuration.text(.pictureSize), "50")
		try await save(configuration)
		XCTAssertEqual(configuration.text(.pictureSize), 2.5.formatted())
		XCTAssertFalse(configuration.hasChanges)
	}

	/// The page doesn't show what the server has in place of the banner that was chosen.
	func testBannerOfOthers() async throws {
		let configuration = try await load()

		try server.send("651 banner|")
		try server.send(script.set("name", to: "Quay"))
		try await wait { configuration.text(.name) == "Quay" }
		XCTAssertTrue(configuration.changedByOthers.isEmpty)
		configuration.setBanner(banner(.red))
		try server.send("651 banner|")
		try await wait { configuration.changedByOthers == [.banner] }
		XCTAssertTrue(configuration.hasChanges)
		configuration.revert(.banner)
		XCTAssertFalse(configuration.hasChanges)
		XCTAssertTrue(configuration.changedByOthers.isEmpty)

		// This user's own is no change of somebody else.
		configuration.setBanner(banner(.blue))
		try await save(configuration)
		XCTAssertTrue(configuration.changedByOthers.isEmpty)
		XCTAssertFalse(configuration.hasChanges)
	}

	/// Once the server has read its file, the page can be used again. It asks only once for all that has changed.
	func testFileIsReadAgain() async throws {
		script.end = "0|file=changed"

		let configuration = try await load()

		XCTAssertTrue(configuration.isLocked)

		let count = script.asked.count

		script.end = "0|file=writable"

		for name in ["name", "description"] {
			try server.send(script.set(name, to: "Quay"))
		}

		try await wait { !configuration.isLocked }
		XCTAssertEqual(script.asked.count, count + 1)
		XCTAssertEqual(configuration.text(.name), "Quay")
		try server.send(script.set("name", to: "Harbor"))
		try await Task.sleep(for: .milliseconds(600))
		XCTAssertEqual(script.asked.count, count + 1)
	}

	/// The escape key only leaves a field.
	func testEscapeKey() async throws {
		let session = try await logIn(), configuration = session.configuration
		let window = openWindow(NSHostingView(rootView: ServerSettingsView(session: session, configuration: configuration)), width: 700, height: 600)

		try await wait { !configuration.settings.isEmpty && !configuration.isLoading }
		configuration.setText("Quay", for: .name)
		configuration.setText("7", for: .idleTime)
		try await Task.sleep(for: .milliseconds(200))

		let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
			context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))

		XCTAssertFalse(window.performKeyEquivalent(with: event))
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(configuration.text(.name), "Quay")
		XCTAssertEqual(configuration.text(.idleTime), "7")
	}

	/// The file is only blamed if it is the reason.
	func testFailures() async throws {
		let configuration = try await load()

		script.refusal = "500"
		configuration.setText("Quay", for: .name)
		try await save(configuration)
		XCTAssertFalse(configuration.isLocked)
		XCTAssertEqual(alerts.failure?.message, "The server could not change the settings. Its log says why.")
		alerts.dismiss()
		script.refusal = "516|setting=new-accounts-group"
		configuration.setText("Sysops", for: .newAccountsGroup)
		try await save(configuration)
		XCTAssertEqual(configuration.problem(.newAccountsGroup), "New accounts would have more rights than you, so you can't choose this.")
		XCTAssertNil(alerts.current)
		script.refusal = "500|file=unwritable"
		configuration.setText("Harbors", for: .newAccountsGroup)
		try await save(configuration)
		XCTAssertTrue(configuration.isLocked)
		XCTAssertNil(alerts.current)
	}

	/// A value from the event log is not entered at another time, and a lost right is no surprise.
	func testLoadingFails() async throws {
		let configuration = try await load()

		script.end = "500"
		configuration.restore("2592000", for: .historyTime)
		try await wait { configuration.hasFailed }
		XCTAssertNotNil(alerts.current)
		alerts.dismiss()
		script.end = "0|file=writable"
		configuration.load()
		try await wait { !configuration.isLoading }
		XCTAssertFalse(configuration.hasFailed)
		XCTAssertFalse(configuration.hasChanges)
		script.end = "516"
		configuration.load()
		try await wait { configuration.hasFailed }
		XCTAssertNil(alerts.current)
	}

	func testChangesOfOthers() async throws {
		let configuration = try await load()

		configuration.setText("My own nam", for: .name)
		try server.send(script.set("description", to: "By Mira"))
		try server.send(script.set("name", to: "Her name"))
		try await wait { configuration.changedByOthers == [.name] }
		XCTAssertEqual(configuration.text(.name), "My own nam")
		XCTAssertEqual(configuration.text(.description), "By Mira")
		configuration.revert(.name)
		XCTAssertEqual(configuration.text(.name), "Her name")
		XCTAssertFalse(configuration.hasChanges)

		// The same is found out when the settings are loaded again.
		configuration.setText("Mine", for: .name)
		_ = script.set("name", to: "Noor's")
		configuration.load()
		try await wait { configuration.changedByOthers == [.name] }
		XCTAssertEqual(configuration.text(.name), "Mine")

		// Both have typed the same.
		try server.send(script.set("name", to: "Mine"))
		try await wait { !configuration.hasChanges }
		XCTAssertTrue(configuration.changedByOthers.isEmpty)
	}

	/// The error is shown at the setting, and everything that was typed stays.
	func testRefusedValue() async throws {
		let configuration = try await load()
		let refusals = [("540|setting=new-accounts-group|file=writable", ServerSetting.Key.newAccountsGroup), ("516|setting=name", .name),
			("542|setting=name", .name)]

		configuration.setText("Nobody", for: .newAccountsGroup)
		configuration.setText("Quay", for: .name)

		var problems: Set<String> = []

		for (refusal, key) in refusals {
			script.refusal = refusal
			try await save(configuration)
			problems.insert(try XCTUnwrap(configuration.problem(key)))
			XCTAssertNil(configuration.problem(key == .name ? .newAccountsGroup : .name))
			XCTAssertEqual(configuration.text(.newAccountsGroup), "Nobody")
			XCTAssertEqual(configuration.text(.name), "Quay")
		}

		XCTAssertEqual(problems.count, 3)
		XCTAssertNil(alerts.current)
		configuration.setText("Quay 2", for: .name)
		XCTAssertNil(configuration.problem(.name))

		// Without a setting of which it is, or with one that was not sent, it is said like every other error.
		for refusal in ["541|retry=30", "542|setting=pictures"] {
			script.refusal = refusal
			try await save(configuration)
			XCTAssertEqual(configuration.entries.count, 2)
		}

		XCTAssertNotNil(alerts.current)
	}

	func testLockedFile() async throws {
		script.end = "0|file=changed"

		let configuration = try await load()

		configuration.setText("Quay", for: .name)
		XCTAssertEqual(configuration.file, .changed)
		XCTAssertFalse(configuration.canSave)

		script.end = "0|file=writable"
		configuration.load()
		try await wait { configuration.canSave }

		script.refusal = "500|file=unwritable"
		try await save(configuration)
		XCTAssertEqual(configuration.file, .unwritable)
		XCTAssertFalse(configuration.canSave)
		XCTAssertEqual(configuration.text(.name), "Quay")
		XCTAssertNil(alerts.current)
	}

	func testCheckedValues() async throws {
		let configuration = try await load()
		let wrong: [(ServerSetting.Key, String)] = [
			(.idleTime, ""), (.idleTime, "0"), (.banTime, "43201"), (.messagePictures, "17"), (.messagePictures, "1.5"), (.pictureSize, "101"),
			(.pictureSpace, "0"), (.historyTime, "a week"), (.totalUploads, "-1"), (.totalUploads, "4294967296"), (.uploadSpeed, 0.5.formatted()),
			// Nobody knows whether this is a thousand.
			(.newsLimit, 1000.formatted(.number.grouping(.automatic))), (.historySize, "1 000"),
			(.name, String(repeating: "ä", count: 101)),
		]

		for (key, text) in wrong {
			configuration.setText(text, for: key)
			XCTAssertNotNil(configuration.problem(key), "\(key) \(text)")
			XCTAssertFalse(configuration.canSave)
			configuration.revert(key)
		}

		XCTAssertFalse(configuration.hasChanges)
	}

	/// Nothing is deleted and nobody is let in without a question.
	func testQuestions() async throws {
		let configuration = try await load()
		let dangerous: [(ServerSetting.Key, ServerConfiguration.Entry)] = [
			(.historyTime, .text("6")), (.historyTime, .off), (.historySize, .text("50")), (.connectsTime, .text("24")), (.connectsTime, .text("0")),
			(.newsLimit, .text("5")), (.pictureSpace, .text("2")), (.attachments, .off), (.newAccounts, .text("open")),
		]
		let harmless: [(ServerSetting.Key, ServerConfiguration.Entry)] = [
			(.historyTime, .text("8")), (.historySize, .text("150")), (.connectsTime, .text("unlimited")), (.pictureSpace, .text("3")), (.pictureSpace, .off),
			(.pictures, .off), (.newAccounts, .text("off")), (.name, .text("x")),
		]

		for (key, entry) in dangerous {
			configuration.set(entry, for: key)
			configuration.save()
			XCTAssertEqual(configuration.question?.isEmpty, false, "\(key)")
			XCTAssertFalse(configuration.isSaving)
			configuration.question = nil
			configuration.revert()
		}

		XCTAssertEqual(script.asked, ["SETTINGS"])

		for (key, entry) in harmless {
			configuration.set(entry, for: key)
			configuration.save()
			XCTAssertNil(configuration.question, "\(key)")
			try await wait { !configuration.isSaving }
		}
	}

	func testBanner() async throws {
		let configuration = try await load()

		configuration.setBanner(banner(.systemTeal, size: NSSize(width: 2000, height: 100)))

		guard case .new(let data) = configuration.bannerChange else { return XCTFail() }

		XCTAssertLessThanOrEqual(data.count, 49152)
		XCTAssertEqual(NSImage(data: data)?.size, NSSize(width: 200, height: 32))
		XCTAssertTrue(configuration.canSave)
		try await save(configuration)
		XCTAssertEqual(script.asked.last, "SETSETTINGS banner=\(data.base64EncodedString())")
		XCTAssertEqual(configuration.bannerChange, .unchanged)
	}

	/// One with as many colors as possible is made smaller until the server takes it.
	func testLargeBanner() async throws {
		let configuration = try await load()
		let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4,
			hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 3200, bitsPerPixel: 32))
		let bytes = try XCTUnwrap(bitmap.bitmapData)

		for index in 0..<(3200 * 128) {
			bytes[index] = index % 4 == 3 ? 255 : .random(in: 0...255)
		}

		bitmap.size = NSSize(width: 200, height: 32)

		let image = NSImage(size: bitmap.size)

		image.addRepresentation(bitmap)
		configuration.setBanner(image)

		guard case .new(let data) = configuration.bannerChange else { return XCTFail() }

		XCTAssertLessThanOrEqual(data.count, 49152)
	}

	/// The page is only there with the right, which can come and go.
	func testRights() async throws {
		let session = try await logIn()

		XCTAssertTrue(session.has(.serverSettings))
		session.configuration.load()
		try await wait { !session.configuration.settings.isEmpty }
		session.configuration.setText("Quay", for: .name)

		try setRights("read-history")
		try await wait { !session.has(.serverSettings) }
		XCTAssertTrue(session.configuration.settings.isEmpty)
		XCTAssertFalse(session.configuration.hasChanges)
		try server.send("651 name|Secret")
		session.configuration.load()
		XCTAssertFalse(session.configuration.isLoading)

		try setRights("change-settings")
		try await wait { session.has(.serverSettings) }
		XCTAssertTrue(session.configuration.settings.isEmpty)
		session.configuration.load()
		try await wait { !session.configuration.settings.isEmpty }
		XCTAssertEqual(session.configuration.text(.name), "Harbor")
	}

	func testServersWithoutSettings() async throws {
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: "x1 draft=1 rights=1")

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)

		XCTAssertFalse(session.has(.serverSettings))
		XCTAssertFalse(session.configuration.canLoad)
	}

	func testManySettings() async throws {
		script.settings = (0..<1000).map { "setting-\($0)|1" }

		let configuration = try await load()

		XCTAssertEqual(configuration.settings.count, 200)
	}
}

/// The same with the server itself.
final class ServerConfigurationTests: ServerTestCase {
	private func load(_ session: Session) async throws -> ServerConfiguration {
		try await wait { session.configuration.canLoad }
		session.configuration.load()
		try await wait { !session.configuration.settings.isEmpty }

		return session.configuration
	}

	private func save(_ configuration: ServerConfiguration) async throws {
		XCTAssertTrue(configuration.canSave)
		configuration.saveAnyway()
		try await wait { !configuration.isSaving }
	}

	/// The page has a field for everything that the server can change, and shows all its values.
	func testSettings() async throws {
		let server = try await startServer(.wired, version: .extended)
		let configuration = try await load(logIn("Alex", to: server, login: "admin"))

		XCTAssertEqual(configuration.file, .writable)

		for setting in configuration.settings {
			let key = try XCTUnwrap(setting.key, setting.name)

			XCTAssertEqual(key.format == nil, setting.isFixed, setting.name)

			if let format = key.format, key != .banner {
				XCTAssertNil(format.problem(setting.entry), "\(setting.name) \(setting.value)")
				XCTAssertEqual(format.value(of: setting.entry), setting.value, setting.name)
			}
		}

		for key in ServerSetting.Key.allCases where key.format != nil {
			XCTAssertNotNil(configuration.setting(key), key.rawValue)
		}
	}

	func testChanges() async throws {
		let server = try await startServer(.wired, version: .extended)
		let session = try await logIn("Alex", to: server, login: "admin"), other = try await logIn("Noor", to: server, login: "admin")
		let configuration = try await load(session), otherConfiguration = try await load(other)

		otherConfiguration.setText("Noor's", for: .name)
		configuration.setText("Quay", for: .name)
		configuration.setText("20", for: .idleTime)
		configuration.setOn(true, for: .newsLimit)
		configuration.setText("", for: .totalUploads)
		configuration.setText("unlimited", for: .connectsTime)
		configuration.setBanner(NSImage(size: NSSize(width: 100, height: 20), flipped: false) { bounds in
			NSColor.systemTeal.setFill()
			bounds.fill()

			return true
		})
		try await save(configuration)
		XCTAssertFalse(configuration.hasChanges)
		XCTAssertEqual(configuration.setting(.name)?.value, "Quay")
		XCTAssertEqual(configuration.setting(.idleTime)?.value, "1200")
		XCTAssertEqual(configuration.setting(.newsLimit)?.value, "100")
		XCTAssertEqual(configuration.setting(.totalUploads)?.value, "0")
		XCTAssertEqual(configuration.setting(.connectsTime)?.value, "unlimited")
		try await wait { session.banner != nil && other.banner != nil }
		try await wait { otherConfiguration.changedByOthers == [.name] }
		XCTAssertEqual(otherConfiguration.text(.name), "Noor's")
		XCTAssertEqual(otherConfiguration.text(.idleTime), "20")

		configuration.removeBanner()
		try await save(configuration)
		try await wait { session.banner == nil }
		XCTAssertNil(alerts.current)
	}

	/// Nothing is changed if a single value is wrong.
	func testRefusedValues() async throws {
		let server = try await startServer(.wired, version: .extended)
		let configuration = try await load(logIn("Alex", to: server, login: "admin"))
		let name = configuration.setting(.name)

		configuration.setText("Quay", for: .name)
		configuration.setText("maybe", for: .newAccounts)
		try await save(configuration)
		XCTAssertNotNil(configuration.problem(.newAccounts))
		configuration.revert(.newAccounts)
		configuration.setText("nobody", for: .newAccountsGroup)
		try await save(configuration)
		XCTAssertEqual(configuration.problem(.newAccountsGroup), String(localized: "The server has no such group."))
		XCTAssertEqual(configuration.setting(.name), name)
		XCTAssertEqual(configuration.text(.name), "Quay")
		XCTAssertNil(alerts.current)
	}

	/// Somebody edits the file at the same time.
	func testChangedFile() async throws {
		let server = try await startServer(.wired, version: .extended)
		let configuration = try await load(logIn("Alex", to: server, login: "admin"))

		configuration.setText("Quay", for: .name)
		try await server.order("set idle-time 1800")
		try await save(configuration)
		XCTAssertEqual(configuration.file, .changed)
		XCTAssertEqual(configuration.text(.name), "Quay")
		XCTAssertNil(alerts.current)

		try await server.order("reload")
		try await wait { configuration.text(.idleTime) == "30" }
		configuration.load()
		try await wait { configuration.canSave }
		try await save(configuration)
		XCTAssertEqual(configuration.setting(.name)?.value, "Quay")
	}
}
