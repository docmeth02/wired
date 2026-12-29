import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// What a reset replaces, what it keeps, and that nothing is lost.
final class ResetTests: ServerAppTestCase {
	/// What `session.py` finds.
	private struct Found: Decodable, Equatable {
		var chat: [String]
		var ownsChat: Bool
		var boards: [String]
		var boardsOfGuests: [String]
	}

	private static let noPassword = "admin:::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1"

	@discardableResult
	private func runSession(_ action: String, _ model: ServerModel, password: String = "secret", line: UInt = #line) async throws -> Data {
		let environment = ProcessInfo.processInfo.environment
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(filePath: try XCTUnwrap(environment["PYTHON"], "run this with ctest"))
		process.arguments = [try XCTUnwrap(environment["WIRED_SERVER_SOURCES"]) + "/Tests/session.py", model.config.port, password, action]
		process.standardOutput = output
		try process.run()
		try await wait { !process.isRunning }
		XCTAssertEqual(process.terminationStatus, 0, line: line)

		return output.fileHandleForReading.availableData
	}

	private func look(_ model: ServerModel, password: String = "new password", line: UInt = #line) async throws -> Found {
		try JSONDecoder().decode(Found.self, from: await runSession("look", model, password: password, line: line))
	}

	private func reset(_ model: ServerModel, _ kind: ServerReset.Kind) async throws -> ServerReset.Contents {
		let count = prompter.questions.count

		prompter.agreesToResets = true

		if kind != .settings {
			prompter.passwords = ["new password"]
		}

		model.reset(kind)
		try await wait { model.progress == nil }

		guard prompter.questions.count == count + 1, case .reset(kind, let contents) = prompter.questions.last else {
			XCTFail("not asked: \(prompter.questions), \(prompter.errors)")

			return ServerReset.Contents()
		}

		return contents
	}

	private func stop(_ model: ServerModel) async throws {
		model.startOrStop()
		try await wait { model.progress == nil && !model.status.isRunning }
	}

	/// The folder with what was replaced last.
	private func replacedFolder(line: UInt = #line) throws -> URL {
		let url = try XCTUnwrap(prompter.replaced.last?.first, "\(prompter.errors)", line: line)
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

		XCTAssertEqual(url.deletingLastPathComponent().path, path("Replaced Files"), line: line)
		XCTAssertNotNil(url.lastPathComponent.wholeMatch(of: /\d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d( \d+)?/), url.path, line: line)
		XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700, line: line)

		return url
	}

	private func identity(of name: String, in file: String) -> String? {
		file.split(separator: "\n").first { $0.hasPrefix(name + ":") }?.split(separator: ":").first { $0.hasPrefix("id=") }.map(String.init)
	}

	private func query(_ statement: String, at path: String) throws -> String {
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(filePath: "/usr/bin/sqlite3")
		process.arguments = ["file:\(path.replacing(" ", with: "%20"))?immutable=1", statement]
		process.standardOutput = output
		try process.run()
		process.waitUntilExit()
		XCTAssertEqual(process.terminationStatus, 0)

		return String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .newlines)
	}

	/// The administrator has lost the password and the privileges. The server runs meanwhile.
	func testAccounts() async throws {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try write(read("users").replacing(/(?m)^admin:.*?(:id=[^:\n]*)?$/) { "admin:lost::0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0::\($0.1?.dropFirst() ?? "")" }
			+ "mira:::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1\n", to: "users")
		XCTAssertTrue(WCServer.shared().isRunning())

		let before = try contents()
		let oldUsers = read("users"), oldGroups = read("groups")
		let files = try contents(of: path("files"))

		XCTAssertNotNil(identity(of: "admin", in: oldUsers))
		// Not saved yet, and it has nothing to do with the accounts.
		model.config.name = "Harbor Lights"

		let numbers = try await reset(model, .accounts)

		XCTAssertEqual(numbers.accounts, 3)
		XCTAssertEqual(numbers.groups, 2)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertEqual(model.config.name, "Harbor Lights")
		XCTAssertEqual(model.accounts.rows.map(\.name).sorted(), ["Members", "Moderators", "admin", "guest"])

		// The entries still belong to the administrator, and the board is still closed for guests.
		let found = try await look(model)

		XCTAssertEqual(found.chat, ["Hello", "Look"])
		XCTAssertTrue(found.ownsChat)
		XCTAssertEqual(Set(found.boards), ["News", "Open", "Hidden"])
		XCTAssertTrue(found.boardsOfGuests.contains("Open"))
		XCTAssertFalse(found.boardsOfGuests.contains("Hidden"))

		for name in ["admin", "guest"] {
			XCTAssertEqual(identity(of: name, in: read("users")), identity(of: name, in: oldUsers), name)
		}

		let replaced = try replacedFolder()

		XCTAssertEqual(try String(contentsOf: replaced.appending(path: "users"), encoding: .utf8), oldUsers)
		XCTAssertEqual(try String(contentsOf: replaced.appending(path: "groups"), encoding: .utf8), oldGroups)
		XCTAssertEqual(try query("SELECT COUNT(*) FROM boards WHERE NOT deleted", at: replaced.appending(path: "database").path), "3")
		XCTAssertEqual(try contents()["etc/wired.conf"], before["etc/wired.conf"])
		XCTAssertEqual(try contents(of: path("files")), files)
		XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path("users"))[.posixPermissions] as? Int, 0o600)

		// The old accounts come back with their files.
		try await stop(model)

		for name in ["users", "groups"] {
			try FileManager.default.removeItem(atPath: path(name))
			try FileManager.default.copyItem(atPath: replaced.appending(path: name).path, toPath: path(name))
		}

		model.accounts.load()
		XCTAssertTrue(model.accounts.rows.contains { $0.name == "mira" })
	}

	/// Also pictures among the files that the database doesn't know stay there, now and when the new server runs.
	func testServer() async throws {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try await wait { (try? self.contents(of: self.path("files/Attachments")).keys.contains { $0.hasSuffix(".png") }) == true }
		try await stop(model)
		try write("unknown", to: "files/Attachments/Unknown.png")
		try write("# A comment\n10.1.2.3\n10.1.2.4\n", to: "banlist")
		try write("old news", to: "news.original")
		try write("older", to: "database.old")
		model.config.name = "Harbor Lights"
		XCTAssertTrue(model.save())
		model.config.setBanner(NSImage(systemSymbolName: "star", accessibilityDescription: nil)!)
		XCTAssertTrue(model.save())

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))
		let banner: String = config.string(forKey: "banner")
		let before = try contents()
		let files = try contents(of: path("files"))

		XCTAssertNotNil(before[banner])

		let numbers = try await reset(model, .server)

		XCTAssertEqual(numbers.accounts, 2)
		XCTAssertEqual(numbers.groups, 2)
		XCTAssertEqual(numbers.boards, 3)
		XCTAssertEqual(numbers.posts, 4)
		XCTAssertEqual(numbers.lines, 2)
		XCTAssertEqual(numbers.pictures, 1)
		XCTAssertEqual(numbers.bans, 2)
		// The name, the banner, Bonjour and the folder for attachments.
		XCTAssertEqual(numbers.settings, 4)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
		XCTAssertFalse(WCServer.shared().isRunning(), "it was not running before")

		let replaced = try contents(of: replacedFolder().path)

		for name in ["users", "groups", "banlist", "news", "news.original", "database", "database.old", banner] {
			XCTAssertEqual(replaced[name], before[name], name)
		}

		XCTAssertEqual(replaced["wired.conf"], before["etc/wired.conf"])
		XCTAssertEqual(replaced.keys.filter { $0.hasPrefix("pictures/") }.count, before.keys.filter { $0.hasPrefix("pictures/") }.count)
		XCTAssertFalse(FileManager.default.fileExists(atPath: path("database")))
		XCTAssertFalse(FileManager.default.fileExists(atPath: path(banner)))
		XCTAssertEqual(try contents()["etc/certificate.pem"], before["etc/certificate.pem"])
		XCTAssertEqual(try contents(of: path("files")), files)

		let newConfig = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		XCTAssertEqual(newConfig.string(forKey: "port"), config.string(forKey: "port"))
		XCTAssertEqual(newConfig.array(forKey: "address") as? [String], ["127.0.0.1"])
		XCTAssertEqual(newConfig.string(forKey: "attachments folder"), "Attachments 2")
		XCTAssertNotEqual(model.config.name, "Harbor Lights")

		// Other computers must not find this server.
		newConfig.setString("no", forKey: "zeroconf")
		newConfig.setString("", forKey: "tracker")
		try newConfig.save()
		model.config.read()
		try await start(model)

		let found = try await look(model)

		XCTAssertEqual(found, Found(chat: [], ownsChat: false, boards: ["News"], boardsOfGuests: ["News"]))
		try await runSession("fill", model, password: "new password")
		try await wait { (try? self.contents(of: self.path("files/Attachments 2")).keys.contains { $0.hasSuffix(".png") }) == true }
		try await stop(model)

		let newFiles = try contents(of: path("files"))

		XCTAssertEqual(newFiles.filter { files.keys.contains($0.key) }, files)
	}

	func testSettings() async throws {
		let model = try await openModel()
		let changes = ["name": "Harbor Lights", "history time": "86400", "attachments folder": "Images", "total downloads": "3",
			"ignore expression": "secret", "files": "shared"]
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		try FileManager.default.createDirectory(atPath: path("shared"), withIntermediateDirectories: true)
		try write("banner", to: "banner-1.png")
		changes.forEach { config.setString($1, forKey: $0) }
		config.setString("banner-1.png", forKey: "banner")
		try config.save()
		model.config.read()
		// This one is given up.
		model.config.name = "Mira"

		let before = try contents()
		let requests = prompter.passwordRequests
		let numbers = try await reset(model, .settings)

		// The name, the number of downloads, the banner and Bonjour.
		XCTAssertEqual(numbers, ServerReset.Contents(settings: 4))
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
		XCTAssertEqual(prompter.passwordRequests, requests)

		let new = try WCConfig(contentsOfFile: path("etc/wired.conf"))
		let standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: "etc/wired.conf"))

		for key in ["history time", "attachments folder", "ignore expression", "files", "port", "address"] {
			XCTAssertEqual(new.string(forKey: key), config.string(forKey: key), key)
		}

		for key in ["name", "total downloads", "banner", "zeroconf", "tracker"] {
			XCTAssertEqual(new.string(forKey: key), standard.string(forKey: key), key)
		}

		XCTAssertEqual(new.string(forKey: "user"), NSUserName())
		XCTAssertEqual(model.config.name, standard.string(forKey: "name"))

		let replaced = try contents(of: replacedFolder().path)

		XCTAssertEqual(replaced["wired.conf"], before["etc/wired.conf"])
		XCTAssertEqual(replaced["banner-1.png"], before["banner-1.png"])

		let after = try contents()

		for (name, data) in before where !["etc/wired.conf", "banner-1.png"].contains(name) {
			XCTAssertEqual(after[name], data, name)
		}
	}

	func testCancelling() async throws {
		let model = try await openModel()
		let before = try contents()
		let requests = prompter.passwordRequests

		for kind in ServerReset.Kind.allCases {
			model.reset(kind)
			XCTAssertNil(model.progress)
		}

		XCTAssertEqual(prompter.questions.count, 3)
		XCTAssertEqual(prompter.passwordRequests, requests)

		// Without a password.
		prompter.agreesToResets = true
		model.reset(.accounts)
		model.reset(.server)
		XCTAssertNil(model.progress)
		XCTAssertEqual(prompter.passwordRequests, requests + ["admin", "admin"])
		XCTAssertEqual(try contents(), before)
		XCTAssertTrue(prompter.replaced.isEmpty)
	}

	/// The settings can't be written.
	func testFailure() async throws {
		let model = try await openModel()

		try await start(model)

		// The server writes the others whenever it starts.
		let ownFiles = /database.*|files\.index|wired\.(log|status|pid)/
		let before = try contents().filter { $0.key.wholeMatch(of: ownFiles) == nil }

		chmod(path("etc"), 0o500)
		_ = try await reset(model, .server)
		chmod(path("etc"), 0o700)
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertTrue(prompter.replaced.isEmpty)
		XCTAssertTrue(WCServer.shared().isRunning(), "it goes on as before")
		XCTAssertEqual(try contents().filter { $0.key.wholeMatch(of: ownFiles) == nil }, before)
		XCTAssertFalse(ServerReset.isUnfinished)
	}

	/// After each step, everything can be undone, also by the next start of the application.
	func testInterruption() async throws {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try await stop(model)
		try write("banner", to: "banner-1.png")
		try FileManager.default.removeItem(atPath: path("banlist"))

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		config.setString("banner-1.png", forKey: "banner")
		try config.save()
		// As if the server had crashed.
		try write("log", to: "database-wal")

		let before = try contents()

		for kind in ServerReset.Kind.allCases {
			let reset = try ServerReset(kind)
			var count = 0, moveCount = 0

			repeat {
				let folder = try reset.createFolder()
				let moves = try reset.prepare(in: folder, password: "new password")

				moveCount = moves.count

				for move in moves.prefix(count) {
					try ServerReset.carryOut(move, in: folder)
				}

				XCTAssertTrue(ServerReset.isUnfinished)

				if count.isMultiple(of: 2) {
					try ServerReset.undo(folder, keepsNewFiles: false)
				} else {
					let newModel = makeModel()

					newModel.open()
					try await wait { newModel.isLoaded }
					XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
				}

				let after = try contents()

				XCTAssertFalse(ServerReset.isUnfinished)
				// SQLite creates the last one to read the log.
				XCTAssertEqual(after.filter { !$0.key.contains(".unused") && $0.key != "database-shm" }, before, "\(kind), \(count) moves")
				count += 1
			} while count <= moveCount
		}
	}

	/// The system starts the server after a crash of the computer, before anybody opens the application.
	func testServerThatRanMeanwhile() async throws {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try await stop(model)

		let before = try contents()
		let reset = try ServerReset(.server)
		let folder = try reset.createFolder()

		for move in try reset.prepare(in: folder, password: "new password") {
			try ServerReset.carryOut(move, in: folder)
		}

		try write("new", to: "database")
		try write("new log", to: "database-wal")
		try write("new", to: "news.original")

		let newModel = makeModel()

		newModel.open()
		try await wait { newModel.isLoaded }

		let after = try contents()

		XCTAssertEqual(after.filter { before.keys.contains($0.key) }, before)
		XCTAssertNil(after["database-wal"], "it would damage the old database")
		// Nothing of what the server has written is lost.
		XCTAssertEqual(after.filter { $0.key.contains(".unused") && String(decoding: $0.value, as: UTF8.self).hasPrefix("new") }.count, 3)
	}

	/// Files with the same name, among them one that the reset uses itself, and a list that is lost.
	func testNames() async throws {
		let model = try await openModel()
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		for (key, name) in [("users", "a"), ("groups", "b"), ("news", "c"), ("banlist", "D"), ("database", "e")] {
			try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)

			if key == "database" {
				try write("e", to: "e/Moved Files.plist")
				config.setString("e/Moved Files.plist", forKey: key)
			} else {
				// Usually, volumes don't distinguish between them.
				let file = name + (key == "banlist" ? "/SAME" : "/same")

				try FileManager.default.moveItem(atPath: path(key), toPath: path(file))
				config.setString(file, forKey: key)
			}
		}

		try config.save()

		let before = try contents()
		let lostFolder = try ServerReset(.server).createFolder()

		try "old".write(to: lostFolder.appending(path: "users"), atomically: true, encoding: .utf8)
		try ServerReset.undoUnfinished()
		XCTAssertEqual(try contents(of: path("Replaced Files")).values.map { String(decoding: $0, as: UTF8.self) }, ["old"])

		_ = try await reset(model, .server)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")

		let replaced = try contents(of: replacedFolder().path)

		for name in ["a/same", "b/same", "c/same", "D/SAME", "e/Moved Files.plist"] {
			XCTAssertTrue(replaced.values.contains(try XCTUnwrap(before[name])), name)
		}

		XCTAssertTrue(read("a/same").contains("\nadmin:$pbkdf2"))
	}

	/// Nobody can log in because the files are damaged, or in another encoding.
	func testUnreadableFiles() async throws {
		let port = try await openModel().config.port

		for name in ["users", "etc/wired.conf"] {
			let file = try XCTUnwrap(FileHandle(forWritingAtPath: path(name)))

			try file.seekToEnd()
			try file.write(contentsOf: Data("# caf".utf8) + [0xE9, 0x0A])
			try file.close()
		}

		let model = makeModel()

		model.open()
		XCTAssertTrue(model.isLoaded)
		XCTAssertFalse(model.config.isRead)

		let accounts = try await reset(model, .accounts)

		XCTAssertEqual(accounts.accounts, 2)
		XCTAssertEqual(model.accounts.rows.count, 4)
		_ = try await reset(model, .settings)
		XCTAssertTrue(model.config.isRead)
		XCTAssertEqual(model.config.port, port)
		XCTAssertEqual(prompter.replaced.count, 2)
	}

	/// Somebody keeps the accounts and pictures elsewhere. What the links lead to is replaced, and they stay.
	func testLinks() async throws {
		let model = try await openModel()
		let elsewhere = folder.appending(path: "Elsewhere").path

		try FileManager.default.createDirectory(atPath: elsewhere + "/pictures", withIntermediateDirectories: true)
		try FileManager.default.moveItem(atPath: path("users"), toPath: elsewhere + "/users")
		try "mark".write(toFile: elsewhere + "/pictures/.wired-pictures", atomically: true, encoding: .utf8)
		try FileManager.default.createSymbolicLink(atPath: path("users"), withDestinationPath: elsewhere + "/users")
		try FileManager.default.createSymbolicLink(atPath: path("pictures"), withDestinationPath: elsewhere + "/pictures")
		_ = try await reset(model, .server)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")

		for name in ["users", "pictures"] {
			XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path(name)), elsewhere + "/" + name)
		}

		XCTAssertTrue(read("users").contains("\nadmin:$pbkdf2"))
		XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere + "/pictures"), [])

		let replaced = try contents(of: replacedFolder().path)

		XCTAssertTrue(replaced.keys.contains("pictures/.wired-pictures"))
		XCTAssertTrue(String(decoding: try XCTUnwrap(replaced["users"]), as: UTF8.self).contains("\n" + Self.noPassword))
	}

	func testFilesAmongTheSharedFiles() async throws {
		let model = try await openModel()
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		// The folder of somebody else, a file among the shared ones, and the shared files in what would be moved.
		try FileManager.default.createDirectory(atPath: path("files/pictures"), withIntermediateDirectories: true)
		try write("mark", to: "files/pictures/.wired-pictures")
		config.setString("files/pictures", forKey: "picture folder")
		try config.save()

		let before = try contents()

		model.reset(.server)
		XCTAssertNil(model.progress)
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertTrue(prompter.errors.last?.localizedDescription.hasSuffix("is among the shared files") == true, "\(prompter.errors)")

		config.setString("files", forKey: "users")
		try config.save()
		model.reset(.accounts)
		XCTAssertEqual(prompter.errors.count, 2)

		config.setString("files", forKey: "picture folder")
		config.setString("files/pictures", forKey: "files")
		config.setString("users", forKey: "users")
		try config.save()
		try FileManager.default.moveItem(atPath: path("files/pictures/.wired-pictures"), toPath: path("files/.wired-pictures"))
		model.reset(.server)
		XCTAssertEqual(prompter.errors.count, 3)

		// The data folder itself, for the pictures.
		config.setString(path(""), forKey: "picture folder")
		config.setString("files", forKey: "files")
		try config.save()
		try FileManager.default.moveItem(atPath: path("files/.wired-pictures"), toPath: path(".wired-pictures"))
		model.reset(.server)
		XCTAssertEqual(prompter.errors.count, 4)
		XCTAssertTrue(prompter.questions.isEmpty)
		XCTAssertEqual(try contents().count, before.count)
	}

	/// Somebody shares the home folder, with the data folder in it.
	func testDataFolderAmongTheSharedFiles() async throws {
		let model = try await openModel()
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))
		let shared = folder.appending(path: "Document").path

		try "document".write(toFile: shared, atomically: true, encoding: .utf8)
		config.setString(folder.path, forKey: "files")
		try config.save()
		_ = try await reset(model, .server)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
		XCTAssertEqual(try String(contentsOfFile: shared, encoding: .utf8), "document")
		XCTAssertEqual(try WCConfig(contentsOfFile: path("etc/wired.conf")).string(forKey: "files"), folder.path)
		_ = try replacedFolder()
	}
}
