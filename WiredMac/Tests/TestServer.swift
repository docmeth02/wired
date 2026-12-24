import Foundation
import XCTest

@testable import WiredMacKit

/// A server in a process of its own; see server.py.
@MainActor
final class TestServer {
	enum Kind: String {
		case wired, trackerd, scripted, silent
	}

	private(set) var address = ServerAddress(host: "127.0.0.1", port: 0)

	private let process = Process()
	private let input = Pipe()
	private let output: AsyncStream<String>

	init(_ kind: Kind) async throws {
		let environment = ProcessInfo.processInfo.environment
		let pipe = Pipe()

		process.executableURL = URL(filePath: try XCTUnwrap(environment["PYTHON"], "run this with ctest"))
		process.arguments = [try XCTUnwrap(environment["TEST_SERVER"]), kind.rawValue]
		process.standardInput = input
		process.standardOutput = pipe
		try process.run()

		output = AsyncStream { continuation in
			Task {
				var lines = pipe.fileHandleForReading.bytes.lines.makeAsyncIterator()

				while let line = try? await lines.next() {
					continuation.yield(line)
				}

				continuation.finish()
			}
		}

		let port = await nextLine().flatMap { Int($0) }

		address.port = try XCTUnwrap(port, "the server did not start")
	}

	/// Stops the server, which fails if a daemon has reported an error.
	func stop() {
		try? input.fileHandleForWriting.close()
		process.waitUntilExit()
		XCTAssertEqual(process.terminationStatus, 0)
	}

	func nextLine() async -> String? {
		for await line in output {
			return line
		}

		return nil
	}

	/// Sends bytes from a scripted server.
	func send(_ data: Data) throws {
		try input.fileHandleForWriting.write(contentsOf: Data((data.base64EncodedString() + "\n").utf8))
	}

	/// Sends a message, with "|" for the separator of fields.
	func send(_ message: String) throws {
		try send(Data(message.replacing("|", with: "\u{1C}").utf8) + [4])
	}

	func closeConnection() throws {
		try send(Data())
	}

	/// The next command that a scripted server has received, with "|" for the separator of arguments.
	func nextCommand() async -> String? {
		await nextLine().flatMap { Data(base64Encoded: $0) }.map { data in
			String(decoding: data, as: UTF8.self).replacing("\u{1C}", with: "|")
		}
	}
}

/// Preferences and servers that are removed after each test.
@MainActor
class ServerTestCase: XCTestCase {
	private let folder = FileManager.default.temporaryDirectory.appending(path: "WiredMacTest-\(UUID().uuidString)")

	/// A path, so that nothing is written to the preferences of the user.
	var applicationID: String {
		folder.appending(path: "Preferences").path
	}

	override func setUp() async throws {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	}

	override func tearDown() async throws {
		try FileManager.default.removeItem(at: folder)
	}

	var certificates: CertificateStore {
		CertificateStore(applicationID: applicationID)
	}

	func wait(file: StaticString = #filePath, line: UInt = #line, until condition: @escaping () -> Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(20)

		while !condition() {
			if ContinuousClock.now > deadline {
				XCTFail("timeout", file: file, line: line)

				throw CancellationError()
			}

			try await Task.sleep(for: .milliseconds(10))
		}
	}

	func startServer(_ kind: TestServer.Kind) async throws -> TestServer {
		let server = try await TestServer(kind)

		addTeardownBlock { @MainActor in
			server.stop()
		}

		return server
	}
}
