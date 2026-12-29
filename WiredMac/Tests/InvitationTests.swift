import XCTest

@testable import WiredMacKit

/// Invitations as text and as links, without a server.
final class InvitationTests: XCTestCase {
	private let code = "K7QF2MZX4RTB3WNA"

	private func text(_ address: String) throws -> String {
		Invitation(address: try XCTUnwrap(ServerAddress(address)), code: code).text(serverName: "Harbor", expires: Date(timeIntervalSince1970: 1_800_000_000))
	}

	func testText() throws {
		let date = Date(timeIntervalSince1970: 1_800_000_000).fullDescription

		XCTAssertEqual(try text("harbor.example.com"), """
			You are invited to the server “Harbor”. To create an account, you need Wired Classic 2.1 or later. You can download it here: https://github.com/docmeth02/wired/releases

			Open this link: wired://harbor.example.com/?invite=\(code)

			If the link does not work, enter the address on the start page, choose “Create an Account…” and enter the code:

			Address: harbor.example.com
			Invitation code: K7QF 2MZX 4RTB 3WNA

			The code creates one account, and is valid until \(date).
			""")

		for (address, link) in [("harbor.example.com:2010", "wired://harbor.example.com:2010/"), ("2001:db8::1", "wired://[2001:db8::1]/"), ("[2001:db8::1]:2010", "wired://[2001:db8::1]:2010/")] {
			let text = try text(address)

			XCTAssertTrue(text.contains("Open this link: \(link)?invite=\(code)\n"), text)
			XCTAssertTrue(text.contains("\nAddress: \(address)\n"), text)
			// What is written there can be typed.
			XCTAssertEqual(ServerAddress(address), Invitation("\(link)?invite=\(code)")?.address)
		}
	}

	/// An address that others can't use is not in the text, and neither is a link with it.
	func testLocalAddresses() throws {
		for address in ["localhost", "LOCALHOST:2010", "harbor", "harbor.local", "harbor.local.", "nas.lan", "nas.home.arpa", "127.0.0.1", "127.1.2.3:2010", "127.1", "0177.0.0.1", "0x7f.0.0.1", "2130706433", "127.0.0。1", "0.0.0.0", "10.1.2.3", "172.16.0.1", "172.31.255.1",
			"192.168.1.20", "169.254.1.1", "100.100.1.1", "::1", "::", "fe80::1", "fe80::1%en0", "fd12::1", "[fc00::1]:2010", "::ffff:192.168.1.20"] {
			let address = try XCTUnwrap(ServerAddress(address.contains("%") ? "[\(address.replacing("%", with: "%25"))]" : address), address)

			XCTAssertTrue(address.isLocal, address.host)

			let text = Invitation(address: address, code: code).text(serverName: "Harbor", expires: .now)

			XCTAssertFalse(text.contains("wired://") || text.lowercased().contains(address.host.lowercased() + "\n"), text)
			XCTAssertTrue(text.contains("\nAddress: [address of the server]\nInvitation code: K7QF 2MZX 4RTB 3WNA"), text)
		}

		for address in ["harbor.example.com", "local.example.com", "example.localnet.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.1.1", "100.63.1.1", "100.128.1.1", "2001:db8::1", "::ffff:8.8.8.8"] {
			XCTAssertEqual(ServerAddress(address)?.isLocal, false, address)
		}
	}

	func testLinks() throws {
		let address = ServerAddress(host: "harbor.example.com", port: 2010), link = "wired://harbor.example.com:2010/?invite=\(code)"

		XCTAssertEqual(Invitation(address: address, code: code).link, link)

		for link in [link, " \(link)\n", "WIRED://harbor.example.com:2010?invite=\(code)", "harbor.example.com:2010/?invite=\(code)", link + "&invite=AAAABBBBCCCCDDDD", link + "&login=admin&password=secret",
			"wired://harbor.example.com:2010/?a=1&invite=\(code)#b", "wired://sam:secret@harbor.example.com:2010/?invite=\(code)"] {
			XCTAssertEqual(Invitation(link), Invitation(address: address, code: code), link)
		}

		for link in ["", "harbor.example.com", "wired://harbor.example.com:2010/", "wired://harbor.example.com:2010/?invite", "wired://harbor.example.com:2010/?invite=", "wired://harbor.example.com:2010/?invite=%20", "wired://harbor.example.com:2010/?invite=&invite=\(code)",
			"wired://harbor.example.com:2010/?Invite=\(code)", "wired://harbor.example.com:99999/?invite=\(code)", "wired:///?invite=\(code)", "https://harbor.example.com:2010/?invite=\(code)",
			"wiredtracker://harbor.example.com:2010/?invite=\(code)"] {
			XCTAssertNil(Invitation(link), link)
		}

		// The host must not become another one when the link is written again.
		for host in ["harbor%252Eevil.example.com", "harbor%E3%80%82evil.example.com", "harbor。evil.example.com", "harbor%E2%91%A0.example.com", "harbor①.example.com", "harbor%EF%BC%8Eevil.example.com", "%EF%BC%91.example.com", "harbor%E2%80%8B.example.com", "[harbor%40evil]", "sam@harbor%40evil.example.com", "harbor%3A2010", "harbor.example.com%40evil.example.com", "harbor.example.com%2Fevil", "harbor.example.com%3Fa", "harbor.example.com%23a", "harbor%5Cevil.example.com", "harbor%20evil.example.com", "harbor%0Aevil.example.com"] {
			XCTAssertNil(Invitation("wired://\(host)/?invite=\(code)"), host)
		}

		for (host, written) in [("[2001:db8::1]", "2001:db8::1"), ("HARBOR.example.com", "HARBOR.example.com"), ("xn--mwe-sna.example.com", nil), ("m%C3%B6we.example.com", nil), ("möwe.example.com", nil), ("mo%CC%88we.example.com", nil), ("xn--hrbor-4ve.example.com", nil), ("[fe80::1%25en0]", "fe80::1%en0"), ("sam@harbor_1.example.com", "harbor_1.example.com")] {
			let invitation = try XCTUnwrap(Invitation("wired://\(host)/?invite=\(code)"), host)

			XCTAssertEqual(Invitation(invitation.link), invitation)
			written.map { XCTAssertEqual(invitation.address.host, $0) }
		}

		// A name with other letters, as the user has typed it.
		let own = Invitation(address: try XCTUnwrap(ServerAddress("möwe.example.com")), code: code)

		XCTAssertEqual(Invitation(own.link)?.address.key, own.address.key)

		// What is no code only gets to the form, in one short line.
		XCTAssertEqual(Invitation("wired://harbor.example.com/?invite=a%0Ab")?.code.contains("\n"), false)
		XCTAssertEqual(Invitation("wired://harbor.example.com/?invite=\(String(repeating: "A", count: 1000))")?.code.count, 40)
	}

	/// Whoever doesn't know invitations only sees the server, also Wired Classic 2.0, which reads links in this way.
	func testAddressOfLink() {
		XCTAssertEqual(ServerAddress("wired://harbor.example.com/?invite=\(code)"), ServerAddress(host: "harbor.example.com"))
		XCTAssertEqual(ServerAddress("wired://[2001:db8::1]:2010/?invite=\(code)"), ServerAddress(host: "2001:db8::1", port: 2010))
	}
}
