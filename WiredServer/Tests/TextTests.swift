import Foundation
import XCTest

@testable import WiredServerKit

/// The texts in the code, which the compiler has collected, those of the Objective-C model and their translations.
final class TextTests: XCTestCase {
	private func folder(_ variable: String) throws -> URL {
		URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment[variable], "run this with ctest"))
	}

	private func catalogue(_ name: String) throws -> Catalogue {
		try Catalogue(contentsOf: folder("WIRED_SERVER_SOURCES").appending(path: "\(name).xcstrings"))
	}

	private func files(_ name: String, suffix: String) throws -> [URL] {
		try FileManager.default.contentsOfDirectory(at: folder("WIRED_SERVER_SOURCES").appending(path: name),
			includingPropertiesForKeys: nil).filter { $0.pathExtension == suffix }
	}

	private func sources() throws -> [URL] {
		let shared = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_SERVER_SHARED_SOURCES"], "run this with ctest")

		return try files("Model", suffix: "swift") + files("Views", suffix: "swift") + shared.split(separator: ":").map { URL(filePath: String($0)) }
	}

	func testAllTextsAreTranslated() throws {
		var keys = try Catalogue.collectedKeys(of: sources(), in: folder("WIRED_SERVER_TEXTS"))

		for file in try files("", suffix: "m") {
			for match in try String(contentsOf: file, encoding: .utf8).matches(of: /NSLocalizedString\(@"((?:[^"\\]|\\.)*)"/) {
				keys.insert(match.1.replacingOccurrences(of: "\\\"", with: "\""))
			}
		}

		let catalogue = try catalogue("Localizable")

		XCTAssertGreaterThan(keys.count, 200)
		XCTAssertEqual(keys.subtracting(catalogue.strings.keys).sorted(), [], "not in the catalogue")
		XCTAssertEqual(Set(catalogue.strings.keys).subtracting(keys).sorted(), [], "not used any more")
		XCTAssertEqual(keys.filter { $0.contains("%lld") }, [], "a count needs plural forms")
	}

	func testTranslationsAreComplete() throws {
		for name in ["Localizable", "InfoPlist"] {
			// Such a key is no text itself.
			try catalogue(name).checkTranslations { name == "Localizable" && $0.contains(/^[a-z]+\.[a-z]+$/) }
		}
	}

	/// The texts are compiled and found, also by the Objective-C model.
	func testLanguagesOfTheBundle() throws {
		XCTAssertEqual(Set(Bundle.main.localizations).subtracting(["Base"]), Set(Catalogue.translations + ["en"]))

		let german = try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj").flatMap(Bundle.init))

		XCTAssertEqual(german.localizedString(forKey: "The port number is not valid", value: nil, table: nil), "Die Portnummer ist ungültig")
	}

	func testNoTextIsForgotten() throws {
		try Catalogue.checkVerbatimTexts(in: sources())
	}
}
