import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That everything can be undone at every step of a reset.
final class ResetInterruptionTests: ResetTestCase {
	/// After each step, everything can be undone, also by the next start of the application. A server that is started before
	/// refuses to run.
	func testInterruption() async throws {
		_ = try await makeOldServer()

		for kind in ServerReset.Kind.allCases {
			let before = try contentsWithoutLogs()
			let reset = try ServerReset(kind)
			var step = 0, isLast = false

			while !isLast {
				let folder = try FileExchange.createFolder()
				let moves = try reset.prepare(in: folder, password: "new password")

				XCTAssertTrue(FileExchange.isUnfinished)
				isLast = try carryOut(moves, steps: step, in: folder)
				XCTAssertTrue(FileManager.default.fileExists(atPath: path("etc/wired.conf")), "\(kind), step \(step)")

				if step.isMultiple(of: 2) {
					try FileExchange.undo(folder, keepsNewFiles: false)
				} else {
					XCTAssertThrowsError(try WCServer.shared().start()) { error in
						XCTAssertTrue((error as NSError).localizedRecoverySuggestion?.contains("A reset or a restore of this server was interrupted") == true, "\(error)")
					}
					try await openAgain()
				}

				XCTAssertFalse(FileExchange.isUnfinished)
				XCTAssertEqual(try contentsWithoutLogs(), before, "\(kind), step \(step)")
				step += 1
			}
		}
	}

	/// Undoing can be interrupted as well: the new settings have a second name already, but are still in their place.
	func testInterruptionOfUndoing() async throws {
		_ = try await makeOldServer()

		let before = try contentsWithoutLogs()

		// The new file has a second name, or the old one is in its place again.
		for isBack in [false, true] {
			let reset = try ServerReset(.settings)
			let unfinishedFolder = try FileExchange.createFolder()

			for move in try reset.prepare(in: unfinishedFolder) {
				try FileExchange.carryOut(move, in: unfinishedFolder)
			}

			let unusedPath = path("etc/wired.conf \(unfinishedFolder.deletingPathExtension().lastPathComponent).unused")

			XCTAssertEqual(link(path("etc/wired.conf"), unusedPath), 0)

			if isBack {
				XCTAssertEqual(rename(unfinishedFolder.appending(path: "wired.conf").path, path("etc/wired.conf")), 0)
			}

			try await openAgain()
			XCTAssertEqual(try contentsWithoutLogs(), before)
			XCTAssertEqual(prompter.recoveries.last?.map(\.path), [unusedPath])
			try FileManager.default.removeItem(atPath: unusedPath)
		}
	}

	/// Files on a volume that is not there must not be taken for files that were never moved.
	func testVolumeThatIsNotConnected() async throws {
		let image = folder.appending(path: "Volume.dmg").path
		let volume = folder.appending(path: "Volume")

		func attach() throws {
			try hdiutil("attach", image, "-nobrowse", "-mountpoint", volume.path)
		}

		try hdiutil("create", "-size", "20m", "-fs", "HFS+", "-volname", "Wired Test", image)
		try attach()

		defer { try? hdiutil("detach", volume.path, "-force") }

		let model = try await openModel()
		let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		config.setString(volume.appending(path: "database").path, forKey: "database")
		try config.save()
		model.config.read()
		try await start(model)
		try await runSession("fill", model)
		try await stop(model)

		let before = try contentsWithoutLogs()
		let database = try Data(contentsOf: volume.appending(path: "database"))
		let reset = try ServerReset(.server)
		let unfinishedFolder = try FileExchange.createFolder()

		for move in try reset.prepare(in: unfinishedFolder, password: "new password") {
			try FileExchange.carryOut(move, in: unfinishedFolder)
		}

		XCTAssertFalse(FileManager.default.fileExists(atPath: volume.appending(path: "database").path))
		try hdiutil("detach", volume.path)
		try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)

		let interrupted = try contentsWithoutLogs()

		// First, there is an empty folder in its place, then nothing.
		prompter.onRecoveryError = { [prompter] in
			XCTAssertTrue(prompter.recoveryErrors.last?.localizedRecoverySuggestion?.contains("“\(volume.path)” is missing") == true, "\(prompter.recoveryErrors)")
			XCTAssertTrue(FileExchange.isUnfinished)

			do {
				XCTAssertEqual(try self.contentsWithoutLogs(), interrupted)

				if prompter.recoveryErrors.count == 1 {
					try FileManager.default.removeItem(at: volume)
				} else {
					try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
					try attach()
				}
			} catch {
				XCTFail("\(error)")

				return false
			}

			return true
		}
		try await openAgain()
		XCTAssertEqual(prompter.recoveryErrors.count, 2)
		XCTAssertEqual(try contentsWithoutLogs(), before)
		XCTAssertEqual(try Data(contentsOf: volume.appending(path: "database")), database)

		// Nor does a reset begin without it.
		try hdiutil("detach", volume.path)
		rmdir(volume.path)
		XCTAssertNoThrow(try ServerReset(.settings))
		XCTAssertThrowsError(try ServerReset(.server)) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume.path)” is missing") }

		// It can leave the empty folder where it was.
		try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
		XCTAssertNoThrow(try ServerReset(.settings))
		XCTAssertThrowsError(try ServerReset(.server)) { XCTAssertEqual($0.localizedDescription, "The folder “\(volume.path)” is empty") }
	}
}
