import SwiftUI
import XCTest

@testable import WiredMacKit

/// The views in windows that are not shown.
class ViewTestCase: ServerTestCase {
	func makeModel(bookmarks: [String], browser: FakeBrowser = FakeBrowser()) throws -> AppModel {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		settings.profile = Profile(nick: "Alex", status: "Keeping the lights on")
		settings.bookmarks = bookmarks.map { name in
			Bookmark(name: name, address: ServerAddress(host: "\(name.lowercased()).example.com"), login: "guest")
		}

		return AppModel(settings: settings, certificates: certificates, passwords: TestPasswords(), serviceBrowser: browser)
	}

	/// Opens a window that is not on a screen, and closes it after the test.
	func openWindow(_ view: NSView, width: CGFloat, height: CGFloat, styleMask: NSWindow.StyleMask = .titled) -> NSWindow {
		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: styleMask,
			backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		// The animations of windows that are not on a screen never end, and each of them holds a thread.
		window.animationBehavior = .none
		window.contentView = view
		window.alphaValue = 0
		window.ignoresMouseEvents = true
		window.orderBack(nil)

		addTeardownBlock { @MainActor in
			window.close()
		}

		return window
	}

	/// Connects the administrator to a server with these files, whose sizes are only claimed. Folders end with a slash.
	func connect(_ model: AppModel, files: [(path: String, size: Int64)]) async throws -> (session: Session, server: TestServer, remote: URL) {
		let server = try await startServer(.proxied)
		let path = await server.nextLine()
		let remote = URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory)

		for name in ["readme.txt", "folder"] {
			try FileManager.default.removeItem(at: remote.appending(path: name))
		}

		for (path, size) in files {
			let url = remote.appending(path: path)

			if path.hasSuffix("/") {
				try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			} else {
				XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
				truncate(url.path, size)
			}
		}

		model.settings.downloadFolder = try makeFolder("Downloads")
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.last?.address == server.address && model.sessions.last?.privileges.deleteFiles == true }

		return (try XCTUnwrap(model.sessions.last), server, remote)
	}
}
