import Foundation
import SQLite3
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// What is needed to reset a server, and to find what was replaced.
class ResetTestCase: ServerAppTestCase {
	func reset(_ model: ServerModel, _ kind: ServerReset.Kind) async throws -> ServerReset.Contents {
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

	/// The folder with what was replaced last.
	func replacedFolder(line: UInt = #line) throws -> URL {
		let url = try XCTUnwrap(prompter.replaced.last?.first, "\(prompter.errors)", line: line)
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

		XCTAssertEqual(url.deletingLastPathComponent().path, path("Replaced Files"), line: line)
		XCTAssertNotNil(url.lastPathComponent.wholeMatch(of: /\d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d( \d+)?/), url.path, line: line)
		XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700, line: line)

		return url
	}

	/// What the server writes whenever it runs.
	let ownFiles = /database.*|files\.index~?|wired\.(log|status|pid|launchd\.plist)|etc\/certificate\.pem|.*\.unused.*/

	/// A server with a chat that is older than it would be kept with the default settings, and everything else.
	func makeOldServer() async throws -> ServerModel {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try await stop(model)
		try write("banner", to: "banner-1.png")
		try FileManager.default.removeItem(atPath: path("banlist"))

		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		config.setString("banner-1.png", forKey: "banner")
		config.setString("31536000", forKey: "history time")
		try config.save()
		execute("UPDATE entries SET time = time - 2592000", at: path("database"))

		return model
	}

	func execute(_ statement: String, at path: String, line: UInt = #line) {
		var database: OpaquePointer?

		XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK, line: line)
		XCTAssertEqual(sqlite3_exec(database, statement, nil, nil, nil), SQLITE_OK, line: line)
		sqlite3_close(database)
	}

	/// Without what is written by reading the database, by a server that refuses to start and by putting files back.
	func contentsWithoutLogs() throws -> [String: Data] {
		try contents().filter { $0.key.wholeMatch(of: /database-(wal|shm)|wired\.(log|launchd\.plist)|.*\.unused.*/) == nil }
	}

	/// Two steps for each file that is replaced: first it gets a second name. Returns whether these were all steps.
	func carryOut(_ moves: [FileExchange.Move], steps: Int, in folder: URL) throws -> Bool {
		for move in moves.prefix(steps / 2) {
			try FileExchange.carryOut(move, in: folder)
		}

		if !steps.isMultiple(of: 2), steps / 2 < moves.count, let savedPath = moves[steps / 2].savedPath, moves[steps / 2].newPath != nil {
			link(FileExchange.absolutePath(moves[steps / 2].path), folder.appending(path: savedPath).path)
		}

		return steps / 2 >= moves.count
	}

	/// The application, after it has crashed.
	func openAgain(line: UInt = #line) async throws {
		let count = prompter.recoveries.count
		let model = makeModel()

		model.open()
		try await wait { model.isLoaded }
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)", line: line)
		XCTAssertEqual(prompter.recoveries.count, count + 1, line: line)
	}
}
