import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// That the application finds the same in a file with settings as the server. Otherwise a backup could hide something from it.
final class SettingsFileTests: ServerAppTestCase {
	private typealias Setting = (key: String, value: Data)

	override func setUp() async throws {
		try await super.setUp()
		try WCInstaller.installDefaults()
	}

	private func settings(readByApplicationFrom data: Data) throws -> [Setting] {
		let file = folder.appending(path: "Test.conf"), knownKeys = try BackupSettings.knownKeys()

		try data.write(to: file)

		return (try WCConfig(contentsOfFile: file.path).lines() as! [String]).compactMap { line in
			WCConfig.key(ofLine: line).flatMap { knownKeys.contains($0) ? ($0, Data(WCConfig.value(ofLine: line).utf8)) : nil }
		}
	}

	private func settings(restoredFrom data: Data) throws -> Data {
		let file = folder.appending(path: UUID().uuidString)

		_ = try BackupSettings(data).createConfig(at: file.path)

		return try Data(contentsOf: file)
	}

	private func compare(_ settings: [Setting], _ others: [Setting], _ message: String, line: UInt = #line) {
		XCTAssertEqual(settings.count, others.count, message, line: line)

		for (setting, other) in zip(settings, others) where setting != other {
			return XCTFail("\(message): \(setting.key) = \(setting.value.debugDescription) \(Array(setting.value)), but \(other.key) = \(Array(other.value))", line: line)
		}
	}

	/// Every combination of what could be read differently, in each part of a line.
	func testEveryLineIsReadInTheSameWay() throws {
		let starts = ["", " ", "\t ", "#", " #", "\u{A0}", "\u{FEFF}", "\u{B}", "\u{C}", "\r", "\u{1}", "\u{301}", "\u{200B}", "\u{3000}", "\u{85}", "\u{2028}"]
		let names = ["name", "NAME", "Users", "u\u{17F}ers", "banlist", "tracker", "trac\u{212A}er", "picture folder", "picture\u{A0}folder", "na\u{301}me", "files\u{7F}"]
		let signs = ["=", " = ", "\t=\t", "\u{A0}=\u{A0}", "=\u{301}", "\u{B}=\u{B}", "==", "=\r", "\u{338}="]
		let values = ["x", "", "a \u{A0}", "\u{301}x", "#x", "~/x", "../x", "x # y", "a\u{2028}name = y", "a\u{85}files = /", "\u{C}x\u{1F}", "\"x\"", "\\"]
		let ends = ["\n", "\r\n", "\r\r\n", " \n", "\u{301}\n"]
		var data = Data(), harmless = Data()

		for start in starts {
			for name in names {
				for sign in signs {
					for value in values {
						for end in ends {
							let line = Data((start + name + sign + value + end).utf8)

							data += line

							if BackupSettings.lineWithControlCharacter(in: line) == nil { harmless += line }
						}
					}
				}
			}
		}

		let server = try settings(readByServerFrom: data)

		XCTAssertGreaterThan(server.count, 5_000)
		compare(try settings(readByApplicationFrom: data), server, "application")
		XCTAssertThrowsError(try BackupSettings(data))

		let restored = try settings(restoredFrom: harmless), before = try settings(readByServerFrom: harmless)

		XCTAssertGreaterThan(before.count, 2_000)
		compare(try settings(readByServerFrom: restored), before, "restored")
		compare(try settings(readByApplicationFrom: restored), before, "restored, application")
	}

	/// Of several lines with the same setting, the last one counts, however it is written. Others add to each other.
	func testSettingsThatAreThereTwice() throws {
		let data = Data("files = one\nFiles=two\n# files = three\ntracker = wiredtracker://a/\nusers = x\nTRACKER = wiredtracker://b/\n files = four\r\nUSERS =\n".utf8)
		let file = folder.appending(path: "Test.conf"), server = try settings(readByServerFrom: data)

		try data.write(to: file)

		let config = try WCConfig(contentsOfFile: file.path)

		for key in ["files", "users"] {
			XCTAssertEqual(config.string(forKey: key), String(decoding: try XCTUnwrap(server.last { $0.key == key }).value, as: UTF8.self), key)
		}

		XCTAssertEqual(config.array(forKey: "tracker") as? [String], server.filter { $0.key == "tracker" }.map { String(decoding: $0.value, as: UTF8.self) })

		// None of them stays when it is changed.
		config.setString("five", forKey: "files")
		try config.save()
		XCTAssertEqual(try settings(readByServerFrom: Data(contentsOf: file)).filter { $0.key == "files" }.map(\.value), [Data("five".utf8)])
	}

	/// In another encoding, the application takes each octet for a character, and the server gets these.
	func testOtherEncoding() throws {
		let restored = try settings(restoredFrom: Data("# \u{FC}\nname = M\u{FC}ller\nfiles = x\n".unicodeScalars.map { UInt8($0.value) }))

		XCTAssertEqual(String(decoding: restored, as: UTF8.self), "# ü\nname = Müller\nfiles = x\n")
	}

	/// What the user has written stays, and what this version doesn't know becomes a comment.
	func testComments() throws {
		let text = "# A comment ä\n\n  # another\nname = a = b # c\n\tport=4000\nfuture thing = 1\n#url = x\nno setting\n"

		XCTAssertEqual(String(decoding: try settings(restoredFrom: Data(text.utf8)), as: UTF8.self),
			"# A comment ä\n\n  # another\nname = a = b # c\nport = 4000\n# future thing = 1\n#url = x\nno setting\n")
		XCTAssertEqual(String(decoding: try settings(restoredFrom: Data("# a\u{0}\u{1B}\r\nname = x".utf8)), as: UTF8.self), "# a\nname = x\n")
	}

	/// A line ends for the server where a zero is.
	func testControlCharacters() throws {
		for line in ["fi\u{0}les = /", "files\u{0} = /", "\u{0}files = /", "files = \u{0}/", "\u{B}files = /", "name = a\rfiles = /", "name = a\u{7F}"] {
			XCTAssertThrowsError(try BackupSettings(Data("name = x\n\(line)\n".utf8)), line.debugDescription) {
				XCTAssertEqual($0.localizedDescription, "The settings in the backup can’t be used")
				XCTAssertEqual(($0 as NSError).localizedRecoverySuggestion, "Line 2 has a control character. Nothing was changed.")
			}
		}

		// The server uses nothing of such a line either.
		for line in ["files\u{0}x = /", "files = /\u{0}x"] {
			XCTAssertFalse(try settings(readByServerFrom: Data("\(line)\n".utf8)).contains { $0.key == "files" }, line.debugDescription)
		}
	}

	func testAllSettingsAreKnown() throws {
		let sources = URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_SERVER_SOURCES"], "run this with ctest"))
		let source = try String(contentsOf: sources.appending(path: "../wired/wired/settings.c"), encoding: .utf8)
		let table = try XCTUnwrap(source.firstMatch(of: /wd_wi_settings_spec\[\] = \{(?s:.*?)\n\};/)?.output)
		let keys = Set(table.matches(of: /\t\{ "([^"]+)",/).map { String($0.1) })

		XCTAssertGreaterThan(keys.count, 40)
		XCTAssertEqual(try BackupSettings.knownKeys(), keys)
	}
}
