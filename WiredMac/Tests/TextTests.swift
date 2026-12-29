import Foundation
import XCTest

@testable import WiredMacKit

/// The texts in the code, which the compiler has collected, and their translations.
final class TextTests: XCTestCase {
	private func folder(_ variable: String) throws -> URL {
		URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment[variable], "run this with ctest"))
	}

	private func catalogue(_ name: String) throws -> Catalogue {
		try Catalogue(contentsOf: folder("WIRED_MAC_SOURCES").appending(path: "\(name).xcstrings"))
	}

	private func sources() throws -> [URL] {
		let folder = try folder("WIRED_MAC_SOURCES")

		return try ["App", "Files", "Link", "Model", "Protocol", "Views"].flatMap { name in
			try FileManager.default.contentsOfDirectory(at: folder.appending(path: name), includingPropertiesForKeys: nil)
		}
	}

	func testAllTextsAreTranslated() throws {
		let catalogue = try catalogue("Localizable")
		let keys = try Catalogue.collectedKeys(of: sources().filter { $0.lastPathComponent != "WiredMacApp.swift" },
			in: folder("WIRED_MAC_TEXTS"))

		XCTAssertGreaterThan(keys.count, 400)
		XCTAssertEqual(keys.subtracting(catalogue.strings.keys).sorted(), [], "not in the catalogue")
		XCTAssertEqual(Set(catalogue.strings.keys).subtracting(keys).sorted(), [], "not used any more")
	}

	func testTranslationsAreComplete() throws {
		for name in ["Localizable", "InfoPlist"] {
			// Such a key is no text itself.
			try catalogue(name).checkTranslations { name == "Localizable" && $0.contains(/^[a-z]+\.[a-z]+$/) }
		}
	}

	/// A count needs plural forms, unless it is only a position or has no noun.
	func testCountsHavePluralForms() throws {
		let exceptions: Set = ["%lld of %@ · %@", "Queued by the server at position %lld"]
		let counts = try catalogue("Localizable").strings.filter { $0.key.contains("%lld") && $0.value.localizations["en"]?.variations == nil }

		XCTAssertEqual(Set(counts.keys), exceptions)
	}

	/// The texts are compiled and found, with the right plural form.
	func testLanguagesOfTheBundle() throws {
		XCTAssertEqual(Set(Bundle.main.localizations).subtracting(["Base"]), Set(Catalogue.translations + ["en"]))

		for (language, one, many) in [("en", "1 file", "2 files"), ("de", "1 Datei", "2 Dateien"), ("fr", "1 fichier", "2 fichiers"),
			("it", "1 documento", "2 documenti"), ("ja", "1 ファイル", "2 ファイル")] {
			let bundle = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init))
			let locale = Locale(identifier: language)

			XCTAssertEqual(String(localized: "\(1) files", bundle: bundle, locale: locale), one)
			XCTAssertEqual(String(localized: "\(2) files", bundle: bundle, locale: locale), many)
		}
	}

	/// The hint for whoever can't create codes leads to a place in Wired Classic Server, with the names that it has there.
	func testNamesInTheServerApp() throws {
		let hint = try XCTUnwrap(catalogue("Localizable").strings.first { $0.key.contains("“new accounts group”") }?.value)
		let server = try Catalogue(contentsOf: folder("WIRED_MAC_SOURCES").appending(path: "../WiredServer/Localizable.xcstrings")).strings

		for language in Catalogue.translations {
			let text = try XCTUnwrap(hint.localizations[language]?.stringUnit?.value)

			for name in ["Advanced", "New Accounts", "Users can create an account", "Never"] {
				let translation = try XCTUnwrap(server[name]?.localizations[language]?.stringUnit?.value)

				XCTAssertTrue(text.contains(translation), "\(translation) in \(language)")
			}
		}
	}

	func testNoTextIsForgotten() throws {
		try Catalogue.checkVerbatimTexts(in: sources())
	}
}
