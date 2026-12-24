import SwiftUI
import XCTest

@testable import WiredMacKit

/// Draws the window without showing it. If WIRED_MAC_IMAGES names a folder, the images are saved there.
final class ViewTests: ServerTestCase {
	private func makeModel(bookmarks: [String]) throws -> AppModel {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		settings.profile = Profile(nick: "Alex", status: "Keeping the lights on")
		settings.bookmarks = bookmarks.map { name in
			Bookmark(name: name, address: ServerAddress(host: "\(name.lowercased()).example.com"), login: "guest")
		}

		return AppModel(settings: settings, certificates: certificates, passwords: TestPasswords())
	}

	private func draw(_ model: AppModel, name: String) async throws {
		for appearance in [NSAppearance.Name.aqua, .darkAqua] {
			let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1180, height: 760),
				styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)

			window.isReleasedWhenClosed = false
			window.titlebarAppearsTransparent = true
			window.titleVisibility = .hidden
			window.appearance = NSAppearance(named: appearance)
			window.contentView = NSHostingView(rootView: MainView(model: model))
			window.alphaValue = 0
			window.ignoresMouseEvents = true
			window.orderBack(nil)
			defer { window.close() }

			try await Task.sleep(for: .milliseconds(500))

			let view = try XCTUnwrap(window.contentView?.superview)
			let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			view.cacheDisplay(in: view.bounds, to: image)

			let background = try XCTUnwrap(image.colorAt(x: image.pixelsWide - 20, y: image.pixelsHigh - 20)?.usingColorSpace(.sRGB))

			XCTAssertEqual(background.brightnessComponent > 0.5, appearance == .aqua, "\(name) \(appearance.rawValue)")

			if let folder = ProcessInfo.processInfo.environment["WIRED_MAC_IMAGES"] {
				let file = URL(filePath: folder).appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png")

				try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
			}
		}
	}

	func testStart() async throws {
		try await draw(makeModel(bookmarks: []), name: "start-empty")
		try await draw(makeModel(bookmarks: ["Harbor", "Owls", "Attic"]), name: "start")
	}

	func testConnected() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: ["Owls"])

		model.form.address = server.address.hostAndPort
		model.connect()

		while model.isConnecting {
			try await Task.sleep(for: .milliseconds(10))
		}

		XCTAssertEqual(model.connections.count, 1)
		try await draw(model, name: "connected")
		model.connections.first?.session.disconnect()
	}
}
