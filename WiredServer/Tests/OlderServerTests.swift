import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That a server which knows nothing about resets does no harm between two steps of one.
final class OlderServerTests: ResetTestCase {
	/// It never has the limits of a new one for the old content.
	func testOlderServerThatRanMeanwhile() async throws {
		_ = try await makeOldServer()

		for kind in ServerReset.Kind.allCases {
			let before = try contents()
			let chat = try query("SELECT COUNT(*), MIN(time) FROM entries", at: path("database"))
			let reset = try ServerReset(kind)
			var step = 0, isLast = false

			while !isLast {
				let folder = try FileExchange.createFolder()
				let moves = try reset.prepare(in: folder, password: "new password")

				isLast = try carryOut(moves, steps: step, in: folder)

				// The new settings would announce the server to other computers.
				if !isLast || kind == .accounts {
					let hiddenFolder = folder.deletingPathExtension()

					try FileManager.default.moveItem(at: folder, to: hiddenFolder)
					try WCServer.shared().start()
					try await wait { self.read("wired.log").contains("Listening") }
					try WCServer.shared().stop()
					try FileManager.default.moveItem(at: hiddenFolder, to: folder)
				}

				try await openAgain()

				let after = try contents()

				for (name, data) in before where name.wholeMatch(of: ownFiles) == nil {
					XCTAssertEqual(after[name], data, "\(kind), step \(step): \(name)")
				}

				XCTAssertEqual(try query("SELECT COUNT(*), MIN(time) FROM entries", at: path("database")), chat, "\(kind), step \(step)")
				step += 1
			}
		}
	}
}
