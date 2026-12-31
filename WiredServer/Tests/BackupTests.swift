import CryptoKit
import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// What is in a backup, and that only complete ones have their name.
final class BackupTests: ServerAppTestCase {
	private var backups: URL { folder.appending(path: "Backups") }

	override func setUp() async throws {
		try await super.setUp()
		try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
	}

	@discardableResult
	private func backUp(_ name: String = "Test", includesFiles: Bool = false, progress: Progress = Progress()) throws -> ServerBackup.Outcome {
		try ServerBackup(url: backups.appending(path: name + ".wiredbackup"), includesFiles: includesFiles, progress: progress).write()
	}

	private func list(of url: URL) throws -> Backup {
		try PropertyListDecoder().decode(Backup.self, from: Data(contentsOf: url.appending(path: "Backup.plist")))
	}

	private func names(in url: URL) throws -> [String] {
		try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
	}

	private func permissions(of path: String) throws -> Int? {
		try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
	}

	/// The server goes on running, and all files are what the list says.
	func testContents() async throws {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		model.config.name = "Harbor Lights"
		model.config.setBanner(NSImage(systemSymbolName: "star", accessibilityDescription: nil)!)
		XCTAssertTrue(model.save())
		try write("# A comment\n10.1.2.3\n", to: "banlist")
		try write("old news", to: "news.original")

		let before = try contents()
		let outcome = try backUp()

		XCTAssertEqual(outcome, ServerBackup.Outcome(url: backups.appending(path: "Test.wiredbackup")))
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertEqual(try names(in: backups), ["Test.wiredbackup"])

		let files = try contents(of: outcome.url.path), backup = try list(of: outcome.url)

		XCTAssertEqual(try names(in: outcome.url), ["Backup.plist", "banlist", "banner.png", "certificate.pem", "database", "groups", "news",
			"news.original", "pictures", "users", "wired.conf"])
		XCTAssertEqual(files.keys.count { $0.hasPrefix("pictures/") }, 2)

		for (name, path) in try ["wired.conf": "etc/wired.conf", "certificate.pem": "etc/certificate.pem", "users": "users", "groups": "groups",
			"news": "news", "news.original": "news.original", "banlist": "banlist", "banner.png": WCConfig(contentsOfFile: path("etc/wired.conf")).string(forKey: "banner")!] {
			XCTAssertEqual(files[name], before[path], name)
		}

		XCTAssertEqual(Set(backup.files.map(\.path)), Set(files.keys).subtracting(["Backup.plist"]))

		for file in backup.files {
			let data = try XCTUnwrap(files[file.path])

			XCTAssertEqual(file.size, UInt64(data.count), file.path)
			XCTAssertEqual(file.sha256, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), file.path)
			XCTAssertEqual(try permissions(of: outcome.url.path + "/" + file.path), 0o600, file.path)
		}

		XCTAssertEqual(try permissions(of: outcome.url.path), 0o700)
		XCTAssertEqual(try permissions(of: outcome.url.path + "/pictures"), 0o700)
		XCTAssertEqual(backup.format, 1)
		XCTAssertEqual(backup.version, try Backup.serverVersion())
		XCTAssertEqual(backup.name, "Harbor Lights")
		XCTAssertEqual(backup.databaseVersion, Int(try query("PRAGMA user_version", at: path("database"))))
		XCTAssertEqual(backup.counts, Backup.Counts(accounts: 2, groups: 2, bans: 1, boards: 3, posts: 4, pictures: 1))
		XCTAssertLessThan(abs(backup.date.timeIntervalSinceNow), 60)
	}

	/// Every copy of the database is what it was at one moment.
	func testBackupWhileUsersWrite() async throws {
		let model = try await openModel()

		try await start(model)

		let input = Pipe()
		let session = Task { try await self.runSession("write", model, input: input) }
		let counts = await Task { try await countsInBackups() }.result

		// Also if a backup has failed: the session would go on in the next test.
		try input.fileHandleForWriting.close()
		_ = try await session.value
		XCTAssertEqual(try counts.get(), try counts.get().sorted())
	}

	/// How many numbers are in each backup that is made meanwhile.
	private func countsInBackups() async throws -> [Int] {
		var counts: [Int] = []

		while counts.count < 5 || Set(counts).count < 3 {
			let name = "\(counts.count)", folder = backups
			let url = try await Task.detached {
				try ServerBackup(url: folder.appending(path: name + ".wiredbackup"), includesFiles: false, progress: Progress()).write().url
			}.value

			XCTAssertEqual(try query("PRAGMA integrity_check", at: url.path + "/database"), "ok")

			let texts = try query("SELECT text FROM entries WHERE type != 3 AND text GLOB '[0-9]*' ORDER BY number", at: url.path + "/database")
				.split(separator: "\n").map(String.init)

			XCTAssertEqual(texts, Array(1...max(texts.count, 1)).prefix(texts.count).map(String.init))
			counts.append(texts.count)

			if counts.count > 100 {
				XCTFail("nobody writes: \(counts)")

				break
			}
		}

		return counts
	}

	/// They keep their dates and permissions, and links don't lead to anything else.
	func testSharedFiles() async throws {
		_ = try await openModel()

		let files = URL(filePath: path("files"))
		let secret = folder.appending(path: "Secret"), date = Date(timeIntervalSince1970: 1_000_000_000)

		try FileManager.default.createDirectory(at: files.appending(path: "Music/Empty"), withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: files.appending(path: "Music/.wired"), withIntermediateDirectories: true)
		try Data("secret".utf8).write(to: secret)

		for (name, text) in ["Music/100%.txt": "percent", "Music/Icon\r": "", "Music/.wired/comments": "comment", "Übersicht.txt": "overview", "locked": "locked", "unreadable": "?"] {
			try Data(text.utf8).write(to: files.appending(path: name))
		}

		try FileManager.default.createSymbolicLink(at: files.appending(path: "Link"), withDestinationURL: secret)
		try FileManager.default.createSymbolicLink(at: files.appending(path: "Music/Folder"), withDestinationURL: folder)
		XCTAssertEqual(mkfifo(files.appending(path: "Pipe").path, 0o600), 0)
		XCTAssertEqual(setxattr(files.appending(path: "Übersicht.txt").path, "com.example.test", "value", 5, 0, 0), 0)
		XCTAssertEqual(chmod(files.appending(path: "Übersicht.txt").path, 0o4754), 0)
		XCTAssertEqual(chmod(files.appending(path: "unreadable").path, 0), 0)
		XCTAssertEqual(chflags(files.appending(path: "locked").path, UInt32(UF_IMMUTABLE)), 0)

		defer { chflags(files.appending(path: "locked").path, 0) }

		for name in ["Übersicht.txt", "Music"] {
			try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: files.appending(path: name).path)
		}

		XCTAssertFalse(try names(in: backUp("Without").url).contains("files"))

		let progress = Progress()
		let outcome = try backUp(includesFiles: true, progress: progress)
		let copies = outcome.url.appending(path: "files")

		XCTAssertEqual(outcome.leftOut, 4)
		XCTAssertEqual(progress.completedUnitCount, progress.totalUnitCount)
		XCTAssertEqual(try names(in: copies), try names(in: files).filter { !["Link", "Pipe", "unreadable"].contains($0) })
		XCTAssertEqual(try names(in: copies.appending(path: "Music")), [".wired", "100%.txt", "Empty", "Icon\r"])

		for name in ["Übersicht.txt", "Music"] {
			XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: copies.appending(path: name).path)[.modificationDate] as? Date, date, name)
		}

		XCTAssertEqual(try permissions(of: copies.path + "/Übersicht.txt"), 0o754)
		XCTAssertEqual(getxattr(copies.path + "/Übersicht.txt", "com.example.test", nil, 0, 0, 0), 5)

		let listed = try list(of: outcome.url).files.filter { $0.role == .files }

		XCTAssertTrue(listed.contains { $0.path == "files/Music/100%25.txt" && $0.size == 7 })
		XCTAssertTrue(listed.contains { $0.path == "files/Music/Icon%0D" && $0.size == 0 })
		XCTAssertTrue(listed.contains { $0.path == "files/Music/Empty" && $0.size == nil && $0.sha256 == nil })
		// Nothing in it can be locked, or a backup could not be deleted.
		XCTAssertNoThrow(try FileManager.default.removeItem(at: outcome.url))
	}

	/// The server follows them like links, but a copy of one is a file. On some volumes, a file has a second one with its attributes.
	func testAliases() async throws {
		_ = try await openModel()

		let files = URL(filePath: path("files")), secret = folder.appending(path: "Secret")

		try Data("secret".utf8).write(to: secret)
		try URL.writeBookmarkData(secret.bookmarkData(options: .suitableForBookmarkFile), to: files.appending(path: "Alias"))
		XCTAssertTrue(Files.isAlias(files.path + "/Alias"))

		for name in ["Text.txt", "._Text.txt", "._Other.txt"] {
			try Data("text".utf8).write(to: files.appending(path: name))
		}

		let outcome = try backUp(includesFiles: true)

		XCTAssertEqual(outcome.leftOut, 3)
		XCTAssertEqual(try names(in: outcome.url.appending(path: "files")), ["Drop Box", "Text.txt", "Uploads"])
	}

	/// Without it, everybody would see what is in the drop box of the restored server.
	func testTypesOfFolders() async throws {
		_ = try await openModel()

		let folder = path("files/Drop Box/.wired"), other = self.folder.appending(path: "Other").path, files = FileManager.default

		func expectRefusal(_ path: String, line: UInt = #line) throws {
			XCTAssertThrowsError(try backUp(includesFiles: true), line: line) {
				XCTAssertEqual($0.localizedDescription, "“\(try! Files.realPath(self.path("files")))/Drop Box/\(path)” can’t be backed up", line: line)
			}
			XCTAssertEqual(try names(in: backups), [], line: line)
		}

		try files.moveItem(atPath: folder + "/type", toPath: other)
		try files.createSymbolicLink(atPath: folder + "/type", withDestinationPath: other)
		try expectRefusal(".wired/type")
		try files.removeItem(atPath: folder + "/type")
		try files.moveItem(atPath: other, toPath: folder + "/type")
		XCTAssertEqual(chmod(folder + "/type", 0), 0)
		try expectRefusal(".wired/type")
		XCTAssertEqual(chmod(folder + "/type", 0o600), 0)
		XCTAssertEqual(chmod(folder, 0), 0)
		try expectRefusal(".wired")
		XCTAssertEqual(chmod(folder, 0o700), 0)
		try files.moveItem(atPath: folder, toPath: other)
		try files.createSymbolicLink(atPath: folder, withDestinationPath: other)
		try expectRefusal(".wired")
		XCTAssertNoThrow(try backUp())
	}

	/// They are left out like other files that disappear. What was in a drop box is never in a backup without its type.
	func testFoldersThatChangeMeanwhile() async throws {
		_ = try await openModel()

		let files = path("files"), box = files + "/Drop Box", type = box + "/.wired/type", manager = FileManager.default

		try Data("private".utf8).write(to: URL(filePath: box + "/Private.txt"))

		/// At the first moment after the shared files were looked for, or when the type is copied.
		func backUp(_ name: String, isTypeCopied: Bool = false, _ change: @escaping () throws -> Void) throws -> ServerBackup.Outcome {
			let progress = Progress(), copy = backups.path + "/\(name).wiredbackup.incomplete/files/Drop Box/.wired/type"
			nonisolated(unsafe) let change = change
			nonisolated(unsafe) var result: Result<Void, any Error>?
			let observation = progress.observe(\.completedUnitCount) { _, _ in
				if result == nil, !isTypeCopied || Files.exists(copy) { result = Result { try change() } }
			}

			defer { observation.invalidate() }

			let outcome = try self.backUp(name, includesFiles: true, progress: progress)

			try XCTUnwrap(result).get()

			return outcome
		}

		func copies(_ outcome: ServerBackup.Outcome) throws -> [String] {
			try manager.subpathsOfDirectory(atPath: outcome.url.path + "/files").filter { $0.hasPrefix("Drop Box/") }.sorted()
		}

		for isTypeCopied in [false, true] {
			let outcome = try backUp("Moved \(isTypeCopied)", isTypeCopied: isTypeCopied) { try manager.moveItem(atPath: box, toPath: self.folder.path + "/Moved") }

			XCTAssertFalse(try copies(outcome).contains("Drop Box/Private.txt"))
			// The attributes of both folders are missing as well.
			XCTAssertEqual(outcome.leftOut, isTypeCopied ? 3 : 4)
			try manager.moveItem(atPath: folder.path + "/Moved", toPath: box)
		}

		// A plain folder from now on.
		let outcome = try backUp("Plain") { try manager.removeItem(atPath: type) }

		XCTAssertEqual(outcome.leftOut, 1)
		XCTAssertEqual(try copies(outcome), ["Drop Box/.wired", "Drop Box/Private.txt"])
	}

	/// The names in such a folder can be read, but nobody can say what they are.
	func testFolderThatCannotBeSearched() async throws {
		_ = try await openModel()

		let hidden = path("files/Hidden")

		try FileManager.default.createDirectory(atPath: hidden, withIntermediateDirectories: false)
		try write("text", to: "files/Hidden/Text.txt")
		XCTAssertEqual(chmod(hidden, 0o600), 0)

		defer { chmod(hidden, 0o700) }

		XCTAssertEqual(try backUp(includesFiles: true).leftOut, 1)

		// It could be a drop box.
		XCTAssertEqual(chmod(hidden, 0o700), 0)
		try FileManager.default.createDirectory(atPath: hidden + "/.wired", withIntermediateDirectories: false)
		try write("2", to: "files/Hidden/.wired/type")
		XCTAssertEqual(chmod(hidden, 0o600), 0)
		XCTAssertThrowsError(try backUp("Drop Box", includesFiles: true))
	}

	/// The file is there before its tables.
	func testDatabaseOfNewServer() async throws {
		let model = try await openModel()

		try await start(model)

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf")), complete = folder.appending(path: "Complete").path, new = path("new")

		try ServerDatabase.copy(path("database"), to: complete)
		try Data().write(to: URL(filePath: new))
		config.setString("new", forKey: "database")
		try config.save()

		let change = Task.detached {
			try await Task.sleep(for: .seconds(1))

			return rename(complete, new)
		}
		let url = backups.appending(path: "New.wiredbackup")
		let outcome = try await Task.detached { try ServerBackup(url: url, includesFiles: false, progress: Progress()).write() }.value

		let result = try await change.value

		XCTAssertEqual(result, 0)
		XCTAssertEqual(try query("PRAGMA integrity_check", at: outcome.url.path + "/database"), "ok")
	}

	/// A backup without them must not look complete. A server that has none doesn't need the folder.
	func testMissingPictures() async throws {
		let model = try await openModel()

		try await start(model)
		try await stop(model)

		let pictures = path("pictures"), other = folder.appending(path: "Other").path, files = FileManager.default

		try files.moveItem(atPath: pictures, toPath: other)
		XCTAssertFalse(try names(in: backUp("Without").url).contains("pictures"))
		try files.moveItem(atPath: other, toPath: pictures)
		try await start(model)
		try await runSession("fill", model)
		try await stop(model)
		try files.moveItem(atPath: pictures, toPath: other)

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf")), volume = folder.appending(path: "Volume").path

		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "The folder “\(Files.resolved(pictures))” is missing") }
		config.setString(volume + "/pictures", forKey: "picture folder")
		try config.save()
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume)” is missing") }
		try files.createDirectory(atPath: volume, withIntermediateDirectories: true)
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume)” is empty") }
		config.setString(other, forKey: "picture folder")
		try config.save()
		XCTAssertEqual(chmod(other, 0), 0)
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "Could not read “\(Files.resolved(other))”") }
		XCTAssertEqual(chmod(other, 0o700), 0)
		XCTAssertEqual(try names(in: backUp().url.appending(path: "pictures")).count, 2)
		try Data("another".utf8).write(to: URL(filePath: other + "/.wired-pictures"))
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "The pictures in “\(Files.resolved(other))” belong to another server") }
		XCTAssertEqual(try names(in: backups), ["Test.wiredbackup", "Without.wiredbackup"])
	}

	/// Whatever a file of the server is called, and whatever is in it, the backup can be read again.
	func testUnusualNames() async throws {
		_ = try await openModel()

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		for (index, name) in ["banner.png-old", "banner.", "banner.p ng", "banner", "Bänner.é", "banner.png"].enumerated() {
			try Data("banner".utf8).write(to: URL(filePath: path(name)))
			config.setString(name, forKey: "banner")
			try config.save()

			let url = try backUp("\(index)").url

			XCTAssertEqual(try list(of: url).files.first { $0.role == .banner }?.path, name == "banner.png" ? "banner.png" : "banner", name)
			XCTAssertNoThrow(try BackupReader(url), name)
		}

		try Data("text".utf8).write(to: URL(filePath: path("files/a\u{1}\u{7F}\u{85}%")))
		XCTAssertNoThrow(try BackupReader(backUp(includesFiles: true).url))
	}

	/// A restore would refuse it.
	func testControlCharactersInSettings() async throws {
		_ = try await openModel()

		let settings = read("etc/wired.conf")

		try write(settings + "# \u{1}\nurl = a\u{1}b\n", to: "etc/wired.conf")
		XCTAssertThrowsError(try backUp()) {
			let number = settings.split(separator: "\n", omittingEmptySubsequences: false).count + 1

			XCTAssertEqual($0.localizedDescription, "Line \(number) of “\(try! Files.realPath(self.path("etc/wired.conf")))” has a control character")
		}
		try write(settings + "# \u{1}\n", to: "etc/wired.conf")
		XCTAssertNoThrow(try BackupSettings(Data(contentsOf: backUp().url.appending(path: "wired.conf"))))
	}

	/// Somebody may share the home folder. The backup has everything in it only once, and no password lies among the files.
	func testDataFolderAmongTheSharedFiles() async throws {
		_ = try await openModel()

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		config.setString(folder.path, forKey: "files")
		try config.save()
		try write("text", to: "../Text.txt")

		XCTAssertThrowsError(try backUp(includesFiles: true)) {
			XCTAssertTrue($0.localizedDescription.hasSuffix("is among the shared files"), $0.localizedDescription)
		}
		XCTAssertEqual(try names(in: backups), [])

		let other = Self.commonFolder.appending(path: UUID().uuidString)

		try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

		defer { try? FileManager.default.removeItem(at: other) }

		let url = try ServerBackup(url: other.appending(path: "Test.wiredbackup"), includesFiles: true, progress: Progress()).write().url

		XCTAssertEqual(try names(in: url.appending(path: "files")), ["Backups", "Text.txt"])
	}

	/// A backup of before stays until the new one is complete, and nothing else is ever replaced.
	func testNameThatExists() async throws {
		let model = try await openModel()
		let url = try backUp().url, before = try contents(of: backups.path)

		model.config.name = "Harbor Lights"
		XCTAssertTrue(model.save())

		let progress = Progress()

		progress.cancel()
		XCTAssertThrowsError(try backUp(progress: progress)) { XCTAssertTrue($0 is CancellationError) }
		XCTAssertEqual(try contents(of: backups.path), before)

		try backUp()
		XCTAssertEqual(try list(of: url).name, "Harbor Lights")
		XCTAssertEqual(try names(in: backups), ["Test.wiredbackup"])

		let folder = backups.appending(path: "Folder.wiredbackup")

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		try Data("text".utf8).write(to: folder.appending(path: "Text.txt"))
		XCTAssertThrowsError(try backUp("Folder")) { XCTAssertTrue($0.localizedDescription.hasSuffix("is not a backup"), $0.localizedDescription) }
		XCTAssertEqual(try names(in: folder), ["Text.txt"])

		// Somebody who can upload files could make the shared folder look like a backup.
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		try FileManager.default.copyItem(at: url.appending(path: "Backup.plist"), to: folder.appending(path: "Backup.plist"))
		config.setString(folder.path, forKey: "files")
		try config.save()
		XCTAssertThrowsError(try backUp("Folder"))
		XCTAssertEqual(try names(in: folder), ["Backup.plist", "Text.txt"])
		config.setString(folder.path + "/Shared", forKey: "files")
		try config.save()
		try FileManager.default.createDirectory(at: folder.appending(path: "Shared"), withIntermediateDirectories: true)
		XCTAssertThrowsError(try backUp("Folder"))
		XCTAssertEqual(try names(in: folder), ["Backup.plist", "Shared", "Text.txt"])
	}

	/// In the middle of a large file, and of many small ones.
	func testCancelling() async throws {
		_ = try await openModel()

		for index in 0..<200 {
			try Data(count: 100_000).write(to: URL(filePath: path("files/\(index)")))
		}

		for limit in [0, 1, 5_000_000, 15_000_000] as [Int64] {
			let progress = Progress()
			let observation = progress.observe(\.completedUnitCount) { progress, _ in
				if progress.completedUnitCount > limit { progress.cancel() }
			}

			XCTAssertThrowsError(try backUp(includesFiles: true, progress: progress)) { XCTAssertTrue($0 is CancellationError, "\($0)") }
			XCTAssertGreaterThan(progress.completedUnitCount, limit)
			XCTAssertEqual(try names(in: backups), [])
			observation.invalidate()
		}

		// At the last moment, when only the name is missing.
		let progress = Progress()
		let observation = progress.observe(\.isCancellable) { progress, _ in progress.cancel() }

		XCTAssertThrowsError(try backUp(includesFiles: true, progress: progress)) { XCTAssertTrue($0 is CancellationError, "\($0)") }
		XCTAssertEqual(progress.completedUnitCount, progress.totalUnitCount)
		XCTAssertEqual(try names(in: backups), [])
		observation.invalidate()
	}

	/// Files that are missing for another reason than that the server never had them.
	func testMissingFiles() async throws {
		_ = try await openModel()

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf")), volume = folder.appending(path: "Volume")

		config.setString(volume.path + "/news", forKey: "news")
		try config.save()
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume.path)” is missing") }
		try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume.path)” is empty") }

		// The same for the shared files, but only if they are wanted.
		config.setString("news", forKey: "news")
		config.setString(volume.path, forKey: "files")
		try config.save()
		XCTAssertThrowsError(try backUp(includesFiles: true)) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume.path)” is empty") }
		XCTAssertNoThrow(try backUp())
		// The user can say that it is the right one.
		try Data().write(to: volume.appending(path: "Text.txt"))
		XCTAssertNoThrow(try backUp(includesFiles: true))
		config.setString("files", forKey: "files")
		try config.save()
		XCTAssertEqual(chmod(path("groups"), 0), 0)
		XCTAssertThrowsError(try backUp()) { XCTAssertEqual($0.localizedDescription, "Could not read “\(try! Files.realPath(self.path("groups")))”") }
		try FileManager.default.removeItem(atPath: path("groups"))
		XCTAssertNoThrow(try backUp())
		try FileManager.default.moveItem(atPath: path("users"), toPath: path("users.moved"))
		XCTAssertThrowsError(try backUp("Other"))
		XCTAssertEqual(try names(in: backups), ["Test.wiredbackup"])
	}

	/// The application can't read them, but they are the server's.
	func testDamagedAccountsAndSettings() async throws {
		_ = try await openModel()

		let config = Data("name = M\u{FC}ller\n".unicodeScalars.map { UInt8($0.value) })

		try config.write(to: URL(filePath: path("etc/wired.conf")))
		try write("damaged", to: "users")

		let url = try backUp().url

		XCTAssertEqual(try Data(contentsOf: url.appending(path: "wired.conf")), config)
		XCTAssertEqual(try String(contentsOf: url.appending(path: "users"), encoding: .utf8), "damaged")
		XCTAssertEqual(try list(of: url).name, "Müller")
	}

	/// Also on a volume that can neither copy without space nor has permissions.
	func testOtherVolume() async throws {
		_ = try await openModel()

		let image = folder.appending(path: "Volume.dmg").path, volume = folder.appending(path: "Volume")

		try Data("text".utf8).write(to: URL(filePath: path("files/Text.txt")))
		try hdiutil("create", "-size", "40m", "-fs", "ExFAT", "-volname", "WIREDTEST", image)
		try hdiutil("attach", image, "-nobrowse", "-mountpoint", volume.path)

		defer { try? hdiutil("detach", volume.path, "-force") }

		func backUp() throws -> URL {
			try ServerBackup(url: volume.appending(path: "Test.wiredbackup"), includesFiles: true, progress: Progress()).write().url
		}

		for _ in 0..<2 {
			let url = try backUp()

			XCTAssertEqual(try String(contentsOf: url.appending(path: "files/Text.txt"), encoding: .utf8), "text")
			XCTAssertEqual(try names(in: volume).filter { !$0.hasPrefix(".") }, ["Test.wiredbackup"])
		}

		// The files of a server can be on it as well, which has none yet.
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf")), shared = volume.appending(path: "Shared")

		try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: false)
		config.setString(shared.path, forKey: "files")
		try config.save()
		XCTAssertEqual(try ServerBackup(url: backups.appending(path: "Empty.wiredbackup"), includesFiles: true, progress: Progress()).write().leftOut, 0)
		XCTAssertEqual(try names(in: backups.appending(path: "Empty.wiredbackup/files")), [])

		// The system keeps their attributes in files of their own there, which nobody misses.
		for name in ["Text.txt", "._Other.txt"] {
			try Data("text".utf8).write(to: shared.appending(path: name))
		}

		XCTAssertEqual(setxattr(shared.path + "/Text.txt", "com.example.test", "value", 5, 0, 0), 0)
		XCTAssertTrue(Files.exists(shared.path + "/._Text.txt"))

		let outcome = try ServerBackup(url: backups.appending(path: "Attributes.wiredbackup"), includesFiles: true, progress: Progress()).write()

		XCTAssertEqual(outcome.leftOut, 1)
		XCTAssertEqual(try names(in: outcome.url.appending(path: "files")), ["Text.txt"])
		XCTAssertEqual(getxattr(outcome.url.path + "/files/Text.txt", "com.example.test", nil, 0, 0, 0), 5)
		config.setString("files", forKey: "files")
		try config.save()

		let before = try contents(of: volume.path + "/Test.wiredbackup")

		try Data(count: 60_000_000).write(to: URL(filePath: path("files/Large")))
		XCTAssertThrowsError(try backUp()) { XCTAssertTrue($0.localizedDescription.hasPrefix("There is not enough space"), $0.localizedDescription) }
		XCTAssertEqual(try contents(of: volume.path + "/Test.wiredbackup"), before)
	}

	func testDatabaseOfNewerVersion() async throws {
		let model = try await openModel()

		try await start(model)
		try await stop(model)

		let process = try Process.run(URL(filePath: "/usr/bin/sqlite3"), arguments: [path("database"), "PRAGMA user_version = 99"])

		process.waitUntilExit()
		XCTAssertThrowsError(try backUp()) {
			XCTAssertEqual($0.localizedDescription, "The database can’t be used")
			XCTAssertTrue(($0 as NSError).localizedRecoverySuggestion?.contains("newer version") == true, "\($0)")
		}
		XCTAssertEqual(try names(in: backups), [])
	}

	func testNames() {
		XCTAssertNotNil(ServerBackup.name(ofServer: "Harbor Lights").wholeMatch(of: /Harbor Lights \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d\.wiredbackup/))
		XCTAssertTrue(ServerBackup.name(ofServer: "../a:b\nc").hasPrefix("-a-b-c 2"))
		XCTAssertTrue(ServerBackup.name(ofServer: "").hasPrefix("2"))

		for name in ["100%", "a\rb\n", "ü/é.txt", "%0D"] {
			XCTAssertEqual(Backup.decoded(Backup.encoded(name)), name)
			XCTAssertFalse(Backup.encoded(name).unicodeScalars.contains { $0.value < 0x20 })
		}

		for path in ["", "/etc/passwd", "../users", "files/../../users", "files//a", "files/", "./users", "files/%2E%2E/users", "a%00b", "%FF"] {
			XCTAssertNil(Backup.decoded(path), path)
		}

		XCTAssertTrue(Backup.isNewer("2.10", than: "2.9.1"))
		XCTAssertTrue(Backup.isNewer("2.1.1", than: "2.1"))
		XCTAssertFalse(Backup.isNewer("2.1", than: "2.1.0"))
		XCTAssertFalse(Backup.isNewer("2.0", than: "2.1"))
	}
}
