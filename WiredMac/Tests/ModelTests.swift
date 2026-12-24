import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import WiredMacKit

/// Parts of the model that need no server.
@MainActor
final class ModelTests: XCTestCase {
	func testChatInput() {
		let inputs: [(String, ChatInput)] = [
			("Hello", .say("Hello")),
			("/me waves  twice", .action("waves  twice")),
			("/me", .say("/me")),
			("/exec date", .execute("date")),
			("/n Mira", .nick("Mira")),
			("/nick", .say("/nick")),
			("/s", .status("")),
			("/status Away", .status("Away")),
			("/clear", .clear),
			("/topic", .topic("")),
			("/broadcast Hi", .broadcast("Hi")),
			("/ping", .ping),
			("/unknown thing", .say("/unknown thing")),
			("", .say("")),
		]

		for (text, input) in inputs {
			XCTAssertEqual(ChatInput(text), input, text)
		}
	}

	func testCompletion() {
		let nicks = ["Mira", "Miriam", "Tomás"]

		XCTAssertEqual(ChatInput.completion(of: "t", nicks: nicks), "Tomás: ")
		XCTAssertEqual(ChatInput.completion(of: "m", nicks: nicks), "Mir")
		XCTAssertEqual(ChatInput.completion(of: "Miri", nicks: nicks), "Miriam: ")
		XCTAssertEqual(ChatInput.completion(of: "/to", nicks: nicks), "/topic ")
		XCTAssertNil(ChatInput.completion(of: "x", nicks: nicks))
		XCTAssertNil(ChatInput.completion(of: "", nicks: nicks))
	}

	func testInputHistory() {
		var history = InputHistory()

		XCTAssertNil(history.previous(current: "draft"))
		history.append("a")
		history.append("b")
		history.append("b")
		XCTAssertEqual(history.previous(current: "draft"), "b")
		XCTAssertEqual(history.previous(current: "b"), "a")
		XCTAssertNil(history.previous(current: "a"))
		XCTAssertEqual(history.next(), "b")
		XCTAssertEqual(history.next(), "draft")
		XCTAssertNil(history.next())
	}

	func testLinks() {
		func links(_ text: String) -> [String] {
			TextLink.all(in: text).map { "\(text[$0.range]) \($0.url.absoluteString)" }
		}

		XCTAssertEqual(links("See http://www.example.com/harbor, and (https://a.example/b)."),
			["http://www.example.com/harbor http://www.example.com/harbor", "https://a.example/b https://a.example/b"])
		XCTAssertEqual(links("https://a.example/b_(c) www.example.com!"),
			["https://a.example/b_(c) https://a.example/b_(c)", "www.example.com https://www.example.com"])
		XCTAssertEqual(links("wired://harbor.example.com:2010/"), ["wired://harbor.example.com:2010/ wired://harbor.example.com:2010/"])
		XCTAssertEqual(links("file:///etc/passwd javascript:alert(1) ssh://a.example x-apple.systempreferences:a http:// a@example.com"), [])
	}

	func testLongLinks() {
		for character in [")", ".", "(", "/"] {
			let text = "http://a" + String(repeating: character, count: 60_000)

			XCTAssertLessThan(ContinuousClock().measure { XCTAssertEqual(TextLink.all(in: text).count, 0) }, .seconds(1), character)
		}

		let many = String(repeating: "http://a)) ", count: 5000)

		XCTAssertLessThan(ContinuousClock().measure { XCTAssertEqual(TextLink.all(in: many).count, 5000) }, .seconds(2))
	}

	func testNewsDuringLoading() {
		func post(_ text: String) -> NewsPost {
			NewsPost(Fields("Mira\u{1C}2026-12-24T12:00:00+01:00\u{1C}\(text)"))
		}

		let news = News()

		news.startLoading()
		news.receive(post("b"))
		// The list was written before this one, but after "b".
		news.add(post("c"))
		XCTAssertEqual(news.items.map(\.post.text), ["c"])
		news.receive(post("a"))
		news.finishLoading()
		XCTAssertEqual(news.items.map(\.post.text), ["c", "b", "a"])

		// Here the list already has it.
		news.startLoading()
		news.add(post("d"))

		for text in ["d", "c", "b", "a"] {
			news.receive(post(text))
		}

		news.finishLoading()
		XCTAssertEqual(news.items.map(\.post.text), ["d", "c", "b", "a"])

		news.startLoading()
		(0..<10_000).forEach { news.receive(post("\($0)")) }
		news.finishLoading()
		XCTAssertEqual(news.items.count, 5000)
		XCTAssertEqual(news.items.first?.post.text, "0")
	}

	func testTranscriptLimit() {
		var transcript = Transcript()

		for _ in 0..<30 {
			transcript.append(.event(String(repeating: "x", count: 100_000)))
		}

		XCTAssertLessThanOrEqual(transcript.plainText.count, 2_100_000)
		XCTAssertGreaterThan(transcript.plainText.count, 1_700_000)
		XCTAssertEqual(transcript.entries.last?.id, 29)

		transcript.clear()
		transcript.append(.event("a"))
		XCTAssertEqual(transcript.entries.map(\.id), [30])

		(0..<30_000).forEach { transcript.append(.event("\($0)")) }
		XCTAssertLessThanOrEqual(transcript.entries.count, 10_000)
		XCTAssertGreaterThan(transcript.entries.count, 8000)
	}

	private func image(width: Int, height: Int, type: UTType = .png) throws -> Data {
		let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
			space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		let data = NSMutableData()
		let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))

		CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
		XCTAssertTrue(CGImageDestinationFinalize(destination))

		return data as Data
	}

	func testIcons() throws {
		XCTAssertEqual(Icon(try image(width: 32, height: 32))?.image.width, 32)
		XCTAssertEqual(Icon(try image(width: 256, height: 128, type: .jpeg))?.image.width, 64)
		XCTAssertNil(Icon(try image(width: 257, height: 1)))
		XCTAssertNil(Icon(try image(width: 1, height: 5000)))
		XCTAssertNil(Icon(try image(width: 32, height: 32) + Data(count: 256 * 1024)))
		XCTAssertNil(Icon(try image(width: 32, height: 32).prefix(20)))
		XCTAssertNil(Icon(Data("%PDF-1.4 <svg xmlns='http://www.w3.org/2000/svg'/>".utf8)))
		XCTAssertNil(Icon(Data()))
	}

	func testShellCommand() async throws {
		let output = try await ShellCommand.output(of: "echo one; echo two >&2")

		XCTAssertEqual(output, "one\ntwo")

		// Neither a program that never ends nor one in the background holds this up for long.
		let start = ContinuousClock.now
		let endless = try await ShellCommand.output(of: "echo a; sleep 60 & sleep 60")

		XCTAssertEqual(endless, "a")
		XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))

		let long = try await ShellCommand.output(of: "yes")

		XCTAssertLessThan(long.utf8.count, 2 * 1024 * 1024)
	}
}
