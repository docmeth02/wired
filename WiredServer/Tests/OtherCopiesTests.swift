import WiredServerModel
import XCTest

@testable import WiredServerKit

/// Finds applications that an update has left behind.
final class OtherCopiesTests: ServerAppTestCase {
	private var urls: [URL] = []
	private lazy var defaults = UserDefaults(suiteName: folder.lastPathComponent)!

	override func tearDown() async throws {
		defaults.removePersistentDomain(forName: folder.lastPathComponent)
		try await super.tearDown()
	}

	@discardableResult
	private func makeApplication(_ path: String, version: String?) throws -> URL {
		let url = folder.appending(path: path), contents = url.appending(path: "Contents")

		try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
		try PropertyListEncoder().encode(["CFBundleIdentifier": "org.example.server", "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL"].compactMapValues(\.self))
			.write(to: contents.appending(path: "Info.plist"))
		urls.append(url)

		return url
	}

	private func copies(of application: URL) -> OtherCopies {
		OtherCopies(application: application, folders: [folder.appending(path: "Applications")], defaults: defaults) {
			XCTAssertEqual($0, "org.example.server")

			return self.urls
		}
	}

	private func names(_ copies: [OtherCopy]) -> [String] { copies.map(\.name) }

	func testFinding() throws {
		let copies = copies(of: try makeApplication("Applications/Wired Classic Server.app", version: "2.0"))

		XCTAssertEqual(copies.find(), [])

		let old = try makeApplication("Applications/Wired Server.app", version: "2.0")

		try makeApplication("Applications/Old/Wired Classic Server.app", version: "1.4.3")
		try makeApplication("Applications/Same/Wired Classic Server.app", version: "2.0")
		try makeApplication("Applications/New/Wired Server.app", version: "2.10")
		try makeApplication("Trash/Wired Server.app", version: "1.4.3")
		try makeApplication("build/Wired Server.app", version: "2.0")
		urls.append(folder.appending(path: "Applications/Gone.app"))

		let found = copies.find()

		XCTAssertEqual(names(found), ["Wired Server", "Wired Classic Server"])
		XCTAssertEqual(found.map(\.folderName), ["Applications", "Old"])
		XCTAssertEqual(copies.find(), [], "it is only said once")
		XCTAssertEqual(names(copies.find(again: true)), ["Wired Server", "Wired Classic Server"])

		// One that comes back is new again.
		let place = folder.appending(path: "Moved.app")

		try FileManager.default.moveItem(at: old, to: place)
		XCTAssertEqual(copies.find(), [])
		try FileManager.default.moveItem(at: place, to: old)
		XCTAssertEqual(names(copies.find()), ["Wired Server"])
	}

	/// Without an identifier or a version, nothing is known about the others.
	func testUnknownApplication() throws {
		try makeApplication("Applications/Wired Server.app", version: "1.4.3")
		XCTAssertEqual(copies(of: folder).find(), [])
		XCTAssertEqual(copies(of: try makeApplication("Unknown.app", version: nil)).find(), [])
		try makeApplication("Applications/Unknown.app", version: nil)
		XCTAssertEqual(names(copies(of: try makeApplication("New.app", version: "2.0")).find()), ["Wired Server"])
	}

	/// It has not replaced the other one yet, and says so later.
	func testOpenedFromATemporaryPlace() throws {
		try makeApplication("Applications/Wired Server.app", version: "1.4.3")
		XCTAssertEqual(copies(of: try makeApplication("AppTranslocation/New.app", version: "2.0")).find(), [])
		XCTAssertEqual(names(copies(of: try makeApplication("New.app", version: "2.0")).find()), ["Wired Server"])
	}

	func testFolders() {
		XCTAssertEqual(OtherCopies().folders.map { $0.path }.sorted(), ["/Applications", URL.homeDirectory.appending(path: "Applications").path])
	}

	/// The hint doesn't depend on a server that starts at login, but comes again when that was taken over.
	func testHint() async throws {
		let application = try makeApplication("Applications/Wired Classic Server.app", version: "2.0")

		try makeApplication("Applications/Wired Server.app", version: "1.4.3")
		_ = try await openModel()

		for _ in 0..<2 {
			makeModel(otherCopies: copies(of: application)).open()
			XCTAssertEqual(names(prompter.copies), ["Wired Server"])
		}

		let agent = WCLaunchAgent.shared()!, model = makeModel()

		prompter.passwords = ["secret"]
		model.open()
		model.config.setStartsAtLogin(true)
		defer { model.config.setStartsAtLogin(false) }

		try String(contentsOfFile: agent.loginPath(), encoding: .utf8)
			.replacing(try XCTUnwrap(WCServer.shared().executablePath()), with: "/Applications/Wired Server.app/Contents/MacOS/wired")
			.write(toFile: agent.loginPath(), atomically: true, encoding: .utf8)
		makeModel(otherCopies: copies(of: application)).open()
		XCTAssertEqual(prompter.takeovers, ["Wired Server"])
		XCTAssertEqual(names(prompter.copies), ["Wired Server", "Wired Server"])
	}
}
