import XCTest

@testable import WiredMacKit

@MainActor
final class LinkHandlerTests: XCTestCase {
	private final class FakeHandlers: LinkHandlers {
		var handlers: [String: String]
		var refusesChanges = false
		private(set) var attempts: Set<String> = []

		init(_ handlers: [String: String]) {
			self.handlers = handlers
		}

		func handler(of scheme: String) -> String? { handlers[scheme] }

		func makeThisHandler(of scheme: String) async throws {
			attempts.insert(scheme)

			if refusesChanges { throw CocoaError(.userCancelled) }

			handlers[scheme] = "this"
		}
	}

	func testOnlyLinksOfTheOldClientAreTaken() async {
		let handlers = FakeHandlers(["wired": "com.zanka.WiredClient", "wiredtracker": "com.example.other", "https": "com.zanka.WiredClient"])

		await handlers.takeLinksFromOldClient()
		XCTAssertEqual(handlers.handlers, ["wired": "this", "wiredtracker": "com.example.other", "https": "com.zanka.WiredClient"])
	}

	func testRefusalOfOneDoesNotStopTheOther() async {
		let handlers = FakeHandlers(["wired": "com.zanka.WiredClient", "wiredtracker": "com.zanka.WiredClient"])

		handlers.refusesChanges = true
		await handlers.takeLinksFromOldClient()
		XCTAssertEqual(handlers.attempts, ["wired", "wiredtracker"])
	}
}
