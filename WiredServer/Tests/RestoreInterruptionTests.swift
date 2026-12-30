import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That nothing is lost and the server is always one of the two, whenever a restore ends early.
final class RestoreInterruptionTests: RestoreTestCase {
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
}
