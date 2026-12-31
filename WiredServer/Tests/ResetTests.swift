import Foundation
import SQLite3
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// What a reset replaces, what it keeps, and that nothing is lost.
final class ResetTests: ResetTestCase {
	private static let noPassword = "admin:::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1"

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
		try write("old authors", to: "news.authors")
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

		for name in ["users", "groups", "banlist", "news", "news.original", "news.authors", "database", "database.old", banner] {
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
		// No limit, like 0.
		config.setArray([""], forKey: "picture space")
		try config.save()
		model.config.read()
		// This one is given up.
		model.config.name = "Mira"

		let before = try contents()
		let requests = prompter.passwordRequests
		let numbers = try await reset(model, .settings)

		// The name, the number of downloads, the banner, Bonjour, and how the 0 is written.
		XCTAssertEqual(numbers, ServerReset.Contents(settings: 5))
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

		XCTAssertEqual(new.string(forKey: "picture space"), "0")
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
		// The last ones that it creates.
		try await wait { ["pictures/.wired-pictures", "files/Attachments/.wired/attachments"].allSatisfy { FileManager.default.fileExists(atPath: self.path($0)) } }

		// The server writes the others whenever it starts.
		let ownFiles = /database.*|files\.index~?|wired\.(log|status|pid)/
		let before = try contents().filter { $0.key.wholeMatch(of: ownFiles) == nil }

		chmod(path("etc"), 0o500)
		_ = try await reset(model, .server)
		chmod(path("etc"), 0o700)
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertTrue(prompter.errors.last?.localizedRecoverySuggestion?.hasSuffix("Everything is as it was before.") == true)
		XCTAssertTrue(prompter.replaced.isEmpty)
		XCTAssertTrue(WCServer.shared().isRunning(), "it goes on as before")
		XCTAssertEqual(try contents().filter { $0.key.wholeMatch(of: ownFiles) == nil }, before)
		XCTAssertFalse(FileExchange.isUnfinished)
	}

	/// What a server that crashed has only written into the log of the database is in the file that is kept.
	func testServerThatCrashed() async throws {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)

		let running = try contents().filter { ["database", "database-wal"].contains($0.key) }

		try await stop(model)

		for (name, data) in running {
			try data.write(to: URL(filePath: path(name)))
		}

		XCTAssertGreaterThan(try XCTUnwrap(running["database-wal"]).count, 0)

		let numbers = try await reset(model, .server)
		let replaced = try replacedFolder()

		XCTAssertEqual(numbers.lines, 2)
		XCTAssertEqual(try query("SELECT COUNT(*) FROM entries WHERE type != 3", at: replaced.appending(path: "database").path), "2")
		XCTAssertEqual(try Data(contentsOf: replaced.appending(path: "database-wal")).count, 0)
	}

	/// The accounts can be reset then, but the database is only read, also if a server has crashed.
	func testDatabaseAmongSharedFiles() async throws {
		let model = try await openModel()
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		config.setString("files/database", forKey: "database")
		try config.save()
		model.config.read()
		try await start(model)
		try await runSession("fill", model)

		let running = try contents(of: path("files"))

		try await stop(model)

		for name in ["database", "database-wal"] {
			try XCTUnwrap(running[name]).write(to: URL(filePath: path("files/" + name)))
		}

		let before = try contents(of: path("files"))

		XCTAssertGreaterThan(try XCTUnwrap(before["database-wal"]).count, 0)
		_ = try await reset(model, .accounts)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
		XCTAssertEqual(prompter.replaced.count, 1)
		XCTAssertEqual(try contents(of: path("files")).filter { $0.key != "database-shm" }, before.filter { $0.key != "database-shm" })
	}

	/// Somebody has started it in a way that the application doesn't recognize, or something else uses its database.
	func testServerOfSomebodyElse() async throws {
		let model = try await openModel()
		let server = Process()

		try await start(model)
		try await stop(model)

		// Files are not put back either.
		let unfinishedFolder = try FileExchange.createFolder()
		let hiddenFolder = unfinishedFolder.deletingPathExtension()

		try FileManager.default.moveItem(at: unfinishedFolder, to: hiddenFolder)
		server.executableURL = URL(filePath: WCServer.shared().executablePath())
		server.arguments = ["-D", "-d", ".", "-L", folder.appending(path: "other.log").path]
		server.currentDirectoryURL = URL(filePath: path(""))
		try server.run()
		try await wait { (try? WCServer.shared().checkUse(ofPort: Int32(model.config.port)!)) == nil }

		let users = read("users")

		try FileManager.default.moveItem(at: hiddenFolder, to: unfinishedFolder)
		XCTAssertThrowsError(try FileExchange.recover())
		XCTAssertTrue(FileExchange.isUnfinished)
		try FileExchange.undo(unfinishedFolder, keepsNewFiles: false)

		_ = try await reset(model, .accounts)
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertTrue(prompter.errors.last?.localizedDescription.contains("already in use") == true, "\(prompter.errors)")
		server.terminate()
		try await wait { !server.isRunning }

		var database: OpaquePointer?

		XCTAssertEqual(sqlite3_open(path("database"), &database), SQLITE_OK)
		XCTAssertEqual(sqlite3_exec(database, "SELECT COUNT(*) FROM entries", nil, nil, nil), SQLITE_OK)
		_ = try await reset(model, .accounts)
		XCTAssertEqual(prompter.errors.count, 2)
		XCTAssertEqual(prompter.errors.last?.localizedDescription, "The database of the server is in use")
		sqlite3_close(database)

		XCTAssertEqual(read("users"), users)
		XCTAssertTrue(prompter.replaced.isEmpty)
		_ = try await reset(model, .accounts)
		XCTAssertEqual(prompter.replaced.count, 1)
	}

	func testTwoCopiesOfTheApplication() async throws {
		let model = try await openModel()

		prompter.agreesToResets = true

		try FileExchange.withLock(waits: false) {
			let outcome = ServerReset.perform(.settings)

			XCTAssertEqual(outcome.errors.map(\.localizedDescription), ["The files of the server are in use"])
			XCTAssertTrue(outcome.replaced.isEmpty)
			XCTAssertFalse(outcome.isStuck)
		}

		_ = try await reset(model, .settings)
		XCTAssertEqual(prompter.replaced.count, 1)

		// The other one has crashed.
		let folder = try FileExchange.createFolder()
		let outcome = ServerReset.perform(.settings)

		XCTAssertEqual(outcome.errors.map(\.localizedDescription), ["The files of the server were not replaced completely"])
		XCTAssertTrue(outcome.isStuck)
		try FileExchange.undo(folder, keepsNewFiles: false)
	}

	/// Whoever had no guests, or only with a password, must not have some that need none.
	func testGuest() async throws {
		let model = try await openModel()
		let users = read("users")
		let guest = try XCTUnwrap(users.split(separator: "\n").first { $0.hasPrefix("guest:") })
		let expected: [(line: String, guest: ServerReset.Guest)] = [
			(String(guest), .open),
			("guest:::0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0", .open),
			("guest:da39a3ee5e6b4b0d3255bfef95601890afd80709:" + guest.dropFirst("guest::".count), .open),
			("guest:e5e9fa1ba31ecd1ae84f75caaa474f3a663f05f4:" + guest.dropFirst("guest::".count), .closed),
			("mira:::0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0", .none),
		]

		for kind in [ServerReset.Kind.accounts, .server] {
			for (line, result) in expected {
				try write(users.replacing(guest, with: line), to: "users")

				let numbers = try await reset(model, kind)

				XCTAssertEqual(numbers.guest, result, line)
				XCTAssertEqual(read("users").contains("\n" + guest), result == .open, "\(kind), \(line)")
				XCTAssertTrue(read("users").contains("\nadmin:$pbkdf2"))
			}

			// Nobody knows what is in the file.
			chmod(path("users"), 0)

			let numbers = try await reset(model, kind)

			XCTAssertNil(numbers.accounts)
			XCTAssertEqual(numbers.guest, .none)
			XCTAssertFalse(read("users").contains("\nguest:"))
			XCTAssertTrue(read("users").contains("\nadmin:$pbkdf2"))
			chmod(try replacedFolder().appending(path: "users").path, 0o600)
		}

		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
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
		let lostFolder = try FileExchange.createFolder()

		try "old".write(to: lostFolder.appending(path: "users"), atomically: true, encoding: .utf8)
		XCTAssertNotNil(try FileExchange.recover())
		XCTAssertNil(try FileExchange.recover())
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
