import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// A backup that somebody else has made, and what it is after.
class HostileBackupTestCase: RestoreTestCase {
	var secret: URL { folder.appending(path: "Secret") }

	func makeHostileBackup() async throws {
		_ = try await makeServer()
		try backUp()
		_ = try await replaceServer()
		try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
		try Data("secret".utf8).write(to: secret.appending(path: "Text.txt"))
	}

	func changeFile(_ name: String, _ change: (inout Data) -> Void) throws {
		var data = try Data(contentsOf: url.appending(path: name))

		change(&data)
		try data.write(to: url.appending(path: name))
		try manipulate()
	}
}
