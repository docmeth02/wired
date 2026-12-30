import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That nothing is lost and the server runs again, whenever a reset ends early.
final class ResetRecoveryTests: ResetTestCase {
	/// Nothing of what a server has written after an interruption is lost, and the server runs again.
	func testRecovery() async throws {
		_ = try await makeOldServer()

		let before = try contents()
		let reset = try ServerReset(.server)
		let folder = try FileExchange.createFolder()

		for move in try reset.prepare(in: folder, password: "new password", wasRunning: true) {
			try FileExchange.carryOut(move, in: folder)
		}

		execute("PRAGMA journal_mode = WAL; CREATE TABLE new (id)", at: path("database"))
		try write("new", to: "news.original")
		try await openAgain()
		XCTAssertTrue(WCServer.shared().isRunning())

		let after = try contents()

		XCTAssertEqual(after.filter { before.keys.contains($0.key) && $0.key.wholeMatch(of: ownFiles) == nil },
			before.filter { $0.key.wholeMatch(of: ownFiles) == nil })

		let unused = try XCTUnwrap(prompter.recoveries.last)

		for name in ["database", "database-wal", "news.original"] {
			let url = try XCTUnwrap(unused.first { $0.lastPathComponent.hasPrefix(name + " ") }, name)

			XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), name)

			if name == "database" {
				XCTAssertEqual(try query("SELECT name FROM sqlite_master", at: url.path), "new")
			} else if name == "news.original" {
				XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "new")
			}
		}
	}

	/// A server that was switched off stays off, unless the system would have started it at a login since.
	func testServerThatWasSwitchedOff() async throws {
		let model = try await makeOldServer()

		model.config.setStartsAtLogin(true)
		XCTAssertTrue(model.config.startsAtLogin)

		defer { model.config.setStartsAtLogin(false) }

		for isRestarted in [false, true] {
			let folder = try FileExchange.createFolder()

			_ = try ServerReset(.settings).prepare(in: folder)

			if isRestarted {
				let url = folder.appending(path: "Moved Files.plist")
				let list = try XCTUnwrap(NSMutableDictionary(contentsOf: url))

				XCTAssertNotEqual(list["bootSession"] as? String, "")
				list["bootSession"] = "an earlier one"
				try list.write(to: url)
			}

			try await openAgain()
			XCTAssertEqual(WCServer.shared().isRunning(), isRestarted)
		}
	}

	/// The data folder as it is now takes the place of the one at the end, as if the computer had crashed.
	private func crash(with snapshot: URL) async throws {
		if WCServer.shared().isRunning() {
			try WCServer.shared().stop()
		}

		try FileManager.default.removeItem(atPath: path(""))
		try FileManager.default.moveItem(atPath: snapshot.path, toPath: path(""))
		XCTAssertFalse(WCServer.shared().isRunning())
	}

	/// The application is killed when it has just stopped the server, or before it starts it again.
	func testServerThatWasStopped() async throws {
		let model = try await openModel()
		let snapshot = folder.appending(path: "Snapshot"), data = URL(filePath: path(""))

		try await start(model)
		// The server gives each account an identity when it starts.
		try await wait { self.read("users").contains("id=") }

		let users = read("users")
		let outcome = FileExchange.perform { _, _ in
			XCTAssertFalse(WCServer.shared().isRunning())
			try FileManager.default.copyItem(at: data, to: snapshot)

			throw WCErrorWithDescription("Killed", "")
		}

		XCTAssertEqual(outcome.errors.map(\.localizedDescription), ["Killed"])
		XCTAssertFalse(outcome.isStuck)
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: path("Replaced Files")), [])
		try await crash(with: snapshot)
		try await openAgain()
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertEqual(read("users"), users)

		// The server takes a moment to start, and until then the name of the folder says so.
		let folders = path("Replaced Files")
		let copying = Task.detached {
			while !Task.isCancelled {
				if try FileManager.default.contentsOfDirectory(atPath: folders).contains(where: { $0.hasSuffix(".replaced") }) {
					XCTAssertFalse(WCServer.shared().isRunning())
					try FileManager.default.copyItem(at: data, to: snapshot)

					return
				}

				usleep(1000)
			}
		}

		XCTAssertEqual(ServerReset.perform(.accounts, password: "new password").errors.count, 0)
		copying.cancel()
		try await copying.value
		XCTAssertFalse(FileExchange.isUnfinished)

		let count = prompter.replaced.count, recoveries = prompter.recoveries.count

		try await crash(with: snapshot)
		XCTAssertTrue(FileExchange.isUnfinished)

		let newModel = makeModel()

		newModel.open()
		try await wait { newModel.isLoaded }
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertFalse(FileExchange.isUnfinished)
		XCTAssertEqual(prompter.replaced.count, count + 1)
		XCTAssertEqual(prompter.recoveries.count, recoveries)
		XCTAssertNotEqual(read("users"), users)
		XCTAssertEqual(try String(contentsOf: replacedFolder().appending(path: "users"), encoding: .utf8), users)
	}

	/// Everything was put back, or nothing moved yet. What the server has written since stays.
	func testServerThatWasNotStartedAgain() async throws {
		_ = try await makeOldServer()

		let unfinishedFolder = try FileExchange.createFolder()

		_ = try ServerReset(.server).prepare(in: unfinishedFolder, password: "new password", wasRunning: true)
		try write("10.1.2.3\n", to: "banlist")
		try FileManager.default.moveItem(at: unfinishedFolder, to: unfinishedFolder.deletingPathExtension().appendingPathExtension("prepared"))

		let users = read("users")

		try await openAgain()
		XCTAssertTrue(WCServer.shared().isRunning())
		XCTAssertEqual(read("banlist"), "10.1.2.3\n")
		XCTAssertEqual(read("users"), users)
		XCTAssertEqual(try contents().keys.filter { $0.contains(".new") || $0.contains(".unused") || $0.hasPrefix("Replaced Files") }, [])
	}

	/// Somebody without the application, or without a list that can be read, can do it by hand as in the guides.
	func testRecoveryByHand() async throws {
		_ = try await makeOldServer()

		let before = try contentsWithoutLogs()

		for guide in ["linux", "docker"] {
			let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs/\(guide).md")
			let command = try XCTUnwrap(String(contentsOf: url, encoding: .utf8).firstMatch(of: /for from in .*; done(?=')/)).output

			for kind in ServerReset.Kind.allCases {
				let reset = try ServerReset(kind)
				let folder = try FileExchange.createFolder()
				let moves = try reset.prepare(in: folder, password: "new password")

				_ = try carryOut(moves, steps: moves.count, in: folder)

				let process = Process()

				process.executableURL = URL(filePath: "/bin/sh")
				process.arguments = ["-c", String(command)]
				process.currentDirectoryURL = URL(filePath: path(""))
				try process.run()
				process.waitUntilExit()
				XCTAssertEqual(process.terminationStatus, 0)
				XCTAssertFalse(FileExchange.isUnfinished)

				let after = try contentsWithoutLogs()

				for (name, data) in before {
					XCTAssertEqual(after[name], data, "\(guide), \(kind): \(name)")
				}
			}
		}

		let folder = try FileExchange.createFolder()

		try "no list".write(to: folder.appending(path: "Moved Files.plist"), atomically: true, encoding: .utf8)
		XCTAssertThrowsError(try FileExchange.recover()) { error in
			XCTAssertTrue((error as NSError).localizedRecoverySuggestion?.contains("by hand") == true, "\(error)")
		}
		XCTAssertTrue(FileExchange.isUnfinished)
	}

	/// The list still leads to the files if the folder has another path since.
	func testDataFolderThatWasMoved() async throws {
		_ = try await makeOldServer()

		let before = try contentsWithoutLogs()
		let reset = try ServerReset(.server)
		let unfinishedFolder = try FileExchange.createFolder()

		for move in try reset.prepare(in: unfinishedFolder, password: "new password") {
			try FileExchange.carryOut(move, in: unfinishedFolder)
		}

		// The name is that of the launch agent of the test.
		let newFolder = folder.appending(path: "Moved/\(UUID().uuidString)")

		try FileManager.default.createDirectory(at: newFolder.deletingLastPathComponent(), withIntermediateDirectories: true)
		try FileManager.default.moveItem(atPath: path(""), toPath: newFolder.path)
		Self.useFolder(newFolder)
		WCSettings.shared().reload()
		try await openAgain()
		XCTAssertEqual(try contentsWithoutLogs(), before)
	}
}
