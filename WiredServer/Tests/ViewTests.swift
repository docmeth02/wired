import SwiftUI
import XCTest

@testable import WiredServerKit

/// What the pages do with buttons and fields, in a window that is not shown.
final class ViewTests: ServerAppTestCase {
	/// The fields of a tracker go away while one of them has the focus.
	func testRemovingTrackers() async throws {
		showAllToAccessibility()

		let model = try await openModel()

		model.config.trackers = ["one", "two", "three"].map { ConfigModel.Tracker(url: "wiredtracker://\($0).example.com/") }
		model.show(.advanced)

		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 1200)
		let press = NSSelectorFromString("accessibilityPerformPress")

		func buttons(in object: NSObject) -> [NSObject] {
			(object.accessibilityName == "Remove Tracker" && object.responds(to: press) ? [object] : []) + object.accessibilityElements.flatMap(buttons)
		}

		func field(in view: NSView?, with text: String) -> NSTextField? {
			view.flatMap { view in
				(view as? NSTextField).flatMap { $0.stringValue == text ? $0 : nil } ?? view.subviews.lazy.compactMap { field(in: $0, with: text) }.first
			}
		}

		for index in [0, 1, 0] {
			var hosts = model.config.trackers.map(\.host)

			try await wait { buttons(in: window).count == hosts.count && field(in: window.contentView, with: hosts[index]) != nil }
			window.makeFirstResponder(field(in: window.contentView, with: hosts[index]))
			try await wait { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
			buttons(in: window)[index].perform(press)
			try await Task.sleep(for: .milliseconds(150))
			hosts.remove(at: index)
			XCTAssertEqual(model.config.trackers.map(\.host), hosts)
		}
	}
}
