import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// Where the files of a backup go, and that they never replace anything else.
final class RestoredPlacesTests: RestoreTestCase {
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

		for (key, value) in ["users": "users", "groups": "groups", "news": "news", "database": "database", "certificate": "etc/certificate.pem",
			"pid": "wired.pid", "files": "files", "user": NSUserName(), "name": "Harbor Lights"] {
			XCTAssertEqual(config.string(forKey: key), value, key)
		}

		XCTAssertEqual(read("users").data(using: .utf8), before["users"])
		XCTAssertEqual(read("groups").data(using: .utf8), before["groups"])
		XCTAssertFalse(FileManager.default.fileExists(atPath: path("other groups")))
		XCTAssertTrue(try String(config.string(forKey: "banner")).wholeMatch(of: /banner-\d+\.png/) != nil && files().keys.contains(config.string(forKey: "banner")))
		XCTAssertEqual(try files().keys.count { $0.hasPrefix("banner-") }, 1)
		XCTAssertEqual(outcome.replaced.count, 1)
		model.config.read()
		try await start(model)
		_ = try await look(model, password: "secret")
	}

	/// Paths that somebody has written by hand, and that the server understands.
	func testUnusualSpelling() async throws {
		_ = try await makeServer()

		let config = try config(), files = FileManager.default
		let settings = ["users": "./users", "database": "./db//database", "picture folder": "media/pictures/", "groups": path("") + "//more/./groups"]

		for (key, value) in settings {
			let place = path(value)

			try files.createDirectory(atPath: (place as NSString).deletingLastPathComponent, withIntermediateDirectories: true)

			if key != "users" { try files.moveItem(atPath: path(config.string(forKey: key)), toPath: place) }

			config.setString(value, forKey: key)
		}

		try config.save()

		let before = try contents().keys.filter { $0.hasPrefix("db/") || $0.hasPrefix("media/") || $0.hasPrefix("more/") }.sorted()

		XCTAssertGreaterThan(before.count, 3)
		try backUp()
		_ = try restore()

		for (key, value) in settings {
			XCTAssertEqual(try self.config().string(forKey: key), value, key)
		}

		XCTAssertEqual(try contents().keys.filter { $0.hasPrefix("db/") || $0.hasPrefix("media/") || $0.hasPrefix("more/") }.sorted(), before)

		for name in ["database", "pictures", "groups"] {
			XCTAssertFalse(files.fileExists(atPath: path(name)), name)
		}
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

	/// The data folder is on another volume, as the application support folder of a user can be.
	func testLinkToTheDataFolder() async throws {
		let link = folder.appending(path: "Link")

		try FileManager.default.createDirectory(at: folder.appending(path: "Data"), withIntermediateDirectories: false)
		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: "Data"))
		Self.useFolder(link.appending(path: folder.lastPathComponent))
		WCSettings.shared().reload()
		_ = try await makeServer()
		try write("text", to: "files/Text.txt")
		try backUp(includesFiles: true)

		// Paths of files that are there, and of others that are not.
		try changeSettings { $0.setString(link.path + "/" + folder.lastPathComponent + "/users", forKey: "users") }
		_ = try await replaceServer()
		_ = try restore()

		for name in ["users", "news.original"] {
			XCTAssertTrue(Files.exists(path(name)), name)
		}

		XCTAssertEqual(read("files/Text.txt"), "text")
		XCTAssertEqual(try config().string(forKey: "files"), "files")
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

		// What the server and the application put aside has pictures that not everybody may see, and accounts.
		for name in ["pictures.old", "Pictures.old", "pictures 2027-01-04 20.15.00.unused", "database.old", "news.old", "etc.old", ".hidden", "other/.hidden",
			"Replaced Files/2027-01-04 20.15.00", "wired.log.old"] {
			try FileManager.default.createDirectory(atPath: self.path(name), withIntermediateDirectories: true)
			XCTAssertEqual(place(name, includesFiles: false), current, name)
			XCTAssertTrue(place(name).hasPrefix(current + " 2"), name)
		}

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

	/// Windows stores what it doesn't allow in a name as other characters, which are still there after the backup was copied to a Mac.
	func testNamesFromWindows() async throws {
		_ = try await makeServer()

		let names = ["Is it?.txt": "Is it\u{F03F}.txt", "a:b. ": "a\u{F03A}b.\u{F020}", "aux.txt": "au\u{F078}.txt", "Icon\r": "Icon\u{F00D}"]

		try FileManager.default.createDirectory(atPath: path("files/What?"), withIntermediateDirectories: false)

		for name in names.keys {
			try write(name, to: "files/What?/" + name)
		}

		try backUp(includesFiles: true)

		for (name, stored) in names {
			try FileManager.default.moveItem(atPath: url.path + "/files/What?/" + name, toPath: url.path + "/files/What?/" + stored)
		}

		try FileManager.default.moveItem(atPath: url.path + "/files/What?", toPath: url.path + "/files/What\u{F03F}")
		_ = try await replaceServer()
		_ = try restore()

		for name in names.keys {
			XCTAssertEqual(read("files/What?/" + name), name)
		}
	}
}
