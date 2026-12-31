import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That the settings of a backup, whatever is in them, lead the server to nothing but its own places.
final class HostileSettingsTests: HostileBackupTestCase {
	/// All settings of files that the restore writes or the server does, and their usual values.
	private let places = ["users": "users", "groups": "groups", "news": "news", "banlist": "banlist", "certificate": "etc/certificate.pem",
		"picture folder": "pictures", "database": "database", "status": "wired.status", "pid": "wired.pid", "index": "files.index"]

	/// Restores it, and looks at what the server reads then.
	private func expectUsualPlaces(_ message: String, line: UInt = #line) throws {
		let restore = try ServerRestore(url, progress: Progress()), filesPath = restore.contents.filesPath

		XCTAssertEqual(restore.perform(progress: Progress()).errors.map { "\($0)" }, [], message, line: line)

		let settings = try settings(readByServerFrom: Data(contentsOf: URL(filePath: path("etc/wired.conf"))))
		let values = Dictionary(settings.map { ($0.key, String(decoding: $0.value, as: UTF8.self)) }) { $1 }

		for (key, value) in places {
			XCTAssertEqual(values[key], value, "\(message): \(key)", line: line)
		}

		XCTAssertEqual(Files.resolved(path(values["files"] ?? "")), filesPath, message, line: line)
		XCTAssertEqual(filesPath, Files.resolved(path("files")), message, line: line)
		XCTAssertEqual(values["attachments folder"].map { $0.contains("/") || $0.hasPrefix(".") }, false, message, line: line)
	}

	/// Lines that one of both could read in another way, after and before those with harmless values.
	func testHiddenSettings() async throws {
		try await makeHostileBackup()

		let settings = try Data(contentsOf: url.appending(path: "wired.conf"))
		let lines = ["%@ = /", "\t%@=/", " %@ = ../Secret", "%@ =\u{301}/", "\u{A0}%@ = /", "%@\u{A0}= /", "\u{FEFF}%@ = /", "# x\u{2028}%@ = /",
			"# x\u{85}%@ = /", "%@ = ~/", "%@ = files/../../Secret", "%@ = ./../Secret", "%@ = //", "%@ = .", "\u{301}%@ = /"]

		for line in lines {
			let hidden = (places.keys + ["files", "attachments folder"]).sorted().flatMap { [$0, $0.uppercased(), $0.replacing("s", with: "\u{17F}")] }
				.map { line.replacing("%@", with: $0) }.joined(separator: "\n") + "\n"

			for isFirst in [false, true] {
				try changeFile("wired.conf") { $0 = isFirst ? Data(hidden.utf8) + settings : settings + Data(hidden.utf8) }
				try expectUsualPlaces(line.debugDescription + (isFirst ? " first" : ""))
			}
		}

		for line in ["fi\u{0}les = /", "files\u{0} = /", "\u{0}files = /", "files = files\u{0}/..", "\u{B}files = /", "name = x\rfiles = /", "\u{C}files = /", "\u{1}files = /"] {
			try changeFile("wired.conf") { $0 = settings + Data((line + "\n").utf8) }
			try expectRefusal("The settings in the backup can’t be used")
		}
	}

	/// The file can be on a server of somebody else, which gives another one each time.
	func testSettingsThatChange() async throws {
		try await makeHostileBackup()

		let restore = try ServerRestore(url, progress: Progress()), size = try Data(contentsOf: url.appending(path: "wired.conf")).count
		let other = "files = \(secret.path)\nusers = \(secret.path)/Text.txt\n"

		try Data(other.padding(toLength: size, withPad: "\n", startingAt: 0).utf8).write(to: url.appending(path: "wired.conf"))
		XCTAssertEqual(restore.perform(progress: Progress()).errors.map { "\($0)" }, [])
		XCTAssertEqual(try config().string(forKey: "name"), "Harbor Lights")
		XCTAssertEqual(try config().string(forKey: "files"), "files")
		XCTAssertEqual(try config().string(forKey: "users"), "users")

		// The other files are compared again when they are copied.
		try changeSettings { $0.setString("files", forKey: "files") }

		for name in ["users", "pictures/.wired-pictures", "database"] {
			let original = folder.appending(path: "Original.wiredbackup")

			try? FileManager.default.removeItem(at: original)
			try FileManager.default.copyItem(at: url, to: original)

			let restore = try ServerRestore(url, progress: Progress())

			let before = try files()
			var data = try Data(contentsOf: url.appending(path: name))

			data[data.count / 2] ^= 1
			try data.write(to: url.appending(path: name))
			XCTAssertEqual(restore.perform(progress: Progress()).errors.map(\.localizedDescription), ["The backup is damaged"], name)
			XCTAssertEqual(try files(), before, name)
			try FileManager.default.removeItem(at: url)
			try FileManager.default.moveItem(at: original, to: url)
		}
	}

	/// The log is no setting of the server, and neither are those of the application. All others are free, but not for a backup.
	func testPlacesOfOtherFiles() async throws {
		try await makeHostileBackup()

		try WCSettings.shared().setLogFile("own.log", lines: 0)

		let settingsFile = (WCSettings.path() as NSString).lastPathComponent

		for place in ["own.log", settingsFile, "Replaced Files", "Replaced Files/x", "etc/wired.conf", "etc/wired.conf.previous", "own", "own/file", "files/users", "Files/x", ".hidden", "wired.launchd.plist"] {
			try changeSettings { config in
				for key in places.keys { config.setString(place, forKey: key) }
			}
			try expectUsualPlaces(place)
		}

		// They stay where this server has them.
		let config = try config()

		try FileManager.default.createDirectory(atPath: path("own"), withIntermediateDirectories: true)
		try FileManager.default.moveItem(atPath: path("users"), toPath: path("own/users"))
		config.setString("own/users", forKey: "users")
		try config.save()
		try changeSettings { $0.setString("own/users", forKey: "users") }
		_ = try restore()
		XCTAssertEqual(try self.config().string(forKey: "users"), "own/users")
	}
}
