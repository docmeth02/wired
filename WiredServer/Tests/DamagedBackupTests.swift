import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That a backup which is not what its list says changes nothing.
final class DamagedBackupTests: RestoreTestCase {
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
}
