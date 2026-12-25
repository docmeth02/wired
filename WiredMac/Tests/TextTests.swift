import Foundation
import XCTest

@testable import WiredMacKit

/// The texts in the code, which the compiler has collected, and their translations.
final class TextTests: XCTestCase {
	private struct Catalogue: Decodable {
		struct Text: Decodable {
			let localizations: [String: Localization]
		}

		struct Localization: Decodable {
			let stringUnit: Unit?
			let variations: Variations?

			var plurals: [String: Form] { variations?.plural ?? [:] }
			var values: [String] { stringUnit.map { [$0.value] } ?? plurals.values.map(\.stringUnit.value) }
		}

		struct Variations: Decodable {
			let plural: [String: Form]
		}

		struct Form: Decodable {
			let stringUnit: Unit
		}

		struct Unit: Decodable {
			let value: String
		}

		let strings: [String: Text]
	}

	private struct CollectedTexts: Decodable {
		struct Text: Decodable {
			let key: String
		}

		let tables: [String: [Text]]
	}

	private let languages = ["de", "fr", "it", "ja"]

	private func folder(_ variable: String) throws -> URL {
		URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment[variable], "run this with ctest"))
	}

	private func catalogue(_ name: String) throws -> Catalogue {
		try JSONDecoder().decode(Catalogue.self, from: Data(contentsOf: folder("WIRED_MAC_SOURCES").appending(path: "\(name).xcstrings")))
	}

	private func sources() throws -> [URL] {
		let folder = try folder("WIRED_MAC_SOURCES")

		return try ["App", "Files", "Link", "Model", "Protocol", "Views"].flatMap { name in
			try FileManager.default.contentsOfDirectory(at: folder.appending(path: name), includingPropertiesForKeys: nil)
		}
	}

	/// The types of the placeholders in the order of the arguments.
	private func placeholders(of text: String) -> [String] {
		var next = 0
		var found: [Int: String] = [:]

		for match in text.matches(of: /%(?:(\d+)\$)?(@|lld)/) {
			let position = match.1.flatMap { Int($0) } ?? next + 1

			next = match.1 == nil ? position : next
			found[position] = String(match.2)
		}

		return found.sorted { $0.key < $1.key }.map(\.value)
	}

	func testAllTextsAreTranslated() throws {
		let texts = try folder("WIRED_MAC_TEXTS")
		let catalogue = try catalogue("Localizable")
		var keys: Set<String> = []

		// The compiler does not remove what it has written for sources that are gone.
		for source in try sources() where source.lastPathComponent != "WiredMacApp.swift" {
			let file = texts.appending(path: source.deletingPathExtension().lastPathComponent + ".stringsdata")
			let collected = try JSONDecoder().decode(CollectedTexts.self, from: Data(contentsOf: file))

			XCTAssertTrue(Set(collected.tables.keys).isSubset(of: ["Localizable"]), source.lastPathComponent)
			keys.formUnion(collected.tables.values.joined().map(\.key))
		}

		XCTAssertGreaterThan(keys.count, 400)
		XCTAssertEqual(keys.subtracting(catalogue.strings.keys).sorted(), [], "not in the catalogue")
		XCTAssertEqual(Set(catalogue.strings.keys).subtracting(keys).sorted(), [], "not used any more")
	}

	func testTranslationsAreComplete() throws {
		for name in ["Localizable", "InfoPlist"] {
			for (key, text) in try catalogue(name).strings {
				let isPlural = text.localizations["en"]?.variations != nil

				// Such a key is no text itself.
				if name == "Localizable", key.contains(/^[a-z]+\.[a-z]+$/) {
					XCTAssertNotNil(text.localizations["en"], key)
				}

				for language in languages + (isPlural ? ["en"] : []) {
					guard let localization = text.localizations[language] else {
						XCTFail("\(key) is not translated into \(language)")
						continue
					}

					XCTAssertFalse(localization.values.isEmpty, key)
					XCTAssertEqual(Set(localization.plurals.keys), isPlural ? (language == "ja" ? ["other"] : ["one", "other"]) : [], "\(language): \(key)")

					for value in localization.values {
						XCTAssertFalse(value.isEmpty, "\(language): \(key)")
						XCTAssertEqual(placeholders(of: value), placeholders(of: key), "\(language): \(value)")
					}
				}
			}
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
		XCTAssertEqual(Set(Bundle.main.localizations).subtracting(["Base"]), Set(languages + ["en"]))

		for (language, one, many) in [("en", "1 file", "2 files"), ("de", "1 Datei", "2 Dateien"), ("fr", "1 fichier", "2 fichiers"),
			("it", "1 documento", "2 documenti"), ("ja", "1 ファイル", "2 ファイル")] {
			let bundle = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init))
			let locale = Locale(identifier: language)

			XCTAssertEqual(String(localized: "\(1) files", bundle: bundle, locale: locale), one)
			XCTAssertEqual(String(localized: "\(2) files", bundle: bundle, locale: locale), many)
		}
	}

	/// Texts that the compiler doesn't collect, because they are not localized.
	func testNoTextIsForgotten() throws {
		let pattern = /(?:Text|Button|Label|Toggle|Picker|Menu|Section|TextField|help|accessibilityLabel|accessibilityHint)\(verbatim: "[^"\\]*[a-z]{3}/

		for source in try sources() {
			for line in try String(contentsOf: source, encoding: .utf8).split(separator: "\n") where line.contains(pattern) {
				XCTAssertTrue(line.contains("example.com"), "\(source.lastPathComponent): \(line)")
			}
		}
	}
}
