import CryptoKit
import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// A backup in the folder of the test, and what else is needed to restore it.
class RestoreTestCase: ServerAppTestCase {
	var url: URL { folder.appending(path: "Test.wiredbackup") }

	@discardableResult
	func backUp(includesFiles: Bool = false) throws -> URL {
		try ServerBackup(url: url, includesFiles: includesFiles, progress: Progress()).write().url
	}

	func restore(line: UInt = #line) throws -> FileExchange.Outcome {
		let outcome = try ServerRestore(url, progress: Progress()).perform(progress: Progress())

		XCTAssertEqual(outcome.errors.map { "\($0)" }, [], line: line)
		XCTAssertFalse(outcome.isStuck, line: line)

		return outcome
	}

	/// The server writes its number when it is ready, some time after it was started.
	func pid() async throws -> String {
		try await wait { !self.read("wired.pid").isEmpty }

		return read("wired.pid")
	}

	/// Changes the list of the backup, whose checksums are right again afterwards.
	func manipulate(_ change: (inout [String: Any], inout [[String: Any]]) throws -> Void = { _, _ in }) throws {
		let path = url.appending(path: "Backup.plist")
		var list = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: path), format: nil) as? [String: Any])
		var files = try XCTUnwrap(list["files"] as? [[String: Any]])

		for index in files.indices where files[index]["size"] != nil {
			guard let name = files[index]["path"] as? String, let data = try? Data(contentsOf: url.appending(path: name)) else { continue }

			files[index]["size"] = data.count
			files[index]["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
		}

		try change(&list, &files)
		list["files"] = files
		try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0).write(to: path)
	}

	func changeSettings(ofBackup change: (WCConfig) -> Void) throws {
		let config = try WCConfig(contentsOfFile: url.path + "/wired.conf")

		change(config)
		try config.save()
		try manipulate()
	}

	func config() throws -> WCConfig {
		try WCConfig(contentsOfFile: path("etc/wired.conf"))
	}

	/// Without what a running server changes at any moment, and what an exchange leaves.
	func files() throws -> [String: Data] {
		try contents().filter { !$0.key.hasPrefix("Replaced Files/") && !["wired.pid", "wired.status", "wired.log", "files.index"].contains($0.key) }
	}

	func leftovers() throws -> [String] {
		try FileManager.default.subpathsOfDirectory(atPath: folder.path)
			.filter { $0.contains(/\.(new|unused|prepared|unfinished|replaced|incomplete)/) }
	}

	func expectRefusal(_ reason: String = "The backup is damaged", line: UInt = #line) throws {
		let before = try contents(), names = try FileManager.default.subpathsOfDirectory(atPath: folder.path)

		XCTAssertThrowsError(try ServerRestore(url, progress: Progress()), line: line) {
			XCTAssertEqual($0.localizedDescription, reason, "\($0)", line: line)
		}
		XCTAssertEqual(try contents(), before, line: line)
		XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: folder.path), names, line: line)
	}

	/// A server that was in use, and is stopped again. Everything about it differs from a new one.
	func makeServer() async throws -> ServerModel {
		let model = try await openModel()

		try await start(model)
		try await runSession("fill", model)
		try await stop(model)
		model.config.name = "Harbor Lights"
		model.config.setBanner(NSImage(systemSymbolName: "star", accessibilityDescription: nil)!)
		XCTAssertTrue(model.save())
		try write("# A comment\n10.1.2.3\n", to: "banlist")
		try write("old news", to: "news.original")
		try write("old authors", to: "news.authors")

		return model
	}

	/// Another server in its place, as on a new Mac.
	func replaceServer() async throws -> ServerModel {
		try WCLaunchAgent.shared().remove()
		try FileManager.default.removeItem(atPath: path(""))
		WCSettings.shared().reload()

		return try await openModel()
	}
}
