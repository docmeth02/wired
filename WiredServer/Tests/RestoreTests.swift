import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That a restored server is the one of the backup.
final class RestoreTests: RestoreTestCase {
	/// Everything is as it was, on another Mac and here, also for the users.
	func testRoundTrip() async throws {
		var model = try await makeServer()
		let before = try files(), port = model.config.port

		try backUp()

		for isOtherMac in [false, true] {
			if isOtherMac {
				model = try await replaceServer()
				try await start(model)
			} else {
				try await start(model)
				try await runSession("fill", model)
				model.config.name = "Changed"
				XCTAssertTrue(model.save())
			}

			let restore = try ServerRestore(url, progress: Progress())

			XCTAssertEqual(restore.contents.name, "Harbor Lights")
			XCTAssertEqual(restore.contents.counts, Backup.Counts(accounts: 2, groups: 2, bans: 1, boards: 3, posts: 4, pictures: 1))
			XCTAssertFalse(restore.contents.includesFiles)
			XCTAssertEqual(restore.contents.filesPath, Files.resolved(path("files")))

			let outcome = restore.perform(progress: Progress())

			XCTAssertEqual(outcome.errors.map { "\($0)" }, [])
			XCTAssertEqual(outcome.replaced.count, 1)
			XCTAssertTrue(WCServer.shared().isRunning())
			model.config.read()
			XCTAssertEqual(model.config.port, port)

			let found = try await look(model, password: "secret")

			XCTAssertEqual(found.chat, ["Hello", "Look"])
			XCTAssertTrue(found.ownsChat)
			XCTAssertEqual(Set(found.boards), ["News", "Open", "Hidden"])
			XCTAssertFalse(found.boardsOfGuests.contains("Hidden"))
			try await stop(model)

			var after = try files()

			if isOtherMac {
				// The shared files stay, and the folder for pictures among them belongs to another server.
				after["etc/wired.conf"] = Data(read("etc/wired.conf").replacing("= Attachments 2\n", with: "= Attachments\n").utf8)
			}

			// The server deletes the last one when it has imported the news.
			for name in before.keys where !name.hasPrefix("database") && !name.hasPrefix("files/") && name != "news.authors" {
				XCTAssertEqual(after[name], before[name], name)
			}

			XCTAssertTrue(before.keys.contains { $0.hasPrefix("pictures/") && $0 != "pictures/.wired-pictures" })
			XCTAssertEqual(try query("SELECT identity, name FROM accounts ORDER BY identity", at: path("database")),
				try query("SELECT identity, name FROM accounts ORDER BY identity", at: url.path + "/database"))
			// Clients must not take entries of then for those that they have seen since.
			XCTAssertNotEqual(try query("SELECT identifier FROM store", at: path("database")), try query("SELECT identifier FROM store", at: url.path + "/database"))
			XCTAssertEqual(try leftovers(), [])

			for name in ["users", "groups", "news", "banlist", "database", "etc/wired.conf", "etc/certificate.pem"] {
				XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path(name))[.posixPermissions] as? Int, 0o600, name)
			}

			let replaced = try XCTUnwrap(outcome.replaced.first)

			XCTAssertTrue(FileManager.default.fileExists(atPath: replaced.appending(path: "database").path))
			XCTAssertTrue(FileManager.default.fileExists(atPath: replaced.appending(path: "users").path))
		}
	}

	// MARK: - The dialogs

	/// What the user is asked and told, from the backup to the restored server.
	func testApplication() async throws {
		let model = try await makeServer()

		try write("text", to: "files/Text.txt")
		try await start(model)
		model.config.serverDescription = "Not saved yet"

		// Without a place, nothing happens.
		await model.backUp()
		XCTAssertNil(model.progress)
		XCTAssertTrue(prompter.suggestedNames.last?.hasPrefix("Harbor Lights 2") == true, "\(prompter.suggestedNames)")
		XCTAssertGreaterThan(prompter.sizesOfFiles.last ?? 0, 4)

		prompter.backupPlace = BackupPlace(url: url, includesFiles: true)
		await model.backUp()
		XCTAssertNotNil(model.operation)
		try await wait { model.progress == nil }
		XCTAssertNil(model.operation)
		XCTAssertEqual(prompter.backups, [ServerBackup.Outcome(url: url)])
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertTrue(read("etc/wired.conf").contains("Not saved yet"))

		// The user declines, first to choose one and then to restore it.
		let before = read("etc/wired.conf")

		await model.restore()
		XCTAssertNil(model.progress)
		prompter.backupToOpen = url
		await model.restore()
		try await wait { model.progress == nil }

		guard case .restore(let contents) = prompter.questions.last else { return XCTFail("\(prompter.questions)") }

		XCTAssertEqual(contents.name, "Harbor Lights")
		XCTAssertTrue(contents.includesFiles)
		XCTAssertEqual(contents.version, try Backup.serverVersion())
		XCTAssertEqual(read("etc/wired.conf"), before)
		XCTAssertEqual(prompter.restored, [])

		model.config.name = "Changed"
		prompter.agreesToRestores = true
		await model.restore()
		try await wait { model.progress == nil && self.prompter.restored.count == 1 }
		XCTAssertEqual(prompter.errors, [])
		XCTAssertEqual(model.config.name, "Harbor Lights")
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertEqual(prompter.restored.first?.count, 1)
		XCTAssertEqual(prompter.sharedPaths, [model.config.filesPath])
		XCTAssertTrue(prompter.sharedPaths[0].contains("/files 2"), "\(prompter.sharedPaths)")
		XCTAssertEqual(prompter.replaced, [])
	}

	/// A double-click in the Finder leads to the same question, also if the application was not open.
	func testOpeningInTheFinder() async throws {
		var model = try await makeServer()

		func restores() -> Int {
			prompter.questions.count { if case .restore = $0 { true } else { false } }
		}

		try backUp()
		model.open(url)
		// Whoever clicks twice is only asked once.
		model.open(url)
		try await wait { model.progress != nil }
		// Also while it is checked.
		model.open(url)
		try await wait { restores() == 1 && model.progress == nil }
		try await Task.sleep(for: .milliseconds(500))
		XCTAssertEqual(restores(), 1)
		XCTAssertEqual(model.config.name, "Harbor Lights")
		XCTAssertEqual(prompter.restored, [])

		// It waits for what is going on.
		model.config.name = "Changed"
		prompter.backupPlace = BackupPlace(url: folder.appending(path: "Other.wiredbackup"), includesFiles: false)
		await model.backUp()
		XCTAssertNotNil(model.progress)
		model.open(url)
		XCTAssertEqual(restores(), 1)
		try await wait { restores() == 2 && model.progress == nil }
		XCTAssertEqual(prompter.backups.count, 1)

		prompter.agreesToRestores = true
		model = makeModel()
		model.open(url)
		XCTAssertEqual(restores(), 2)
		model.open()
		try await wait { self.prompter.restored.count == 1 && model.progress == nil }
		XCTAssertEqual(restores(), 3)
		XCTAssertEqual(model.config.name, "Harbor Lights")

		// Something else with this name.
		let other = folder.appending(path: "Text.wiredbackup")

		try Data("text".utf8).write(to: other)
		XCTAssertEqual(prompter.errors, [])
		model.open(other)
		try await wait { self.prompter.errors.count == 1 && model.progress == nil }
		XCTAssertEqual(restores(), 3)
	}

	/// Only what is new about it.
	func testAnnouncements() async throws {
		_ = try await openModel()
		try backUp()

		func set(_ values: [String: [String]], in config: WCConfig) {
			for key in ["register", "zeroconf", "tracker"] { config.setArray(values[key] ?? [], forKey: key) }
		}

		func contents(_ settings: [String: [String]], now: [String: [String]] = [:]) throws -> ServerRestore.Contents {
			let config = try config()

			set(now, in: config)
			try config.save()
			try changeSettings { set(settings, in: $0) }

			return try ServerRestore(url, progress: Progress()).contents
		}

		let trackers = ["wiredtracker://one.example.org/Music", "wiredtracker://two.example.org:2100/"]

		for (value, isOn) in ["yes": true, "TRUE": true, "1": true, "0x1": true, "no": false, "False": false, "0": false] {
			let contents = try contents(["register": [value], "zeroconf": [value], "tracker": trackers])

			XCTAssertEqual(contents.newTrackers, isOn ? ["one.example.org", "two.example.org:2100"] : [], value)
			XCTAssertEqual(contents.isNewInLocalNetwork, isOn, value)
		}

		let all = ["register": ["yes"], "zeroconf": ["yes"], "tracker": trackers]

		XCTAssertEqual(try contents(all, now: all).newTrackers, [])
		XCTAssertFalse(try contents(all, now: all).isNewInLocalNetwork)
		XCTAssertEqual(try contents(all, now: ["register": ["yes"], "tracker": [trackers[0]]]).newTrackers, ["two.example.org:2100"])
		XCTAssertEqual(try contents(all, now: ["tracker": trackers]).newTrackers.count, 2)
		XCTAssertEqual(try contents(["tracker": trackers]).newTrackers, [])
	}

	/// The application can read neither the accounts nor the database, and still backs them up and replaces them.
	func testDamagedServer() async throws {
		let model = try await makeServer()

		try backUp()
		try write("damaged", to: "users")
		try write("damaged", to: "groups")
		model.accounts.reload()
		prompter.backupPlace = BackupPlace(url: folder.appending(path: "Damaged.wiredbackup"), includesFiles: false)
		await model.backUp()
		try await wait { model.progress == nil }
		XCTAssertEqual(prompter.backups.count, 1)

		try write("damaged", to: "database")
		prompter.backupToOpen = url
		prompter.agreesToRestores = true
		await model.restore()
		try await wait { model.progress == nil && self.prompter.restored.count == 1 }
		XCTAssertEqual(model.accounts.rows.map(\.name).sorted(), ["Members", "Moderators", "admin", "guest"])
		XCTAssertEqual(try query("PRAGMA integrity_check", at: path("database")), "ok")
		XCTAssertEqual(try String(contentsOf: XCTUnwrap(prompter.restored.first?.first).appending(path: "database"), encoding: .utf8), "damaged")
	}

	/// Saving asks for a restart, which the panel waits for.
	func testRestartBeforeBackup() async throws {
		let model = try await makeServer()

		try await start(model)
		model.config.port = String(try freePort())
		prompter.agreements = [.restartAfterChange]
		prompter.backupPlace = BackupPlace(url: url, includesFiles: false)
		await model.backUp()
		try await wait { model.progress == nil }
		XCTAssertTrue(prompter.questions.contains(.restartAfterChange))
		XCTAssertEqual(prompter.backups.count, 1)
	}

	/// The administrator had no password yet. The server only starts with one.
	func testAdministratorWithoutPassword() async throws {
		let model = try await openModel()

		try backUp()
		try await start(model)
		prompter.backupToOpen = url
		prompter.agreesToRestores = true

		let count = prompter.passwordRequests.count

		prompter.passwords = ["another"]
		await model.restore()
		try await wait { model.progress == nil && self.prompter.restored.count == 1 && model.status.isRunning }
		XCTAssertEqual(prompter.passwordRequests.count, count + 1)
		XCTAssertNil(WCServer.shared().administratorNameWithoutPassword())
	}

	// MARK: - Older servers

	/// It has no database and no pictures. Those of this server go, and the new version imports the news.
	func testOlderServer() async throws {
		let data = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_SERVER_SOURCES"], "run this with ctest") + "/Tests/Data"

		for version in ["1.4.2", "2.0-beta2"] {
			try WCLaunchAgent.shared().remove()
			try? FileManager.default.removeItem(atPath: path(""))
			try FileManager.default.copyItem(atPath: data + "/" + version, toPath: path(""))
			WCSettings.shared().reload()

			let old = try files()

			try backUp()
			try manipulate { list, _ in list["version"] = "2.0" }
			_ = try await replaceServer()

			let model = try await openModel()

			try await start(model)
			try await runSession("fill", model)
			try await stop(model)

			let port = model.config.port, contents = try ServerRestore(url, progress: Progress()).contents

			XCTAssertEqual(contents.counts.boards, nil)
			XCTAssertEqual(contents.counts.accounts, version == "1.4.2" ? 3 : 2)
			_ = try restore()

			let new = try files()

			XCTAssertNil(new["database"])
			XCTAssertFalse(new.keys.contains { $0.hasPrefix("pictures/") })

			for name in ["users", "groups", "news", "banlist"] {
				XCTAssertEqual(new[name], old[name], name)
			}

			let config = try config()

			config.setString(port, forKey: "port")
			config.setString("127.0.0.1", forKey: "address")
			config.setString("no", forKey: "zeroconf")
			config.setString("", forKey: "tracker")
			try config.save()

			let restored = makeModel()

			restored.open()
			try await start(restored)
			_ = try await pid()
			try await stop(restored)
			XCTAssertEqual(try query("SELECT COUNT(*) FROM boards WHERE NOT deleted", at: path("database")), "1")
			try FileManager.default.removeItem(at: url)
		}
	}
}
