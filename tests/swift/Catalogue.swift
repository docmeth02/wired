import Foundation
import XCTest

/// A string catalogue, and the checks that those of all applications have to pass.
struct Catalogue: Decodable {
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

	init(contentsOf url: URL) throws {
		self = try JSONDecoder().decode(Catalogue.self, from: Data(contentsOf: url))
	}

	/// The languages besides English, which the texts in the code are written in.
	static let translations = ["de", "fr", "it", "ja"]

	/// The types of the placeholders in the order of the arguments.
	private static func placeholders(of text: String) -> [String] {
		var next = 0
		var found: [Int: String] = [:]

		for match in text.matches(of: /%(?:(\d+)\$)?(@|lld)/) {
			let position = match.1.flatMap { Int($0) } ?? next + 1

			next = match.1 == nil ? position : next
			found[position] = String(match.2)
		}

		return found.sorted { $0.key < $1.key }.map(\.value)
	}

	/// Every text has all translations with the same placeholders. `needsEnglish` tells keys that are no texts.
	func checkTranslations(needsEnglish: (String) -> Bool) {
		for (key, text) in strings {
			let isPlural = text.localizations["en"]?.variations != nil

			if needsEnglish(key) {
				XCTAssertNotNil(text.localizations["en"], key)
			}

			for language in Self.translations + (isPlural ? ["en"] : []) {
				guard let localization = text.localizations[language] else {
					XCTFail("\(key) is not translated into \(language)")
					continue
				}

				XCTAssertFalse(localization.values.isEmpty, key)
				XCTAssertEqual(Set(localization.plurals.keys), isPlural ? (language == "ja" ? ["other"] : ["one", "other"]) : [], "\(language): \(key)")

				for value in localization.values {
					XCTAssertFalse(value.isEmpty, "\(language): \(key)")
					XCTAssertEqual(Self.placeholders(of: value), Self.placeholders(of: key), "\(language): \(value)")
				}
			}
		}
	}

	/// The keys of the texts in the sources, which the compiler has collected into the folder.
	static func collectedKeys(of sources: [URL], in folder: URL) throws -> Set<String> {
		struct CollectedTexts: Decodable {
			struct Text: Decodable {
				let key: String
			}

			let tables: [String: [Text]]
		}

		var keys: Set<String> = []

		// The compiler does not remove what it has written for sources that are gone.
		for source in sources {
			let file = folder.appending(path: source.deletingPathExtension().lastPathComponent + ".stringsdata")
			let collected = try JSONDecoder().decode(CollectedTexts.self, from: Data(contentsOf: file))

			XCTAssertTrue(Set(collected.tables.keys).isSubset(of: ["Localizable"]), source.lastPathComponent)
			keys.formUnion(collected.tables.values.joined().map(\.key))
		}

		return keys
	}

	/// Texts that the compiler doesn't collect, because they are not localized.
	static func checkVerbatimTexts(in sources: [URL]) throws {
		let pattern = /(?:Text|Button|Label|Toggle|Picker|Menu|Section|TextField|help|accessibilityLabel|accessibilityHint)\(verbatim: "[^"\\]*[a-z]{3}/

		for source in sources {
			for line in try String(contentsOf: source, encoding: .utf8).split(separator: "\n") where line.contains(pattern) {
				XCTAssertTrue(line.contains("example.com"), "\(source.lastPathComponent): \(line)")
			}
		}
	}
}
