import Foundation
import SQLite3
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// Backups that somebody else has made to get at the files of whoever restores them, with lists that are right. The server which
/// they give may be a strange one, but it stays in its data folder and in the shared folder that the dialog has named.
final class HostileBackupTests: HostileBackupTestCase {
	/// The accounts of the backup, one of which would find the files beside the shared ones.
	func testFoldersOfAccounts() async throws {
		try await makeHostileBackup()
		try FileManager.default.createDirectory(atPath: path("files/Secret"), withIntermediateDirectories: false)
		try write("text", to: "files/Shared.txt")
		try write("text", to: "files/Secret/Shared.txt")

		for (isGroup, folder) in [(false, "../../Secret"), (false, "/.."), (true, ".."), (false, "..\u{0}/x"), (true, "x/../../..")] {
			// A guest who may do everything with files, and has this folder, or gets it from a group.
			var fields = Array(repeating: "1", count: 11) + Array(repeating: "0", count: 12) + [isGroup ? folder : ""]

			try changeFile("groups") { $0 = Data((["strangers"] + fields).joined(separator: ":").utf8) + Data("\n".utf8) }
			fields[fields.count - 1] = isGroup ? "" : folder
			try changeFile("users") { data in
				let others = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("guest:") }
				let guest = (["guest", "", isGroup ? "strangers" : ""] + fields).joined(separator: ":")

				data = Data((others + [Substring(guest)]).joined(separator: "\n").utf8) + Data("\n".utf8)
			}
			_ = try restore()
			XCTAssertFalse(read(isGroup ? "groups" : "users").contains(".."), folder)

			let model = makeModel()

			model.open()
			try await start(model)

			let found = try JSONDecoder().decode([String].self, from: await runSession("list", model, password: ""))

			XCTAssertTrue(found.contains("/Shared.txt"), "\(folder): \(found)")
			XCTAssertFalse(found.contains { $0.contains("Text.txt") || $0.contains("wired.conf") }, "\(folder): \(found)")
			try await stop(model)
		}
	}

	/// The database has paths as well. The server deletes the files of pictures that nobody needs any more.
	func testPathsInTheDatabase() async throws {
		try await makeHostileBackup()

		var database: OpaquePointer?

		XCTAssertEqual(sqlite3_open(url.path + "/database", &database), SQLITE_OK)
		XCTAssertEqual(sqlite3_exec(database, "UPDATE pictures SET file = 'Attachments/../../../Secret/Text.txt', deleted = 1", nil, nil, nil), SQLITE_OK)
		sqlite3_close(database)
		try manipulate()
		_ = try restore()

		let model = makeModel()

		model.open()
		try await start(model)
		_ = try await look(model, password: "secret")
		try await stop(model)
		XCTAssertEqual(try String(contentsOf: secret.appending(path: "Text.txt"), encoding: .utf8), "secret")
	}

	/// The server follows an alias like a link.
	func testAliases() async throws {
		_ = try await makeServer()
		try write("text", to: "files/Text.txt")
		try backUp(includesFiles: true)
		_ = try await replaceServer()
		try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)

		let file = url.appending(path: "files/Text.txt"), text = try Data(contentsOf: file)

		try URL.writeBookmarkData(secret.bookmarkData(options: .suitableForBookmarkFile), to: file)
		try manipulate()
		try expectRefusal()
		try FileManager.default.removeItem(at: file)
		try text.write(to: file)

		// Its attributes can come in a file of their own.
		try manipulate { _, files in
			let index = try XCTUnwrap(files.firstIndex { $0["path"] as? String == "files/Text.txt" })

			try FileManager.default.moveItem(at: file, to: url.appending(path: "files/._Text.txt"))
			files[index]["path"] = "files/._Text.txt"
		}
		try expectRefusal()
	}
}
