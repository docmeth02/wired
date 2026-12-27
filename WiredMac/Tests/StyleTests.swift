import XCTest
@testable import WiredMacKit

/// Texts with formatting, by the examples that the tests of the server use as well.
final class StyleTests: XCTestCase {
	private struct Table: Decodable {
		struct Example: Decodable {
			var name: String
			var text: String
			var style: String
			var accepted: Bool
			var applied: String
			var fallback: String?
		}

		var examples: [Example]
	}

	private func sources() throws -> URL {
		URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_MAC_SOURCES"]))
	}

	private func examples() throws -> [Table.Example] {
		let file = try sources().appending(path: "../tests/fixtures/styles.json")

		return try JSONDecoder().decode(Table.self, from: Data(contentsOf: file)).examples
	}

	/// The names of the examples that a server would not treat as they say.
	private func check(_ file: URL) throws -> String {
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment["PYTHON"]))
		process.arguments = [try sources().appending(path: "Tests/styles.py").path, file.path]
		process.environment = ["PYTHONDONTWRITEBYTECODE": "1"]
		process.standardOutput = output
		try process.run()

		let names = try output.fileHandleForReading.readToEnd() ?? Data()

		process.waitUntilExit()

		return process.terminationStatus == 0 ? "" : "\(process.terminationStatus): \(String(decoding: names, as: UTF8.self))"
	}

	func testExamples() throws {
		let examples = try examples()

		XCTAssertGreaterThan(examples.count, 80)

		for example in examples {
			let text = FormattedText(example.text, styles: TextStyle.all(in: example.style, for: example.text))

			XCTAssertEqual(text.attribute, example.applied, example.name)

			if example.accepted {
				XCTAssertEqual(text.fallback, example.fallback, example.name)
				XCTAssertEqual(text.valid, text, example.name)
			}
		}
	}

	func testExamplesOfTheTestServer() throws {
		XCTAssertEqual(try check(sources().appending(path: "../tests/fixtures/styles.json")), "")
	}

	func testLimits() {
		let text = String(repeating: "a", count: 3000)
		let address = "https://example.org/" + String(repeating: "a", count: 2028)

		XCTAssertNotNil(LinkAddress(address))
		XCTAssertNil(LinkAddress(address + "a"))
		XCTAssertNotNil(LinkAddress("https://\(String(repeating: "a", count: 253))/"))
		XCTAssertNil(LinkAddress("https://\(String(repeating: "a", count: 254))/"))

		let parts = (0..<3000).map { "bold:\($0),1" }
		var attribute = ""

		for part in parts where attribute.utf8.count + part.utf8.count < 16_384 {
			attribute += attribute.isEmpty ? part : " " + part
		}

		XCTAssertFalse(TextStyle.isTooLong(attribute))
		XCTAssertGreaterThan(TextStyle.all(in: attribute, for: text).count, 1000)

		let long = parts.joined(separator: " ")

		XCTAssertTrue(TextStyle.isTooLong(long))
		XCTAssertEqual(TextStyle.all(in: long, for: text), [])
	}

	/// Positions belong to the text as it was received, not to the one that is shown.
	func testPositionsBeforeReplacement() {
		let text = FormattedText(received: "a\u{202E}b\u{200F}c", style: "bold:4,1 italic:8,1")

		XCTAssertEqual(text.string, "a\u{FFFD}b\u{FFFD}c")
		XCTAssertEqual(text.styles.map { String(text.string[text.characters($0.range)]) }, ["b", "c"])

		let line = FormattedText(received: "a\u{7}\nb", style: "bold:3,1", isLine: true)

		XCTAssertEqual(line.string, "a\u{FFFD}\u{FFFD}b")
		XCTAssertEqual(line.string[line.characters(line.styles[0].range)], "b")
	}

	func testWholeCharacters() {
		for (text, style, character) in [("e\u{301}a", "bold:1,2", "e\u{301}"), ("x👨‍👩‍👧y", "bold:1,4", "👨‍👩‍👧"), ("🇩🇪", "bold:4,4", "🇩🇪")] {
			let text = FormattedText(received: text, style: style)

			XCTAssertEqual(text.styles.map { String(text.string[text.characters($0.range)]) }, [character])
		}

		// Both links are extended to the same character, and one of them has to win.
		let text = FormattedText(received: "e\u{301}", style: "link:0,1:http://a.example link:1,2:http://b.example")

		XCTAssertEqual(text.attribute, "link:0,3:http://a.example")
		XCTAssertEqual(FormattedText(received: "e\u{301}", style: "code:0,1 bold:1,2").attribute, "code:0,3")
		XCTAssertEqual(FormattedText(received: "a\r\nb", style: "link:0,2:http://a.example").attribute, "link:0,2:http://a.example")
	}

	func testPlainTextForSending() {
		let text = FormattedText("one\r\ntwo\u{7}\0!", styles: [TextStyle(kind: .code, range: 0..<8), TextStyle(kind: .bold, range: 9..<11), TextStyle(kind: .quote, range: 5..<6)])

		XCTAssertEqual(text.plain().string, "one\ntwo !")
		XCTAssertEqual(text.plain().attribute, "code:0,3 code:4,3 quote:4,5 bold:8,1")
		XCTAssertEqual(text.plain(isLine: true).string, "one two !")
		// The accent belongs to the letter when nothing is between them.
		XCTAssertEqual(FormattedText("e\0\u{301}", styles: [TextStyle(kind: .bold, range: 0..<1)]).plain().attribute, "bold:0,3")
	}

	func testSentence() {
		let text = FormattedText(sentence: "\u{2} by \u{1}", "Anna", FormattedText("Hi", styles: [TextStyle(kind: .bold, range: 0..<2)]) + "!")

		XCTAssertEqual(text.string, "Hi! by Anna")
		XCTAssertEqual(text.attribute, "bold:0,2")
	}

	func testNumbers() {
		let text = "1\n2\na\nb\n3\nx\n1"
		let style = "number:0,1 number:2,1 number:4,1:2 number:6,1:2 number:8,1 number:12,1"

		XCTAssertEqual(FormattedText(received: text, style: style).lines.map(\.number), [1, 2, 1, 2, 3, 0, 1])

		func numbers(_ kinds: String...) -> [Int] {
			let style = kinds.enumerated().compactMap { index, kind in
				kind.isEmpty ? nil : kind.split(separator: "+").map { $0.replacing("@", with: ":\(2 * index),1") }.joined(separator: " ")
			}.joined(separator: " ")

			return FormattedText(received: Array(repeating: "x", count: kinds.count).joined(separator: "\n"), style: style).lines.map(\.number)
		}

		// A bullet of the same or a lower depth ends the numbers, one of a higher depth or a quotation doesn't.
		XCTAssertEqual(numbers("number@", "item@", "number@"), [1, 0, 1])
		XCTAssertEqual(numbers("number@:2", "item@", "number@:2"), [1, 0, 1])
		XCTAssertEqual(numbers("number@", "item@:2", "number@"), [1, 0, 2])
		XCTAssertEqual(numbers("number@", "quote@+number@", "number@", "quote@", "number@"), [1, 2, 3, 0, 1])
		XCTAssertEqual(numbers("number@:3", "number@:2", "number@:3", "number@:3", "pre@", "number@:2"), [1, 1, 1, 2, 0, 1])
	}

	/// Whatever comes, the result can be shown and sent again.
	func testRandomInput() throws {
		var generator = Generator(seed: 4)
		var results: [[String: Any]] = []
		let pieces = ["a", "bc", " ", "\n", "\n\n", "ü", "😀", "👨‍👩‍👧", "e\u{301}", "\u{202E}", "ש", "\r\n", "\t", "\u{7}", "http://a.example", ":-)"]
		let kinds = ["bold", "italic", "strike", "code", "color", "link", "quote", "item", "number", "pre", "blink", ""]
		let arguments = ["", "", "", ":red", ":2", ":9", ":http://a.example", ":https://b.example/x", ":x@y", ":"]

		for round in 0..<3000 {
			let text = (0..<Int.random(in: 0...12, using: &generator)).map { _ in pieces.randomElement(using: &generator) ?? "" }.joined()
			let count = text.utf8.count
			let lineStarts = [0] + text.utf8.enumerated().filter { $0.element == 10 }.map { $0.offset + 1 }
			let style = (0..<Int.random(in: 0...8, using: &generator)).map { _ -> String in
				let kind = kinds.randomElement(using: &generator) ?? ""
				let isAtLine = Bool.random(using: &generator)
				let start = isAtLine ? lineStarts.randomElement(using: &generator) ?? 0 : Int.random(in: 0...count + 1, using: &generator)
				let end = isAtLine ? (lineStarts.filter { $0 > start }.randomElement(using: &generator) ?? count + 1) - 1 : Int.random(in: 0...count + 2, using: &generator)
				let argument = kind == "color" ? ":green" : kind == "link" ? ":https://c.example/" : arguments.randomElement(using: &generator) ?? ""

				return "\(kind):\(start),\(max(end - start, 0))\(argument)"
			}.joined(separator: " ")
			let received = FormattedText(received: text, style: style)
			let sent = received.plain()

			XCTAssertEqual(received.string, text.printableText)
			XCTAssertEqual(received.valid, received)
			XCTAssertEqual(sent.string, received.string.plainText)
			XCTAssertTrue(received.links.allSatisfy { !$0.text.isEmpty })
			XCTAssertEqual(received.lines.count, received.string.unicodeScalars.filter { $0 == "\n" }.count + 1)
			results.append(["name": "\(round): \(text.debugDescription) \(style)", "text": sent.string, "style": sent.attribute, "accepted": true, "fallback": sent.fallback])
		}

		let file = FileManager.default.temporaryDirectory.appending(path: "WiredStyles-\(UUID().uuidString).json")

		defer { try? FileManager.default.removeItem(at: file) }

		try JSONSerialization.data(withJSONObject: ["examples": results]).write(to: file)
		XCTAssertEqual(try check(file), "")
	}
}

/// Random numbers that are the same each time.
struct Generator: RandomNumberGenerator {
	private var state: UInt64

	init(seed: UInt64) {
		state = seed
	}

	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15

		var value = state

		value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
		value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB

		return value ^ (value >> 31)
	}
}
