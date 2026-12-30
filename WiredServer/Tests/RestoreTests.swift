import CryptoKit
import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That a restored server is the one of the backup, that nothing is lost, and that a backup can't do any harm.
final class RestoreTests: ServerAppTestCase {
	private var url: URL { folder.appending(path: "Test.wiredbackup") }

	@discardableResult
	private func backUp(includesFiles: Bool = false) throws -> URL {
		try ServerBackup(url: url, includesFiles: includesFiles, progress: Progress()).write().url
	}

	private func restore(line: UInt = #line) throws -> FileExchange.Outcome {
		let outcome = try ServerRestore(url, progress: Progress()).perform(progress: Progress())

		XCTAssertEqual(outcome.errors.map { "\($0)" }, [], line: line)
		XCTAssertFalse(outcome.isStuck, line: line)

		return outcome
	}

	/// The server writes its number when it is ready, some time after it was started.
	private func pid() async throws -> String {
		try await wait { !self.read("wired.pid").isEmpty }

		return read("wired.pid")
	}

	/// Changes the list of the backup, whose checksums are right again afterwards.
	private func manipulate(_ change: (inout [String: Any], inout [[String: Any]]) throws -> Void = { _, _ in }) throws {
		let path = url.appending(path: "Backup.plist")
		var list = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: path), format: nil) as? [String: Any])
		var files = try XCTUnwrap(list["files"] as? [[String: Any]])

		for index in files.indices where files[index]["size"] != nil {
			guard let name = files[index]["path"] as? String, let data = try? Data(contentsOf: url.appending(path: name)) else { continue }

			files[index]["size"] = data.count
			files[index]["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
		}

		try change(&list, &files)
		list["files"] = files
		try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0).write(to: path)
	}

	private func changeSettings(ofBackup change: (WCConfig) -> Void) throws {
		let config = try WCConfig(contentsOfFile: url.path + "/wired.conf")

		change(config)
		try config.save()
		try manipulate()
	}

	private func config() throws -> WCConfig {
		try WCConfig(contentsOfFile: path("etc/wired.conf"))
	}

	/// Without what a running server changes at any moment, and what an exchange leaves.
	private func files() throws -> [String: Data] {
		try contents().filter { !$0.key.hasPrefix("Replaced Files/") && !["wired.pid", "wired.status", "wired.log", "files.index"].contains($0.key) }
	}

	private func leftovers() throws -> [String] {
		try FileManager.default.subpathsOfDirectory(atPath: folder.path)
			.filter { $0.contains(/\.(new|unused|prepared|unfinished|replaced|incomplete)/) }
	}

	private func expectRefusal(_ reason: String = "The backup is damaged", line: UInt = #line) throws {
		let before = try contents(), names = try FileManager.default.subpathsOfDirectory(atPath: folder.path)

		XCTAssertThrowsError(try ServerRestore(url, progress: Progress()), line: line) {
			XCTAssertEqual($0.localizedDescription, reason, "\($0)", line: line)
		}
		XCTAssertEqual(try contents(), before, line: line)
		XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: folder.path), names, line: line)
	}

	/// A server that was in use, and is stopped again. Everything about it differs from a new one.
	private func makeServer() async throws -> ServerModel {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try await stop(model)
		model.config.name = "Harbor Lights"
		model.config.setBanner(NSImage(systemSymbolName: "star", accessibilityDescription: nil)!)
		XCTAssertTrue(model.save())
		try write("# A comment\n10.1.2.3\n", to: "banlist")
		try write("old news", to: "news.original")
		try write("old authors", to: "news.authors")

		return model
	}

	/// Another server in its place, as on a new Mac.
	private func replaceServer() async throws -> ServerModel {
		try WCLaunchAgent.shared().remove()
		try FileManager.default.removeItem(atPath: path(""))
		WCSettings.shared().reload()

		return try await openModel()
	}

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

	/// At every step of the exchange. The server is always one of the two, completely.
	func testInterruption() async throws {
		_ = try await makeServer()
		try backUp(includesFiles: true)
		_ = try await replaceServer()
		try write("10.9.9.9\n", to: "banlist")
		try write("other news", to: "news.original")
		try write("wal", to: "database.old")

		let before = try files()
		let restore = try ServerRestore(url, progress: Progress())
		var steps = 0, isComplete = false

		while !isComplete {
			let unfinishedFolder = try FileExchange.createFolder()
			let items = try restore.prepare(in: unfinishedFolder, FileCopier(progress: Progress()))
			let moves = try restore.move(items, of: ServerFiles(), in: unfinishedFolder)

			for move in moves.prefix(steps) {
				try FileExchange.carryOut(move, in: unfinishedFolder)
			}

			isComplete = steps >= moves.count

			let model = makeModel()

			model.open()
			try await wait { model.isLoaded }

			let after = try files().filter { !$0.key.contains(".unused") }

			XCTAssertEqual(after.keys.sorted(), before.keys.sorted(), "\(steps)")
			XCTAssertEqual(after, before, "\(steps)")
			XCTAssertEqual(prompter.recoveries.count, steps + 1)

			for url in prompter.recoveries.last ?? [] {
				try FileManager.default.removeItem(at: url)
			}

			XCTAssertEqual(try leftovers(), [], "\(steps)")
			steps += 1
		}

		XCTAssertGreaterThan(steps, 10)

		// Before anything has moved, also in the middle of a copy.
		let folder = try FileExchange.createFolder(.prepared)

		_ = try restore.prepare(in: folder, FileCopier(progress: Progress()))

		let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: path("")).first { $0.hasPrefix("files ") && $0.hasSuffix(".new") })

		XCTAssertEqual(chmod(path(copy + "/Uploads"), 0o500), 0)
		makeModel().open()
		try await wait { !FileExchange.isUnfinished }
		XCTAssertEqual(try files(), before)
		XCTAssertEqual(try leftovers(), [])

		_ = try self.restore()

		let after = try files()

		XCTAssertEqual(after["news.original"], Data("old news".utf8))
		XCTAssertNil(after["database.old"])
		XCTAssertNotEqual(after["users"], before["users"])
	}

	/// The application was killed while the copies were made. The server has not noticed anything.
	func testInterruptionOfCopying() async throws {
		let model = try await makeServer()

		try backUp()
		try await start(model)

		let pid = try await pid()
		let unfinishedFolder = try FileExchange.createFolder(.prepared)

		let items = try ServerRestore(url, progress: Progress()).prepare(in: unfinishedFolder, FileCopier(progress: Progress()))
		let database = try XCTUnwrap(items.first { $0.path == path("database") }?.newPath)

		// What the server was still doing with the copy.
		try Data("log".utf8).write(to: URL(filePath: database + "-wal"))

		let list = unfinishedFolder.appending(path: "Moved Files.plist")

		try String(contentsOf: list, encoding: .utf8).replacing(/<key>wasRunning<\/key>\s*<false\/>/, with: "<key>wasRunning</key><true/>")
			.write(to: list, atomically: true, encoding: .utf8)

		let newModel = makeModel()

		newModel.open()
		try await wait { newModel.isLoaded }
		XCTAssertEqual(prompter.errors, [])
		XCTAssertEqual(prompter.recoveries, [[]])
		XCTAssertEqual(read("wired.pid"), pid)
		XCTAssertEqual(try leftovers(), [])
	}

	/// The application was killed when everything was in its place, and the server not started yet.
	func testInterruptionBeforeStart() async throws {
		let model = try await makeServer(), users = read("users")

		try backUp()
		try write(users + "mira:::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1\n", to: "users")
		try await start(model)

		let replaced = try XCTUnwrap(restore().replaced.first)

		try await stop(model)
		try FileManager.default.moveItem(at: replaced, to: replaced.appendingPathExtension("replaced"))

		let newModel = makeModel()

		newModel.open()
		try await wait { newModel.isLoaded && newModel.status.isRunning }
		XCTAssertEqual(read("users"), users)
		XCTAssertEqual(prompter.restored, [[replaced]])
		XCTAssertEqual(prompter.recoveries, [])
		XCTAssertTrue(try String(contentsOf: replaced.appending(path: "users"), encoding: .utf8).contains("mira:"))

		let found = try await look(newModel, password: "secret")

		XCTAssertEqual(found.chat, ["Hello", "Look"])
	}

	/// While the copies are made, the server is not disturbed.
	func testCancelling() async throws {
		let model = try await makeServer()

		for index in 0..<100 {
			try Data(count: 100_000).write(to: URL(filePath: path("files/\(index)")))
		}

		try backUp(includesFiles: true)
		try await start(model)

		let pid = try await pid(), before = try contents(of: path("files"))
		let restore = try ServerRestore(url, progress: Progress())

		for limit in [0, 100_000, 5_000_000] as [Int64] {
			let progress = Progress()
			let observation = progress.observe(\.completedUnitCount) { progress, _ in
				if progress.completedUnitCount > limit { progress.cancel() }
			}
			let outcome = restore.perform(progress: progress)

			observation.invalidate()
			XCTAssertEqual(outcome.errors.count, 1)
			XCTAssertTrue(outcome.errors.first is CancellationError, "\(outcome.errors)")
			XCTAssertTrue(outcome.replaced.isEmpty)
			XCTAssertEqual(read("wired.pid"), pid)
			XCTAssertEqual(try leftovers(), [])
			XCTAssertEqual(try contents(of: path("files")), before)
			XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("Replaced Files")), [])
		}

		XCTAssertTrue(WCServer.shared().isRunning())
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

	/// Quitting cancels what can take long, and waits until everything is cleaned up.
	func testQuitting() async throws {
		let model = try await makeServer()
		var isFinished = false

		for index in 0..<100 {
			try Data(count: 1_000_000).write(to: URL(filePath: path("files/\(index)")))
		}

		model.finishQuitting = { isFinished = true }
		prompter.backupPlace = BackupPlace(url: url, includesFiles: true)
		await model.backUp()

		guard case .later = model.mayQuit() else { return XCTFail("does not wait") }

		try await wait { isFinished }
		XCTAssertEqual(prompter.backups, [])
		XCTAssertEqual(prompter.errors, [])
		XCTAssertFalse(Files.exists(url.path))
		XCTAssertEqual(try leftovers(), [])
	}

	/// The application was killed before it could tell that the server is restored, or when it was in the middle of it.
	func testMessagesAfterInterruption() async throws {
		_ = try await makeServer()

		let parent = path("Replaced Files")

		for name in ["prepared", "unfinished", "replaced"] {
			let outcome = FileExchange.perform(isRestore: true) { _ in [] } _: { _, _ in [] }

			XCTAssertEqual(outcome.errors.count, 0)
			try FileManager.default.moveItem(at: XCTUnwrap(outcome.replaced.first), to: URL(filePath: parent + "/2027-01-04 20.15.00." + name))

			let model = makeModel()

			model.open()
			try await wait { model.isLoaded }
			XCTAssertFalse(FileExchange.isUnfinished)
		}

		XCTAssertEqual(prompter.recoveredRestores, 2)
		XCTAssertEqual(prompter.recoveries.count, 2)
		XCTAssertEqual(prompter.restored.count, 1)
		XCTAssertEqual(prompter.replaced, [])
	}

	// MARK: - Damaged backups

	func testDamage() async throws {
		_ = try await makeServer()
		try write("text", to: "files/Text.txt")
		try backUp(includesFiles: true)
		_ = try await replaceServer()

		let original = folder.appending(path: "Original.wiredbackup"), files = FileManager.default

		try files.copyItem(at: url, to: original)

		func attempt(_ reason: String = "The backup is damaged", line: UInt = #line, _ damage: () throws -> Void) throws {
			try? files.removeItem(at: url)
			try files.copyItem(at: original, to: url)
			try damage()
			try expectRefusal(reason, line: line)
		}

		func edit(_ name: String, _ change: (inout Data) -> Void) throws {
			var data = try Data(contentsOf: url.appending(path: name))

			change(&data)
			try data.write(to: url.appending(path: name))
		}

		func change(_ role: String, _ key: String, _ value: Any?) throws {
			try manipulate { _, files in
				files[try XCTUnwrap(files.firstIndex { $0["role"] as? String == role })][key] = value
			}
		}

		for name in ["users", "wired.conf", "database", "certificate.pem", "pictures/.wired-pictures"] {
			try attempt { try edit(name) { $0.removeLast() } }
			try attempt { try edit(name) { $0[$0.count / 2] ^= 1 } }
			try attempt { try files.removeItem(at: url.appending(path: name)) }
		}

		try attempt { try edit("files/Text.txt") { $0.removeLast() } }
		try attempt { try files.removeItem(at: url.appending(path: "files/Text.txt")) }

		// A link would give away files of this Mac, or lead to others that are written to.
		try attempt {
			try files.moveItem(at: url.appending(path: "users"), to: folder.appending(path: "users"))
			try files.createSymbolicLink(at: url.appending(path: "users"), withDestinationURL: folder.appending(path: "users"))
		}
		try? files.removeItem(at: folder.appending(path: "users"))
		try attempt {
			try files.moveItem(at: url.appending(path: "pictures"), to: folder.appending(path: "pictures"))
			try files.createSymbolicLink(at: url.appending(path: "pictures"), withDestinationURL: folder.appending(path: "pictures"))
		}
		try? files.removeItem(at: folder.appending(path: "pictures"))
		try attempt {
			try files.removeItem(at: url.appending(path: "files/Uploads"))
			try files.createSymbolicLink(at: url.appending(path: "files/Uploads"), withDestinationURL: folder)
		}
		try attempt {
			try files.removeItem(at: url.appending(path: "users"))
			XCTAssertEqual(mkfifo(url.path + "/users", 0o600), 0)
		}

		// Paths that lead elsewhere, and lists that no backup has.
		for (role, path) in [("users", "../users"), ("users", "/etc/passwd"), ("users", "groups"), ("news", "users"), ("banner", "banner/../x"),
			("banner", "banner.p/ng"), ("pictures", "pictures/../../x"), ("pictures", "pictures/a/b"), ("pictures", "users"),
			("files", "files/../x"), ("files", "files/%2E%2E/x"), ("files", "users"), ("files", "files/No/Text.txt")] {
			try attempt { try change(role, "path", path) }
		}

		for (role, key, value) in [("users", "role", "programs"), ("users", "size", nil), ("users", "sha256", nil), ("users", "size", -1), ("files", "size", 1),
			("users", "size", UInt64.max / 2), ("files", "sha256", "x")] as [(String, String, Any?)] {
			try attempt { try change(role, key, value) }
		}

		try attempt { try manipulate { _, files in files.append(files[0]) } }
		try attempt { try manipulate { _, files in files.removeAll { $0["role"] as? String == "users" } } }
		try attempt { try manipulate { _, files in files.removeAll { $0["role"] as? String == "settings" } } }
		try attempt { try manipulate { _, files in files.removeAll { $0["role"] as? String == "database" } } }
		try attempt { try manipulate { list, _ in list["name"] = nil } }
		try attempt { try manipulate { _, files in files.removeAll { ($0["path"] as? String)?.hasSuffix(".wired-pictures") == true } } }

		try attempt("The backup is from a newer version of Wired Classic Server") { try manipulate { list, _ in list["format"] = 2 } }
		try attempt("The backup is from a newer version of Wired Classic Server") { try manipulate { list, _ in list["version"] = "99.1" } }
		try attempt("“Test.wiredbackup” is not a backup of Wired Classic Server") { try edit("Backup.plist") { $0.removeLast($0.count / 2) } }
		try attempt("“Test.wiredbackup” is not a backup of Wired Classic Server") { try files.removeItem(at: url.appending(path: "Backup.plist")) }

		// The list may be right, and the files not.
		try attempt("The settings in the backup can’t be used") { try Data("port = 2000000\n".utf8).write(to: url.appending(path: "wired.conf")); try manipulate() }
		try attempt("The settings in the backup can’t be used") { try Data("port = 4000\nusers\n = =\nidle time = x y\nunknown thing = 1\nbanlist {\n".utf8).write(to: url.appending(path: "wired.conf")); try manipulate() }
		try attempt("The database can’t be used") { try Data("no database".utf8).write(to: url.appending(path: "database")); try manipulate() }
		try attempt("The database can’t be used") {
			try edit("database") { for index in 4096..<$0.count where index % 3 == 0 { $0[index] = 0 } }
			try manipulate()
		}
		try attempt("The database can’t be used") {
			let process = try Process.run(URL(filePath: "/usr/bin/sqlite3"), arguments: [url.path + "/database", "PRAGMA user_version = 99"])

			process.waitUntilExit()
			try manipulate()
		}
	}

	/// They are neither counted nor read, whatever they are.
	func testFilesThatAreNotInTheList() async throws {
		_ = try await makeServer()
		try backUp()
		try manipulate { _, files in files.removeAll { ["groups", "banlist"].contains($0["role"] as? String) } }
		try FileManager.default.removeItem(at: url.appending(path: "groups"))
		XCTAssertEqual(mkfifo(url.path + "/groups", 0o600), 0)

		let contents = try ServerRestore(url, progress: Progress()).contents

		XCTAssertEqual(contents.counts.groups, 0)
		XCTAssertEqual(contents.counts.bans, 0)
		_ = try restore()
		XCTAssertFalse(Files.exists(path("groups")))
		XCTAssertFalse(Files.exists(path("banlist")))
	}

	/// Shared files are only compared while they are copied, and nothing has changed until then.
	func testDamagedSharedFile() async throws {
		let model = try await makeServer()

		try write("text", to: "files/Text.txt")
		try backUp(includesFiles: true)
		try Data("TEXT".utf8).write(to: url.appending(path: "files/Text.txt"))
		try await start(model)

		let pid = try await pid(), users = read("users")
		let outcome = try ServerRestore(url, progress: Progress()).perform(progress: Progress())

		XCTAssertEqual(outcome.errors.map(\.localizedDescription), ["The backup is damaged"])
		XCTAssertEqual(read("wired.pid"), pid)
		XCTAssertEqual(read("users"), users)
		XCTAssertEqual(try leftovers(), [])
	}

	// MARK: - Other places

	/// The files go into the data folder, and the user and the group are those of this Mac.
	func testSettingsOfAnotherMac() async throws {
		let model = try await makeServer(), before = try files()

		try backUp()
		try changeSettings { config in
			config.setString("/Users/other/Library/Application Support/Wired Server/users", forKey: "users")
			config.setString("other groups", forKey: "groups")
			config.setString("missing/news", forKey: "news")
			config.setString("/Users/other/database", forKey: "database")
			config.setString("/Users/other/certificate.pem", forKey: "certificate")
			config.setString("/Users/other/star.png", forKey: "banner")
			config.setString("/var/run/other.pid", forKey: "pid")
			config.setString("/Users/other/Files", forKey: "files")
			config.setString("nobody-at-all", forKey: "user")
			config.setString("no-group-at-all", forKey: "group")
		}

		let outcome = try restore(), config = try config()

		for (key, value) in ["users": "users", "groups": "other groups", "news": "news", "database": "database", "certificate": "etc/certificate.pem",
			"pid": "wired.pid", "files": "files", "user": NSUserName(), "name": "Harbor Lights"] {
			XCTAssertEqual(config.string(forKey: key), value, key)
		}

		XCTAssertEqual(read("users").data(using: .utf8), before["users"])
		XCTAssertEqual(read("other groups").data(using: .utf8), before["groups"])
		XCTAssertFalse(FileManager.default.fileExists(atPath: path("groups")))
		XCTAssertTrue(try String(config.string(forKey: "banner")).wholeMatch(of: /banner-\d+\.png/) != nil && files().keys.contains(config.string(forKey: "banner")))
		XCTAssertEqual(try files().keys.count { $0.hasPrefix("banner-") }, 1)
		XCTAssertEqual(outcome.replaced.count, 1)
		model.config.read()
		try await start(model)
		_ = try await look(model, password: "secret")
	}

	/// Settings that would replace, share or overwrite something else.
	func testHarmfulSettings() async throws {
		_ = try await makeServer()
		try backUp()
		_ = try await replaceServer()

		let secret = folder.appending(path: "Secret")

		try Data("secret".utf8).write(to: secret)
		try FileManager.default.createDirectory(atPath: path("Folder"), withIntermediateDirectories: true)
		try write("text", to: "Folder/Text.txt")
		try FileManager.default.createSymbolicLink(atPath: path("Link"), withDestinationPath: folder.path)
		try changeSettings { config in
			config.setString("etc/wired.conf", forKey: "users")
			config.setString("../Secret", forKey: "groups")
			config.setString("Link/Secret", forKey: "news")
			config.setString("users", forKey: "banlist")
			config.setString("banlist/x", forKey: "certificate")
			config.setString("Folder", forKey: "picture folder")
			config.setString("Replaced Files/database", forKey: "database")
			config.setString(secret.path, forKey: "status")
			config.setString("users", forKey: "pid")
			config.setString("database-wal", forKey: "index")
			config.setString(".", forKey: "files")
		}
		_ = try restore()

		let config = try config()

		for (key, value) in ["users": "users", "groups": "groups", "news": "news", "banlist": "banlist", "certificate": "etc/certificate.pem",
			"picture folder": "pictures", "database": "database", "status": "wired.status", "pid": "wired.pid", "index": "files.index", "files": "files"] {
			XCTAssertEqual(config.string(forKey: key), value, key)
		}

		XCTAssertEqual(try String(contentsOf: secret, encoding: .utf8), "secret")
		XCTAssertEqual(read("Folder/Text.txt"), "text")

		for path in ["etc", "..", folder.path, "database", "Replaced Files"] {
			try changeSettings { $0.setString(path, forKey: "files") }
			XCTAssertEqual(try ServerRestore(url, progress: Progress()).contents.filesPath, Files.resolved(self.path("files")), path)
		}
	}

	/// What the settings lead to on another volume is replaced there only if this server uses it already.
	func testLinks() async throws {
		_ = try await makeServer()
		try backUp()

		let other = folder.appending(path: "Other"), users = read("users")

		try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

		for name in ["users", "etc/certificate.pem"] {
			let file = other.appending(path: (name as NSString).lastPathComponent)

			try FileManager.default.moveItem(atPath: path(name), toPath: file.path)
			try FileManager.default.createSymbolicLink(atPath: path(name), withDestinationPath: file.path)
		}

		try "changed".write(to: other.appending(path: "users"), atomically: false, encoding: .utf8)
		try "for others too".write(to: other.appending(path: "certificate.pem"), atomically: false, encoding: .utf8)
		_ = try restore()
		XCTAssertEqual(try String(contentsOf: other.appending(path: "users"), encoding: .utf8), users)
		XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path("users")), other.path + "/users")
		XCTAssertEqual(try String(contentsOf: other.appending(path: "certificate.pem"), encoding: .utf8), "for others too")
		XCTAssertEqual(try config().string(forKey: "certificate"), "etc/certificate.pem 2")
	}

	// MARK: - Shared files

	func testSharedFiles() async throws {
		let model = try await makeServer()

		try write("text", to: "files/Text.txt")
		try backUp(includesFiles: true)

		// There are files already: these stay, and the others go beside them.
		try write("newer", to: "files/Text.txt")

		let before = try contents(of: path("files"))
		var outcome = try restore(), filesPath: String = try config().string(forKey: "files")

		XCTAssertNotNil(filesPath.wholeMatch(of: /files \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d/), filesPath)
		XCTAssertEqual(try contents(of: path("files")), before)
		XCTAssertEqual(read(filesPath + "/Text.txt"), "text")
		model.config.read()
		try await start(model)
		_ = try await look(model, password: "secret")
		try await stop(model)
		// The server knows its folder for pictures again.
		XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path(filesPath)).filter { $0.hasPrefix("Attachments") }, ["Attachments"])

		// The server of the backup shares a free folder.
		_ = try await replaceServer()
		outcome = try restore()
		XCTAssertEqual(try config().string(forKey: "files"), "files")
		XCTAssertEqual(read("files/Text.txt"), "text")
		XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: XCTUnwrap(outcome.replaced.first).path + "/files").sorted(), ["Drop Box", "Uploads"])

		// Something else, which may be gone or not.
		let music = folder.appending(path: "Music")

		try changeSettings { $0.setString(music.path, forKey: "files") }
		XCTAssertNotNil(try URL(filePath: ServerRestore(url, progress: Progress()).contents.filesPath).lastPathComponent.wholeMatch(of: /files \d{4}-.*/))
	}

	/// Only a folder that could be one of documents gets files from a backup.
	func testPlacesOfSharedFiles() async throws {
		_ = try await openModel()

		let server = try ServerFiles(), standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: "etc/wired.conf"))
		let folders = SharedFolders(server: server, standard: standard), home = NSHomeDirectory(), current = Files.resolved(path("files"))

		func place(_ path: String, includesFiles: Bool = true) -> String {
			standard.setString(path, forKey: "files")

			return folders.path(for: standard, includesFiles: includesFiles)
		}

		try write("text", to: "files/Text.txt")

		for path in [home + "/Library/LaunchAgents/x", home + "/.ssh", home + "/.config/x", "/etc/x", "/", home, "/Volumes/None-\(UUID().uuidString)/x", "etc", "users"] {
			XCTAssertTrue(place(path).hasPrefix(current + " 2"), "\(path): \(place(path))")
			XCTAssertFalse(Files.exists(place(path)))
		}

		let name = "WiredServerTest-\(UUID().uuidString)"

		XCTAssertEqual(place(home + "/" + name), Files.resolved(home) + "/" + name)
		XCTAssertEqual(place("other"), Files.resolved(path("other")))
		XCTAssertEqual(place("/Users/Shared", includesFiles: false), current)
		XCTAssertEqual(place("other", includesFiles: false), current)
		try FileManager.default.createDirectory(atPath: path("other"), withIntermediateDirectories: false)
		XCTAssertEqual(place("other", includesFiles: false), Files.resolved(path("other")))

		for path in ["/", "/usr/share", "/etc", "/Applications", home, home + "/Library", home + "/.ssh", "etc", "."] {
			XCTAssertEqual(place(path, includesFiles: false), current, path)
		}

		XCTAssertEqual(place(folder.path, includesFiles: false), current)

		// This server has its accounts where the other one had its files.
		try FileManager.default.createDirectory(atPath: path("private"), withIntermediateDirectories: false)

		let config = try config()

		config.setString("private/users", forKey: "users")
		try config.save()
		standard.setString("private", forKey: "files")
		XCTAssertEqual(try SharedFolders(server: ServerFiles(), standard: WCConfig(contentsOfFile: WCInstaller.path(ofDefault: "etc/wired.conf")))
			.path(for: standard, includesFiles: false), current)
	}

	func testFreeFolders() throws {
		let shared = folder.appending(path: "Shared"), files = FileManager.default

		XCTAssertTrue(SharedFolders.isFree(shared.path))

		for name in ["Uploads/.wired", "Attachments/.wired"] {
			try files.createDirectory(at: shared.appending(path: name), withIntermediateDirectories: true)
		}

		try Data().write(to: shared.appending(path: ".DS_Store"))
		try Data().write(to: shared.appending(path: "Uploads/.wired/type"))
		XCTAssertTrue(SharedFolders.isFree(shared.path))

		for name in ["Text.txt", ".hidden", "Uploads/Text.txt", "Attachments/2027-01/1.png", ".wired/comments", "Folder/x"] {
			let file = shared.appending(path: name), existed = Files.exists(file.deletingLastPathComponent().path)

			try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			try Data().write(to: file)
			XCTAssertFalse(SharedFolders.isFree(shared.path), name)
			try files.removeItem(at: existed ? file : file.deletingLastPathComponent())
			XCTAssertTrue(SharedFolders.isFree(shared.path), name)
		}
	}

	/// The files that were put there while the copies were made stay.
	func testSharedFolderThatIsNotEmptyAnyMore() async throws {
		_ = try await makeServer()
		try backUp(includesFiles: true)
		_ = try await replaceServer()

		let restore = try ServerRestore(url, progress: Progress()), before = read("users"), file = path("files/Text.txt")

		for isCopying in [false, true] {
			let progress = Progress()
			let observation = progress.observe(\.completedUnitCount) { progress, _ in
				if isCopying, progress.completedUnitCount == progress.totalUnitCount {
					try? "new".write(toFile: file, atomically: false, encoding: .utf8)
				}
			}

			if !isCopying { try write("new", to: "files/Text.txt") }

			let outcome = restore.perform(progress: progress)

			observation.invalidate()
			XCTAssertEqual(progress.completedUnitCount == progress.totalUnitCount, isCopying)
			XCTAssertEqual(outcome.errors.map(\.localizedDescription), ["The folder “\(Files.resolved(path("files")))” is not empty any more"])
			XCTAssertEqual(read("files/Text.txt"), "new")
			XCTAssertEqual(read("users"), before)
			XCTAssertEqual(try leftovers(), [])
			try FileManager.default.removeItem(atPath: file)
		}
	}

	func testOtherVolume() async throws {
		_ = try await makeServer()
		try write("text", to: "files/Text.txt")
		try backUp(includesFiles: true)

		let image = folder.appending(path: "Volume.dmg").path, volume = folder.appending(path: "Volume")

		try hdiutil("create", "-size", "20m", "-fs", "HFS+", "-volname", "Wired Test", image)
		try hdiutil("attach", image, "-nobrowse", "-mountpoint", volume.path)

		defer { try? hdiutil("detach", volume.path, "-force") }

		// This server shares the whole volume, whose place can't be taken.
		let config = try config()

		config.setString(volume.path, forKey: "files")
		try config.save()
		try changeSettings { $0.setString("/Users/other/Files", forKey: "files") }
		_ = try restore()
		XCTAssertEqual(try self.config().string(forKey: "files"), Files.resolved(volume.path) + "/files")
		XCTAssertEqual(try String(contentsOf: volume.appending(path: "files/Text.txt"), encoding: .utf8), "text")

		try Data(count: 30_000_000).write(to: url.appending(path: "files/Text.txt"))
		try manipulate()
		XCTAssertThrowsError(try ServerRestore(url, progress: Progress())) {
			XCTAssertTrue($0.localizedDescription.hasPrefix("There is not enough space"), $0.localizedDescription)
		}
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
