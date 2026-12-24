import XCTest

@testable import WiredMacKit

final class ServerAddressTests: XCTestCase {
	func testAddresses() {
		let addresses: [(String, String, Int, String)] = [
			("harbor.example.com", "harbor.example.com", 2000, "harbor.example.com"),
			(" harbor.example.com:3000 ", "harbor.example.com", 3000, "harbor.example.com:3000"),
			("192.0.2.1:65535", "192.0.2.1", 65535, "192.0.2.1:65535"),
			("2001:db8::1", "2001:db8::1", 2000, "2001:db8::1"),
			("[2001:db8::1]:3000", "2001:db8::1", 3000, "[2001:db8::1]:3000"),
			("WIRED://harbor.example.com", "harbor.example.com", 2000, "harbor.example.com"),
			("wired://harbor.example.com:3000/", "harbor.example.com", 3000, "harbor.example.com:3000"),
		]

		for (text, host, port, name) in addresses {
			let address = ServerAddress(text)

			XCTAssertEqual(address, ServerAddress(host: host, port: port), text)
			XCTAssertEqual(address?.displayName, name)
		}
	}

	func testTrackerAddresses() {
		XCTAssertEqual(ServerAddress("tracker.example.com", of: .tracker), ServerAddress(host: "tracker.example.com", port: 2002))
		XCTAssertEqual(ServerAddress("wiredtracker://tracker.example.com:3000/", of: .tracker)?.port, 3000)
		XCTAssertEqual(ServerAddress(host: "a", port: 2002).displayName(of: .tracker), "a")
		XCTAssertEqual(ServerAddress(host: "a", port: 2000).displayName(of: .tracker), "a:2000")
		XCTAssertNil(ServerAddress("wired://tracker.example.com", of: .tracker))
		XCTAssertNil(ServerAddress("wiredtracker://tracker.example.com"))
	}

	func testInvalidAddresses() {
		for text in ["", " ", ":3000", "a:0", "a:65536", "a:-1", "a:b", "http://example.com", "wired://", "user@example.com"] {
			XCTAssertNil(ServerAddress(text), text)
		}
	}
}
