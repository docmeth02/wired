import AppKit
import Network
import os
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import WiredMacKit

/// Answers instead of the web. Nothing leaves this computer.
final class StandIn: URLProtocol, @unchecked Sendable {
	struct Answer: Sendable {
		var status = 200
		var headers: [String: String] = [:]
		var content = Data()
		var location: URL?
		/// Whether the server asks for a name and a password.
		var asksForPassword = false
		var isComplete = true
	}

	struct State: Sendable {
		var answers: [URL: Answer] = [:]
		var requests: [URLRequest] = []
		var stoppedCount = 0
	}

	/// A challenge needs one, but the session never calls it: without an answer from its delegate, a request only ends with the time limit.
	private final class Sender: NSObject, URLAuthenticationChallengeSender {
		func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
		func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
		func cancel(_ challenge: URLAuthenticationChallenge) {}
	}

	static let state = OSAllocatedUnfairLock(initialState: State())

	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

	override func startLoading() {
		let request = request

		guard let url = request.url, let answer = Self.state.withLock({ state in
			state.requests.append(request)

			return state.answers[url]
		}) else {
			client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))

			return
		}

		let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!

		if let location = answer.location {
			client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
		}

		if answer.asksForPassword {
			let space = URLProtectionSpace(host: url.host() ?? "", port: 443, protocol: "https", realm: "Pictures", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)

			client?.urlProtocol(self, didReceive: URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
				failureResponse: response, error: nil, sender: Sender()))

			return
		}

		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
		client?.urlProtocol(self, didLoad: answer.content)

		if answer.isComplete {
			client?.urlProtocolDidFinishLoading(self)
		}
	}

	override func stopLoading() {
		Self.state.withLock { $0.stoppedCount += 1 }
	}
}

/// The original of a still picture that was copied in a browser.
final class PictureLinkTests: ServerTestCase {
	private nonisolated static let address = "https://pictures.example/buoy.gif"

	/// What browsers put on the pasteboard of the Mac as HTML for one image, with this address.
	private enum Browser: CaseIterable {
		/// 159.
		case chromium
		/// 162, which is the same for everything that is copied.
		case firefox
		/// With the elements around the image.
		case safari

		func html(_ address: String = PictureLinkTests.address) -> String {
			let image = "<img src=\"\(address)\" jsaction=\"load:abc;error:def\" class=\"a b-c\" style=\"width: 350px; margin: 0px;\" alt=\"A buoy &gt; the sea\" jsname=\"kn3ccd\">"

			return switch self {
			case .chromium: "<meta charset='utf-8'>\(image)"
			case .firefox: "<html><head><meta http-equiv=\"content-type\" content=\"text/html; charset=utf-8\"></head><body>\(image)</body></html>"
			case .safari: "<div style=\"color: rgb(0, 0, 0);\"><a href=\"https://pictures.example/\"><span class=\"d\">\(image)</span></a><br></div>"
			}
		}
	}

	private let animation = TestPicture.animation()
	private var still = Data()

	override func setUp() async throws {
		try await super.setUp()
		still = try Self.firstFrame(of: animation)
		StandIn.state.withLock { $0 = StandIn.State() }
	}

	/// What a browser copies of an animation, as another kind of file or in another size.
	private static func firstFrame(of animation: Data, as type: UTType = .png, scale: Double = 1, space: CFString = CGColorSpace.sRGB, background: CGColor = .clear) throws -> Data {
		let image = try PictureFile(animation).image(maximumSide: 720), width = Int(Double(image.width) * scale), height = Int(Double(image.height) * scale)
		let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: try XCTUnwrap(CGColorSpace(name: space)),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)), area = CGRect(x: 0, y: 0, width: width, height: height)

		context.setFillColor(background)
		context.fill(area)
		context.interpolationQuality = .high
		context.draw(image, in: area)

		return try XCTUnwrap(context.makeImage()?.file(as: type, quality: 0.8))
	}

	private func answer(_ address: String = address, with answer: StandIn.Answer) throws {
		let url = try XCTUnwrap(URL(string: address))

		StandIn.state.withLock { $0.answers[url] = answer }
	}

	private var requests: [URLRequest] { StandIn.state.withLock { $0.requests } }

	private func use(_ draft: PictureDraft) -> PictureDraft {
		draft.linkConfiguration.protocolClasses = [StandIn.self]

		return draft
	}

	/// What a browser copies.
	private func copy(_ html: String = "<img src=\"\(address)\">", to pasteboard: NSPasteboard) {
		pasteboard.clearContents()
		pasteboard.setData(still, forType: .png)
		pasteboard.setString(html, forType: .html)
		pasteboard.setString("https://pictures.example/", forType: NSPasteboard.PasteboardType("org.chromium.source-url"))
	}

	/// The draft after a picture with this HTML was pasted.
	private func paste(_ html: String = "<img src=\"\(address)\">", maximumBytes: Int = PictureFile.maximumBytes) async throws -> PictureDraft {
		let draft = use(PictureDraft()), pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		copy(html, to: pasteboard)
		XCTAssertTrue(pasteboard.hasPictures)
		draft.add(pasteboard.pictures, maximumCount: 4, maximumBytes: maximumBytes)
		try await wait { draft.readingCount == 0 }
		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.items.count, 1)

		return draft
	}

	/// A page as Safari writes it, where all that it has loaded comes along.
	private static func archive(html: String = "<html><body><img alt=\"A buoy\" src=\"\(address)\"></body></html>", page: Any = "https://pictures.example/sea/", with content: Any,
		at address: Any = address, format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
		func resource(_ content: Any, _ address: Any, _ type: String) -> [String: Any] {
			["WebResourceData": content, "WebResourceURL": address, "WebResourceMIMEType": type]
		}

		let scripts = (0..<55).map { resource(Data("<img src='\($0).gif'>".utf8), "https://pictures.example/\($0).js", "text/javascript") }

		return try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": resource(Data(html.utf8), page, "text/html"),
			"WebSubresources": [resource(TestPicture.animation(width: 20, height: 20), "https://pictures.example/other.gif", "image/gif")] + scripts + [resource(content, address, "image/gif")]],
			format: format, options: 0)
	}

	/// All frames as a TIFF.
	private static func frames(of animation: Data) throws -> Data {
		let source = try XCTUnwrap(CGImageSourceCreateWithData(animation as CFData, nil)), count = CGImageSourceGetCount(source), data = NSMutableData()
		let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, count, nil))

		(0..<count).forEach { CGImageDestinationAddImageFromSource(destination, source, $0, nil) }
		XCTAssertTrue(CGImageDestinationFinalize(destination))

		return data as Data
	}

	/// The draft after a picture was copied in Safari and pasted.
	private func pasteFromSafari(_ archive: Data, html: String = Browser.safari.html(), frames: Data? = nil, maximumBytes: Int = PictureFile.maximumBytes) async throws -> PictureDraft {
		let draft = use(PictureDraft()), pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		pasteboard.clearContents()
		pasteboard.setData(try frames ?? Self.frames(of: animation), forType: .tiff)
		pasteboard.setData(Data("rtfd".utf8), forType: NSPasteboard.PasteboardType("com.apple.flat-rtfd"))
		pasteboard.setData(archive, forType: NSPasteboard.PasteboardType("com.apple.webarchive"))
		pasteboard.setString(html, forType: .html)
		XCTAssertTrue(pasteboard.hasPictures)
		draft.add(pasteboard.pictures, maximumCount: 4, maximumBytes: maximumBytes)
		try await wait { draft.readingCount == 0 }
		XCTAssertNil(draft.problem)
		XCTAssertEqual(draft.items.count, 1)

		return draft
	}

	private func assertStill(_ draft: PictureDraft, _ message: String = "", line: UInt = #line) {
		XCTAssertEqual(draft.originals.map(\.data), [still], message, line: line)
		XCTAssertEqual(draft.items.map(\.lacksAnimation), [true], message, line: line)
	}

	/// A session with a server that takes pictures, and the lines of the chat that it gets.
	private func startScript(pictureSize: Int = 1_000_000) async throws -> (session: Session, says: OSAllocatedUnfairLock<[String]>) {
		let server = try await startServer(.scripted), says = OSAllocatedUnfairLock(initialState: [String]())
		let work = server.answer(agreement: "x1 draft=1 entries=1 pictures=1 rights=1",
			parameters: "protocol=1.2 command=262144 text=65536 store=a history=600 latest=25 edit=900 pictures=4 picture-size=\(pictureSize)") { command in
			if command.hasPrefix("SAY") {
				says.withLock { $0.append(command) }
			}

			return command.hasPrefix("ATTACH") ? ["403 31|nothing", "404 31|0"] : []
		}

		addTeardownBlock { work.cancel() }

		let session = try await logIn("Alex", to: server, login: "admin")

		try await wait { session.canSendPictures }

		return (session, says)
	}

	func testHTML() {
		for html in ["<img src=\"https://a.example/b.gif\">", "<IMG SRC='https://a.example/b.gif' />", "<img src=https://a.example/b.gif>",
			"<meta charset='utf-8'><img alt=\"src='x' > y\" width=20 src=\"https://a.example/b.gif\"/>\n", "<img\nalt src = \"https://a.example/b.gif\" src=\"https://c.example/d.gif\">"] {
			XCTAssertEqual(PictureLink(html: html)?.address.absoluteString, "https://a.example/b.gif", html)
		}

		XCTAssertEqual(PictureLink(html: "<img src=\"HTTPS://a.example/B.GIF?a=1&amp;b=2\">")?.address.absoluteString, "HTTPS://a.example/B.GIF?a=1&b=2")

		for html in ["", "https://a.example/b.gif", "<img>", "<img src>", "<img src=\"\">", "<img alt=\"src=https://a.example/b.gif\">", "<img data-src=\"https://a.example/b.gif\">",
			"<image src=\"https://a.example/b.gif\">", "<img src=\"https://a.example/b.gif\"", "<img src=\"https://a.example/b.gif\"><img src=\"https://a.example/c.gif\">",
			"<img src=\"https://a.example/b.gif\"> Look", "Look <img src=\"https://a.example/b.gif\">", "<p><img src=\"https://a.example/b.gif\"></p>",
			"<a href=\"https://a.example/\"><img src=\"https://a.example/b.gif\"></a>", "<!-- --><img src=\"https://a.example/b.gif\">",
			"<img src=\"http://a.example/b.gif\">", "<img src=\"//a.example/b.gif\">", "<img src=\"b.gif\">", "<img src=\"file:///b.gif\">", "<img src=\"data:image/gif;base64,R0lG.gif\">",
			"<img src=\"https:///b.gif\">", "<img src=\"https://name:word@a.example/b.gif\">", "<img src=\"https://name@a.example/b.gif\">",
			"<img src=\"https://a.example/b.png\">", "<img src=\"https://a.example/b.webp\">", "<img src=\"https://a.example/b.gif/\">", "<img src=\"https://a.example/?b.gif\">",
			"<img src=\"https://a.example/#b.gif\">", "<img src=\"https://b.gif\">", "<img alt=\"\(String(repeating: "x", count: 10_000))\" src=\"https://a.example/b.gif\">"] {
			XCTAssertNil(PictureLink(html: html), html)
		}
	}

	/// A page may be around the image, but nothing else.
	func testPages() {
		for browser in Browser.allCases {
			XCTAssertEqual(PictureLink(html: browser.html())?.address.absoluteString, browser == .safari ? nil : Self.address, "\(browser)")
		}

		let image = "<img src=\"\(Self.address)\">", page = Browser.firefox.html()

		for html in ["<html><body>\(image)</body></html>", "<body>\(image)</body>", "<head><meta charset=\"utf-8\"></head>\(image)", " <HTML>\n<Head>\n</Head>\n<Body>\n\(image)\n</Body>\n</HTML>\n",
			page.replacing("content-type", with: "Content-Type").replacing("utf-8", with: "UTF-8")] {
			XCTAssertEqual(PictureLink(html: html)?.address.absoluteString, Self.address, html)
		}

		for html in [page + page, page.replacing("</body>", with: image + "</body>"), page.replacing("</body>", with: "Look</body>"), page.replacing("<body>", with: "<body>Look"),
			page.replacing("<body>", with: "<body><p>"), page.replacing("<body>", with: "<body><body>"), page.replacing("<head>", with: "<head><title></title>"),
			page.replacing("<head>", with: "<head><base href=\"https://a.example/\">"), page.replacing("content-type", with: "refresh"), page.replacing("utf-8", with: "utf-7"),
			"<body><html>\(image)</html></body>", "<body>\(image)</html></body>", page.replacing("<img", with: "<!--StartFragment--><img")] {
			XCTAssertNil(PictureLink(html: html), html)
		}

		// It doesn't take longer than the text is.
		let start = ContinuousClock.now

		for part in [" ", "<html>", "<html> ", "<meta ", "a ", "a=", "\"", "'", "a=\"\"", "/"] {
			let filling = String(repeating: part, count: 9_000 / part.count)

			for html in [filling, "<html>" + filling, "<meta " + filling, "<img " + filling, "<img " + filling + ">", image + filling, filling + image] {
				XCTAssertTrue([nil, Self.address].contains(PictureLink(html: html)?.address.absoluteString))
			}
		}

		XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
	}

	func testFirefox() async throws {
		try answer(with: StandIn.Answer(content: animation))

		let draft = try await paste(Browser.firefox.html())

		XCTAssertEqual(draft.originals.map(\.data), [animation])
		XCTAssertEqual(draft.items.map(\.lacksAnimation), [false])
	}

	/// Firefox on Windows copies the frame that was seen at that moment.
	func testLaterFrames() async throws {
		let source = try XCTUnwrap(CGImageSourceCreateWithData(animation as CFData, nil))

		try answer(with: StandIn.Answer(content: animation))

		for index in 0..<3 {
			still = try XCTUnwrap(source.image(index, maximumSide: 60)?.file(as: .png))

			let draft = try await paste(Browser.firefox.html())

			XCTAssertEqual(draft.originals.map(\.data), [animation], "\(index)")
		}

		// A frame of another animation is still another picture.
		try answer(with: StandIn.Answer(content: animation.replacing(Data([0, 160, 0]), with: Data([255, 255, 0]))))
		assertStill(try await paste(Browser.firefox.html()))
	}

	/// Everything is on the pasteboard already.
	func testSafari() async throws {
		let html = "<html><body>\n<IMG alt=\"<b>\" src='../a%20b.gif?c=1&amp;d=2#e'></body></html>"

		for archive in [try Self.archive(with: animation), try Self.archive(html: html, with: animation, at: "HTTPS://Pictures.example/a%20b.gif?c=1&d=2"),
			try Self.archive(html: "<img src=\"HTTPS://Pictures.example:443/sea/./../a%2Fb.gif\">", with: animation, at: "https://pictures.example/a%2Fb.gif"),
			// This doesn't matter, because nothing is loaded.
			try Self.archive(html: "<img src=\"http://192.168.1.1/1\">", with: animation, at: "http://192.168.1.1/1")] {
			let draft = try await pasteFromSafari(archive)

			XCTAssertEqual(draft.originals.map(\.data), [animation])
			XCTAssertEqual(draft.items.map(\.lacksAnimation), [false])
		}

		// Also if there is an address that could be asked.
		let draft = try await pasteFromSafari(try Self.archive(with: animation), html: Browser.chromium.html())

		XCTAssertEqual(draft.originals.map(\.data), [animation])
		XCTAssertTrue(requests.isEmpty)
	}

	/// The first frame is used if the page has no animation for it.
	func testPagesWithoutAnimation() async throws {
		let image = "<img src=\"\(Self.address)\">", good = try Self.archive(with: animation), first = try TestPicture.pixels(PictureFile(animation).image(maximumSide: 720))

		let nested = "bplist00 = " + String(repeating: "{a=(", count: 100_000) + String(repeating: ");}", count: 100_000) + ";"

		func check(_ archive: Data, lacksAnimation: Bool, maximumBytes: Int = PictureFile.maximumBytes, _ name: String, line: UInt = #line) async throws {
			let draft = try await pasteFromSafari(archive, maximumBytes: maximumBytes), file = try XCTUnwrap(draft.originals.first)

			XCTAssertEqual(file.kind, .png, name, line: line)
			XCTAssertEqual(try TestPicture.pixels(file.image(maximumSide: 720)), first, name, line: line)
			XCTAssertEqual(draft.items.map(\.lacksAnimation), [lacksAnimation], name, line: line)
		}

		for (name, archive) in [
			("two images", try Self.archive(html: image + image, with: animation)),
			("another image in a comment", try Self.archive(html: "<!-- <img src=\"a.gif\"> -->" + image, with: animation)),
			("no image", try Self.archive(html: "<p>Look</p>", with: animation)),
			("no address", try Self.archive(html: "<img alt=\"src=\(Self.address)\">", with: animation)),
			("long", try Self.archive(html: image + String(repeating: " ", count: 100_000), with: animation)),
			("another address", try Self.archive(with: animation, at: "https://pictures.example/buoy.gif?1")),
			("one frame", try Self.archive(with: TestPicture.animation(delays: [10]))),
			("a photo", try Self.archive(with: TestPicture.photo(.jpeg))),
			("a page", try Self.archive(with: Data("GIF89a<html></html>".utf8))),
			("text for data", try Self.archive(with: "GIF89a")),
			("a number for the address", try Self.archive(with: animation, at: 1)),
			("another format", try Self.archive(with: animation, format: .xml)),
			("another list", try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": [1], "WebSubresources": ["a": animation]], format: .binary, options: 0)),
			("cut", good.prefix(good.count / 2)),
			// The system reads this as another format, although it begins like the right one.
			("nested", Data(nested.utf8)),
			("nothing", Data()),
		] {
			try await check(archive, lacksAnimation: false, name)
		}

		try await check(try Self.archive(with: TestPicture.animation(width: 60, height: 40, delays: [10, 10]).replacing(Data([255, 0, 0, 0, 0, 255]), with: Data([255, 255, 0, 0, 0, 255]))),
			lacksAnimation: true, "another animation")
		try await check(good, lacksAnimation: true, maximumBytes: animation.count - 1, "too large for the server")
		XCTAssertTrue(requests.isEmpty)

		// The address is the next one to try.
		try answer(with: StandIn.Answer(content: animation))

		let draft = try await pasteFromSafari(try Self.archive(html: "", with: animation), html: Browser.chromium.html())

		XCTAssertEqual(draft.originals.map(\.data), [animation])
		XCTAssertEqual(requests.count, 1)
	}

	/// All frames of an animation need much space, but only the first is decoded.
	func testLargeFrames() async throws {
		let data = NSMutableData(), count = 35, image = try TestPicture.image(width: 1000, height: 1000)
		let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, count, nil))

		(0..<count).forEach { _ in CGImageDestinationAddImage(destination, image, nil) }
		XCTAssertTrue(CGImageDestinationFinalize(destination))
		XCTAssertGreaterThan(data.count, PictureFile.maximumBytes)

		let draft = try await pasteFromSafari(Data(), frames: data as Data)

		XCTAssertEqual(draft.originals.map(\.dimensions), [PictureDimensions(width: 1000, height: 1000)])
		XCTAssertEqual(draft.items.map(\.lacksAnimation), [false])
	}

	/// The menus ask for this all the time.
	func testNothingIsRead() {
		final class Provider: NSObject, NSPasteboardItemDataProvider {
			let types = OSAllocatedUnfairLock(initialState: [String]())

			func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
				types.withLock { $0.append(type.rawValue) }
				item.setData(Data(), forType: type)
			}
		}

		let pasteboard = NSPasteboard.withUniqueName(), item = NSPasteboardItem(), provider = Provider()

		defer { pasteboard.releaseGlobally() }

		item.setDataProvider(provider, forTypes: [.tiff, .html, NSPasteboard.PasteboardType(UTType.webArchive.identifier)])
		pasteboard.clearContents()
		pasteboard.writeObjects([item])
		XCTAssertTrue(pasteboard.hasPictures)
		XCTAssertEqual(provider.types.withLock { $0 }, [])
	}

	/// What Chrome 159 has copied, also while it showed another frame, and drawn in other colours.
	func testChromium() async throws {
		let names = ["transparent", "interlaced", "local-palette", "part", "dark-part"]

		for (name, copy) in names.map({ ($0, $0) }) + [("interlaced", "interlaced-p3")] {
			let animation = try TestPicture.fixture("chromium/\(name).gif")

			still = try TestPicture.fixture("chromium/\(copy).png")
			try answer(with: StandIn.Answer(content: animation))

			let draft = try await paste(Browser.chromium.html())

			XCTAssertEqual(draft.originals.map(\.data), [animation], copy)
		}

		// None of them is another one, except for the two with the same picture.
		for name in names {
			still = try TestPicture.fixture("chromium/\(name).png")

			for other in names where other != name && Set([name, other]) != ["interlaced", "local-palette"] {
				try answer(with: StandIn.Answer(content: try TestPicture.fixture("chromium/\(other).gif")))
				assertStill(try await paste(), "\(name), \(other)")
			}
		}
	}

	func testAnimation() async throws {
		try answer(with: StandIn.Answer(headers: ["Content-Type": "text/plain", "Set-Cookie": "id=1; Path=/"], content: animation))

		for _ in 1...2 {
			let draft = try await paste()

			XCTAssertEqual(draft.originals.map(\.data), [animation])
			XCTAssertEqual(draft.items.map(\.lacksAnimation), [false])
		}

		// The second time as well, and the server doesn't know that it is the same user.
		XCTAssertEqual(requests.count, 2)

		for request in requests {
			let names = Set((request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() })

			XCTAssertTrue(names.isDisjoint(with: ["cookie", "referer", "origin", "authorization"]), "\(names)")
		}

		let configuration = PictureLink.configuration

		XCTAssertNil(configuration.httpCookieStorage)
		XCTAssertNil(configuration.urlCredentialStorage)
		XCTAssertNil(configuration.urlCache)
		XCTAssertLessThanOrEqual(configuration.timeoutIntervalForResource, 30)
	}

	/// The headers that really go out, and not only what the configuration says.
	func testHeaders() async throws {
		let listener = try NWListener(using: .tcp), texts = AsyncStream.makeStream(of: String.self), states = AsyncStream.makeStream(of: NWListener.State.self)

		listener.stateUpdateHandler = { states.continuation.yield($0) }
		listener.newConnectionHandler = { connection in
			connection.start(queue: .global())
			connection.receive(minimumIncompleteLength: 1, maximumLength: 10_000) { data, _, _, _ in
				texts.continuation.yield(String(decoding: data ?? Data(), as: UTF8.self))
				connection.send(content: Data("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".utf8), completion: .idempotent)
			}
		}
		listener.start(queue: .global())

		defer { listener.cancel() }

		for await state in states.stream where state == .ready { break }

		let port = try XCTUnwrap(listener.port).rawValue

		_ = try await URLSession(configuration: PictureLink.configuration).data(from: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/buoy.gif")))

		for await text in texts.stream {
			let lines = Set(text.split(separator: "\r\n").dropFirst().map { $0.lowercased() })

			XCTAssertEqual(lines, ["host: 127.0.0.1:\(port)", "user-agent: mozilla/5.0", "accept-language: *", "accept: image/gif", "accept-encoding: gzip, deflate", "connection: keep-alive"])

			break
		}
	}

	/// Browsers and the system change formats, colours and sizes, but the picture stays the same.
	func testConvertedPictures() async throws {
		let data = NSMutableData(), destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil))

		CGImageDestinationAddImage(destination, try TestPicture.image(width: 300, height: 200, isTransparent: true), nil)
		CGImageDestinationAddImage(destination, try TestPicture.image(width: 300, height: 200, isNoise: true), nil)
		XCTAssertTrue(CGImageDestinationFinalize(destination))

		let noise = NSMutableData(), other = try XCTUnwrap(CGImageDestinationCreateWithData(noise, UTType.gif.identifier as CFString, 2, nil))

		CGImageDestinationAddImage(other, try TestPicture.image(width: 301, height: 199, isNoise: true), nil)
		CGImageDestinationAddImage(other, try TestPicture.image(width: 301, height: 199), nil)
		XCTAssertTrue(CGImageDestinationFinalize(other))

		for (name, animation) in [("plain", animation), ("transparent", data as Data), ("noise", noise as Data)] {
			try answer(with: StandIn.Answer(content: animation))

			for (conversion, still) in [
				("PNG", try Self.firstFrame(of: animation)),
				("TIFF", try Self.firstFrame(of: animation, as: .tiff)),
				("JPEG on white", try Self.firstFrame(of: animation, as: .jpeg, background: .white)),
				("on black", try Self.firstFrame(of: animation, background: .black)),
				("Display P3", try Self.firstFrame(of: animation, space: CGColorSpace.displayP3)),
				("twice as large", try Self.firstFrame(of: animation, scale: 2)),
				("a third", try Self.firstFrame(of: animation, scale: 1 / 3)),
			] {
				self.still = still

				let draft = try await paste()

				XCTAssertEqual(draft.originals.map(\.data), [animation], "\(name), \(conversion)")
				XCTAssertEqual(draft.items.map(\.lacksAnimation), [false], "\(name), \(conversion)")
			}
		}

		// Browsers leave the space around a small first frame transparent.
		let small = TestPicture.animation(first: (20, 10, 20, 20))
		let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

		context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
		context.fill(CGRect(x: 20, y: 10, width: 20, height: 20))
		still = try XCTUnwrap(context.makeImage()?.file(as: .png))
		try answer(with: StandIn.Answer(content: small))

		let draft = try await paste()

		XCTAssertEqual(draft.originals.map(\.data), [small])
	}

	/// What the user has not seen is not used, such as a placeholder.
	func testOtherPictures() async throws {
		try answer(with: StandIn.Answer(content: animation))

		let original = still

		for (name, other) in [
			("another picture", try TestPicture.photo(.png, width: 60, height: 40)),
			("a transparent one", try TestPicture.photo(.png, width: 60, height: 40, isTransparent: true)),
			("noise", try TestPicture.photo(.png, width: 60, height: 40, isNoise: true)),
			("other proportions", try Self.firstFrame(of: TestPicture.animation(width: 60, height: 50))),
		] {
			still = other
			assertStill(try await paste(), name)
		}

		still = original

		let draft = try await paste()

		XCTAssertEqual(draft.originals.map(\.data), [animation])

		// A black drawing without a background, which can't be seen on black.
		let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

		context.fill(CGRect(x: 20, y: 10, width: 20, height: 20))
		still = try XCTUnwrap(context.makeImage()?.file(as: .png))
		try answer(with: StandIn.Answer(content: animation.replacing(Data([255, 0, 0, 0, 0, 255]), with: Data([0, 0, 0, 0, 0, 255]))))
		assertStill(try await paste(), "black")
	}

	func testProportions() {
		let size = PictureDimensions(width: 300, height: 201)

		for (width, height) in [(300, 201), (600, 402), (150, 100), (150, 101), (100, 67), (3, 2)] {
			XCTAssertTrue(size.hasProportions(of: PictureDimensions(width: width, height: height)), "\(width)")
		}

		for (width, height) in [(201, 300), (300, 203), (300, 100), (150, 98)] {
			XCTAssertFalse(size.hasProportions(of: PictureDimensions(width: width, height: height)), "\(width)")
		}

		XCTAssertFalse(PictureDimensions(width: 8, height: 8).hasProportions(of: PictureDimensions(width: 8, height: 10)))
		XCTAssertTrue(PictureDimensions(width: 1, height: 1).hasProportions(of: PictureDimensions(width: 2, height: 2)))
	}

	/// Nothing in the network of the user is asked, also not if somebody else says so.
	func testLocalAddresses() async throws {
		for host in ["192.168.1.1:8443", "127.0.0.1", "127.1", "0177.0.0.1", "[::1]", "[fe80::1%25en0]", "nas.lan", "nas%2Elan", "printer", "harbor.local", "１２７.0.0.1", "127.0.0%E3%80%821", "%EF%BC%91%EF%BC%92%EF%BC%97.0.0.1", "nas.harbor%E3%80%82lan"] {
			let local = "https://\(host)/1.gif"

			XCTAssertNil(PictureLink(html: "<img src=\"\(local)\">"), host)
			StandIn.state.withLock { $0 = StandIn.State() }
			try answer(local, with: StandIn.Answer(content: animation))
			try answer(with: StandIn.Answer(status: 302, location: try XCTUnwrap(URL(string: local))))
			assertStill(try await paste(), host)
			XCTAssertEqual(requests.compactMap(\.url?.absoluteString), [Self.address], host)
		}
	}

	func testFailures() async throws {
		// Nobody answers.
		assertStill(try await paste())

		var damaged = animation

		damaged.replaceSubrange(6..<10, with: [0, 0, 0, 0])

		for (name, answer) in [
			("not found", StandIn.Answer(status: 404, content: animation)),
			("a page", StandIn.Answer(headers: ["Content-Type": "image/gif"], content: Data("<html></html>".utf8))),
			("a PNG", StandIn.Answer(headers: ["Content-Type": "image/gif"], content: try TestPicture.photo(.png, width: 20, height: 20))),
			("one frame", StandIn.Answer(content: TestPicture.animation(delays: [10]))),
			("damaged", StandIn.Answer(content: damaged)),
			("nothing", StandIn.Answer()),
		] {
			try self.answer(with: answer)
			assertStill(try await paste(), name)
		}
	}

	func testSize() async throws {
		// With and without saying before how much it is.
		for headers in [["Content-Length": String(animation.count)], [:]] {
			try answer(with: StandIn.Answer(headers: headers, content: animation))
			assertStill(try await paste(maximumBytes: animation.count - 1))

			let draft = try await paste(maximumBytes: animation.count)

			XCTAssertEqual(draft.originals.map(\.data), [animation])
		}

		// It is not even read to its end.
		try answer(with: StandIn.Answer(content: animation, isComplete: false))
		assertStill(try await paste(maximumBytes: animation.count - 1))
	}

	/// What the server would not take is not loaded.
	func testLimitOfServer() async throws {
		let (session, _) = try await startScript(pictureSize: animation.count - 1), draft = use(session.publicChat.pictures), pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		try answer(with: StandIn.Answer(content: animation))
		copy(to: pasteboard)
		PictureTarget(session: session, draft: draft).add(pasteboard.pictures)
		try await wait { draft.readingCount == 0 }
		assertStill(draft)
	}

	func testRedirects() async throws {
		let other = "https://other.example/1"

		try answer(other, with: StandIn.Answer(content: animation))
		try answer(with: StandIn.Answer(status: 302, location: URL(string: other)))

		let draft = try await paste()

		XCTAssertEqual(draft.originals.map(\.data), [animation])
		XCTAssertEqual(requests.compactMap(\.url?.absoluteString), [Self.address, other])
		// It is from there, and not from where the page has pointed to.
		XCTAssertEqual(draft.items.map(\.animationHost), ["other.example"])

		for unsafe in ["http://other.example/1.gif", "https://name:word@other.example/1.gif"] {
			StandIn.state.withLock { $0.requests = [] }
			try answer(unsafe, with: StandIn.Answer(content: animation))
			try answer(with: StandIn.Answer(status: 302, location: URL(string: unsafe)))
			assertStill(try await paste(), unsafe)
			XCTAssertEqual(requests.compactMap(\.url?.absoluteString), [Self.address])
		}
	}

	/// The first frame can look like what was copied, and the others like something else. So the user can see that there are others,
	/// where they come from, and all of them before they are sent.
	func testOrigin() async throws {
		let (session, _) = try await startScript(), draft = use(session.publicChat.pictures), pasteboard = NSPasteboard.withUniqueName()
		let shown = OSAllocatedUnfairLock(initialState: [(name: String, data: Data, isPrivate: Bool)]())

		defer { pasteboard.releaseGlobally() }

		showAllToAccessibility()
		session.pictures.show = { picture, content, isPrivate in shown.withLock { $0.append((picture.name, content.file.data, isPrivate)) } }

		let window = openWindow(NSHostingView(rootView: PictureStrip(session: session, draft: draft, audience: .everybody)), width: 700, height: 300)

		func elements(_ object: NSObject) -> [NSObject] { [object] + object.accessibilityElements.flatMap(elements) }
		func tile(_ name: String) -> NSObject? {
			elements(window).first { $0.accessibilityName == "Picture \(name)" && $0.responds(to: NSSelectorFromString("accessibilityPerformPress")) }
		}

		try answer(with: StandIn.Answer(content: animation))
		copy(to: pasteboard)

		let copied = try XCTUnwrap(pasteboard.pictures.first), archive = PictureDraft.Original.archive(try Self.archive(with: animation))
		let photo = try TestPicture.photo(.png)

		for (source, name, host, description, content) in [
			(copied, "Picture", "pictures.example", "Animation from pictures.example", animation),
			(.still(still, name: "Page", originals: [archive]), "Page", "pictures.example", "Animation from pictures.example", animation),
			(.still(still, name: "Local", originals: [.archive(try Self.archive(html: "<img src=\"buoy.gif\">", page: "file:///Pages/", with: animation, at: "file:///Pages/buoy.gif"))]),
				"Local", nil, "Animation", animation),
			(.data(animation, name: "Buoy.gif"), "Buoy.gif", nil, "Animation", animation),
			(.data(photo, name: "Harbor.png"), "Harbor.png", nil, nil, photo),
		] as [(PictureDraft.Source, String, String?, String?, Data)] {
			draft.add([source], maximumCount: 5, maximumBytes: PictureFile.maximumBytes)
			try await wait { draft.readingCount == 0 && tile(name) != nil }
			XCTAssertEqual(draft.items.last?.animationHost, host, name)

			let value = tile(name)?.accessibilityText("accessibilityValue", .value) ?? ""

			XCTAssertEqual(value, description ?? "", name)
			tile(name)?.perform(NSSelectorFromString("accessibilityPerformPress"))
			try await wait { shown.withLock { $0.last?.name } == name }
			XCTAssertEqual(shown.withLock { $0.last?.data }, content, name)
			XCTAssertEqual(shown.withLock { $0.last?.isPrivate }, false, name)
		}

		// A name that looks like another one is shown as it is asked for.
		let link = try XCTUnwrap(PictureLink(html: "<img src=\"https://\u{440}ictures.example/buoy.gif\">"))

		try answer(link.address.absoluteString, with: StandIn.Answer(content: animation))
		draft.removeAll()
		draft.add([.still(still, name: "Other", originals: [.link(link)])], maximumCount: 4, maximumBytes: PictureFile.maximumBytes)
		try await wait { draft.readingCount == 0 }
		XCTAssertEqual(draft.items.first?.animationHost?.hasPrefix("xn--"), true, draft.items.first?.animationHost ?? "none")
		XCTAssertEqual(URL(string: "https://b\u{FC}cher.example/a.gif")?.encodedHost, "xn--bcher-kva.example")
	}

	/// The request is broken off at once if a server wants to know who the user is.
	func testPassword() async throws {
		try answer(with: StandIn.Answer(content: animation, asksForPassword: true))
		assertStill(try await paste())
		XCTAssertEqual(requests.count, 1)

		let link = try XCTUnwrap(PictureLink(html: "<img src=\"\(Self.address)\">")), configuration = PictureLink.configuration

		configuration.protocolClasses = [StandIn.self]

		do {
			_ = try await link.content(maximumBytes: PictureFile.maximumBytes, with: configuration)
			XCTFail("loaded")
		} catch {
			XCTAssertEqual((error as? URLError)?.code, .cancelled)
		}
	}

	/// Only what the user pastes or drops is loaded, and only if there is something to gain.
	func testNothingIsLoaded() async throws {
		try answer(with: StandIn.Answer(content: animation))

		let pasteboard = NSPasteboard.withUniqueName(), image = "<img src=\"\(Self.address)\">"

		defer { pasteboard.releaseGlobally() }

		for html in [image + image, image + "Look"] {
			let draft = try await paste(html)

			XCTAssertEqual(draft.originals.map(\.data), [still])
			XCTAssertEqual(draft.items.map(\.lacksAnimation), [false])
		}

		copy(to: pasteboard)
		pasteboard.setData(TestPicture.animation(delays: [10, 10]), forType: NSPasteboard.PasteboardType(UTType.gif.identifier))

		guard case .data = try XCTUnwrap(pasteboard.pictures.first) else { return XCTFail("the animation is there") }

		copy(to: pasteboard)
		XCTAssertTrue(pasteboard.hasPictures)

		guard case .still(let data, _, let originals) = try XCTUnwrap(pasteboard.pictures.first), case .link(let link) = originals.first else { return XCTFail("no address") }

		XCTAssertEqual(data, still)
		XCTAssertEqual(originals.count, 1)
		XCTAssertEqual(link.address.absoluteString, Self.address)
		XCTAssertTrue(requests.isEmpty)
	}

	func testDrop() async throws {
		func provider(_ contents: [(UTType, Data)]) -> NSItemProvider {
			let provider = NSItemProvider()

			for (type, data) in contents {
				provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
					completion(data, nil)

					return nil
				}
			}

			return provider
		}

		let html = (UTType.html, Data("<img src=\"\(Self.address)\">".utf8))

		let archive = (UTType.webArchive, try Self.archive(with: animation))

		guard case .still(let data, _, let originals) = await provider([(.png, still), html, archive]).pictureSource(), originals.count == 2,
			case .archive(archive.1) = originals[0], case .link(let link) = originals[1] else { return XCTFail("no address") }

		XCTAssertEqual(data, still)
		XCTAssertEqual(link.address.absoluteString, Self.address)

		guard case .data(let content, _) = await provider([(.png, still), html, archive, (.gif, animation)]).pictureSource() else { return XCTFail("the animation is there") }

		XCTAssertEqual(content, animation)

		guard case .data(let content, _) = await provider([(.png, still)]).pictureSource() else { return XCTFail("no picture") }

		XCTAssertEqual(content, still)
	}

	func testRemovalWhileLoading() async throws {
		try answer(with: StandIn.Answer(content: animation.prefix(20), isComplete: false))

		let draft = use(PictureDraft()), pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		copy(to: pasteboard)

		for (index, remove) in [draft.removeAll, { draft.remove(draft.sources[0].id) }].enumerated() {
			draft.add(pasteboard.pictures, maximumCount: 4)
			try await wait { self.requests.count == index + 1 }
			XCTAssertEqual(draft.readingCount, 1)
			remove()
			XCTAssertTrue(draft.isEmpty)
			// The connection ends as well.
			try await wait { StandIn.state.withLock { $0.stoppedCount } == index + 1 }
		}

		// The others are still read, and one of them can go without a change for the first.
		draft.add(pasteboard.pictures + [.data(animation, name: "Gone.gif"), .data(animation, name: "Buoy.gif")], maximumCount: 4)
		try await wait { self.requests.count == 3 }
		draft.remove(draft.sources[1].id)
		XCTAssertEqual(draft.sources.map(\.name), ["Picture", "Buoy.gif"])

		let last = draft.sources[1].id

		draft.remove(draft.sources[0].id)
		try await wait { draft.readingCount == 0 }
		XCTAssertEqual(draft.items.map(\.name), ["Buoy.gif"])
		XCTAssertEqual(requests.count, 3)

		// It has just been read when the user clicks. Then it goes, and not the one that has its place now.
		draft.add([.data(animation, name: "Lamp.gif")], maximumCount: 4)
		draft.remove(last)
		XCTAssertEqual(draft.items.count, 0)
		XCTAssertEqual(draft.sources.map(\.name), ["Lamp.gif"])
	}

	/// The message waits for the original, and goes with the still picture if there is none.
	func testSendingWhileLoading() async throws {
		let (session, says) = try await startScript(), chat = session.publicChat, draft = use(chat.pictures), pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		copy(to: pasteboard)

		for (index, (content, kind)) in [(animation, "gif"), (Data(), "png")].enumerated() {
			try answer(with: StandIn.Answer(content: content))
			PictureTarget(session: session, draft: draft).add(pasteboard.pictures)
			XCTAssertEqual([draft.items.count, draft.readingCount], [0, 1])
			chat.draft = "Look"
			session.submit(chat.draft, in: chat)
			await Task.yield()
			XCTAssertTrue(draft.isSending)
			// It is too late to take it back.
			draft.remove(draft.sources[0].id)
			XCTAssertEqual(draft.readingCount, 1)
			try await wait { says.withLock { $0.count } == index + 1 && draft.isEmpty && !draft.isSending }
			XCTAssertEqual(session.pictures.picture(Picture(id: 31, kind: .gif, size: 0, name: "", dimensions: PictureDimensions(width: 1, height: 1)), of: nil).shown?.file.kind.rawValue, kind)
			// The user has not seen the note about it.
			XCTAssertEqual(alerts.failure?.message, kind == "png" ? PictureDraft.AnimationNotSent().failureReason : nil)
		}

		// This time, the note was there before.
		alerts.dismiss()
		PictureTarget(session: session, draft: draft).add(pasteboard.pictures)
		try await wait { draft.items.count == 1 }
		assertStill(draft)
		session.submit("Look", in: chat)
		try await wait { says.withLock { $0.count } == 3 && draft.isEmpty && !draft.isSending }
		XCTAssertNil(alerts.current)
	}
}
