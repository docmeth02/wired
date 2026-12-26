import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// A data folder as version 1.4.2 has left it, which `Data/1.4.2` holds but for the certificate and its key.
final class UpgradeTests: ServerAppTestCase {
	private func contents() throws -> [String: Data] {
		var contents: [String: Data] = [:]

		for name in try FileManager.default.subpathsOfDirectory(atPath: path("")) {
			var isDirectory: ObjCBool = false

			FileManager.default.fileExists(atPath: path(name), isDirectory: &isDirectory)

			if !isDirectory.boolValue {
				contents[name] = try Data(contentsOf: URL(filePath: path(name)))
			}
		}

		return contents
	}

	func testChangingOneSettingKeepsEverythingElse() async throws {
		let sources = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_SERVER_SOURCES"], "run this with ctest")

		try FileManager.default.copyItem(atPath: sources + "/Tests/Data/1.4.2", toPath: path(""))
		// The application reads the settings when it starts, after this.
		WCSettings.shared().reload()

		let openssl = try Process.run(URL(filePath: "/usr/bin/openssl"), arguments: ["req", "-x509", "-newkey", "rsa:2048", "-nodes",
			"-days", "30", "-subj", "/CN=harbor.example.com", "-keyout", path("etc/certificate.pem"), "-out", path("etc/certificate.pem")])

		openssl.waitUntilExit()
		XCTAssertEqual(openssl.terminationStatus, 0)

		let before = try contents()
		let model = makeModel()

		model.open()
		XCTAssertTrue(model.isLoaded)
		XCTAssertEqual(model.config.name, "Harbor Lights")
		XCTAssertEqual(model.config.port, "4871")
		XCTAssertEqual(model.config.logLines, "500")
		XCTAssertEqual(model.accounts.rows.map(\.name).sorted(), ["admin", "guest", "members", "mira"])

		guard case .valid = model.config.certificate else { return XCTFail("no certificate") }

		// Looking at everything saves nothing.
		for page in ServerModel.Page.allCases {
			model.show(page)

			for row in model.accounts.rows {
				model.accounts.select(row.id)
			}
		}

		XCTAssertTrue(model.save())
		XCTAssertEqual(try contents(), before)

		model.config.name = "Owls"
		XCTAssertTrue(model.save())

		var expected = before
		let config = String(decoding: try XCTUnwrap(before["etc/wired.conf"]), as: UTF8.self)

		XCTAssertTrue(config.contains("\nname = Harbor Lights\n"))
		expected["etc/wired.conf"] = Data(config.replacingOccurrences(of: "\nname = Harbor Lights\n", with: "\nname = Owls\n").utf8)
		XCTAssertEqual(try contents(), expected)
		XCTAssertEqual(model.mayQuit(), .now)
		XCTAssertEqual(try contents(), expected)
		XCTAssertTrue(prompter.questions.isEmpty && prompter.passwordRequests.isEmpty && prompter.errors.isEmpty,
			"\(prompter.questions) \(prompter.passwordRequests) \(prompter.errors)")
	}
}
