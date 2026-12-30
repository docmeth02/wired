import Foundation
import XCTest

@testable import WiredMacKit

/// A server in a process of its own; see server.py.
@MainActor
final class TestServer {
	enum Kind: String {
		case wired, joining, proxied, trackerd, scripted, hostile, impostor, silent
	}

	/// What real and hostile servers know.
	enum Version: String {
		case plain
		/// All of Wired 1.2 that the server knows.
		case extended
		/// The same and what the server doesn't know yet, from the script.
		case simulated
	}

	private(set) var address = ServerAddress(host: "127.0.0.1", port: 0)

	private let process = Process()
	private let input = Pipe()
	private let output: AsyncStream<String>

	init(_ kind: Kind, options: [String] = []) async throws {
		let environment = ProcessInfo.processInfo.environment
		let pipe = Pipe()

		process.executableURL = URL(filePath: try XCTUnwrap(environment["PYTHON"], "run this with ctest"))
		process.arguments = [try XCTUnwrap(environment["TEST_SERVER"]), kind.rawValue] + options
		process.standardInput = input
		process.standardOutput = pipe
		try process.run()

		output = AsyncStream { continuation in
			// The lines of a file handle would have to wait for those of another server.
			Thread.detachNewThread {
				var buffer = Data()

				while case let data = pipe.fileHandleForReading.availableData, !data.isEmpty {
					buffer.append(data)

					while let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
						continuation.yield(String(decoding: buffer[..<end], as: UTF8.self))
						buffer.removeSubrange(...end)
					}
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

	/// Tells a proxied server what to do with connections, a real one to change or to start again, or a joining one how to
	/// register, and waits until this is done.
	func order(_ command: String) async throws {
		try input.fileHandleForWriting.write(contentsOf: Data("\(command)\n".utf8))

		let answer = await nextLine()

		XCTAssertEqual(answer, "ok")
	}

	func closeConnection() throws {
		try send(Data())
	}

	/// Lets a scripted server answer all commands, those of the login like any server.
	///
	/// With an agreement such as "x1 draft=1", it ends commands with tags like a server for Wired 1.2, with an error among the
	/// replies as the result, or a 211 without its tag. "#" in a reply stands for the tag. `people` are the users in the chat
	/// instead of the one who has logged in.
	func answer(agreement: String? = nil, parameters: @autoclosure @escaping () -> String = "protocol=1.2 command=262144 text=65536",
		people: @autoclosure @escaping () -> [String]? = nil,
		with replies: @escaping (String) -> [String] = { _ in [] }) -> Task<Void, any Error> {
		Task {
			while let line = await nextCommand() {
				let parts = line.hasPrefix("@") ? line.dropFirst().split(separator: " ", maxSplits: 1).map(String.init) : []
				let tag = parts.first
				let command = parts.last ?? line
				let flags = Array(repeating: "1", count: 18).joined(separator: "|")

				let usual: [String] = switch command.prefix(while: { $0 != " " }) {
				case "HELLO": ["200 Wired/1.4|1.1|Harbor||"]
				case "CLIENT": agreement.map { ["210 \($0)|\(parameters())"] } ?? []
				case "PASS": ["201 9"]
				case "PING": ["202 Pong"]
				case "PRIVILEGES": ["602 \(flags)|0|0|0|0|1"]
				case "WHO": (people() ?? ["9|0|1|0|Alex|alex|127.0.0.1|||\(agreement == nil ? "" : "|member=1|extended=1")"]).map { "310 1|\($0)" } + ["311 1"]
				default: replies(command)
				}

				guard let tag else {
					try usual.forEach(send)
					continue
				}

				let error = usual.first { $0.hasPrefix("5") }
				let end = usual.first { $0.hasPrefix("211 ") }?.dropFirst(4) ?? error?.prefix { $0 != " " } ?? "0"

				try usual.filter { !$0.hasPrefix("5") && !$0.hasPrefix("211 ") }.map { $0.replacing("#", with: tag) }.forEach(send)
				try send("211 \(tag)|\(end)")
			}
		}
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
	/// The folder for all tests. It is removed at the end, because the system may write preferences late.
	nonisolated static let commonFolder = FileManager.default.temporaryDirectory.appending(path: "WiredMacTest-\(UUID().uuidString)")

	private let folder = commonFolder.appending(path: UUID().uuidString)

	let alerts = AlertQueue()
	class var serverVersion: TestServer.Version { .plain }
	/// Whether real and hostile servers know Wired 1.2.
	static var usesExtendedServers: Bool { serverVersion != .plain }

	/// Those of each user, by nick.
	private(set) var settings: [String: Settings] = [:]

	/// A path, so that nothing is written to the preferences of the user.
	var applicationID: String {
		folder.appending(path: "Preferences").path
	}

	/// A folder for the test.
	func makeFolder(_ name: String) throws -> URL {
		let url = folder.appending(path: name, directoryHint: .isDirectory)

		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

		return try url.resolvingLinks()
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
				XCTFail("timeout" + (alerts.current.map { ", and an alert: \($0)" } ?? ""), file: file, line: line)

				throw CancellationError()
			}

			try await Task.sleep(for: .milliseconds(10))
		}
	}

	func startServer(_ kind: TestServer.Kind, version: TestServer.Version? = nil) async throws -> TestServer {
		try await startServer(kind, options: [(version ?? Self.serverVersion).rawValue])
	}

	/// The real one, which also listens on "::1".
	func startServerWithTwoAddresses() async throws -> TestServer {
		try await startServer(.wired, options: [TestServer.Version.extended.rawValue, "both"])
	}

	/// A server for Wired 1.2 where users can create accounts, or not.
	func startJoiningServer(_ mode: RegistrationMode = .invite, version: TestServer.Version? = nil, with features: String...) async throws -> TestServer {
		try await startServer(.joining, options: [mode.rawValue, (version ?? joiningVersion).rawValue] + features)
	}

	/// The same with boards, of which one has the news.
	func startBoardServer() async throws -> TestServer {
		try await startJoiningServer(with: "boards")
	}

	private var joiningVersion: TestServer.Version {
		Self.serverVersion == .simulated ? .simulated : .extended
	}

	private func startServer(_ kind: TestServer.Kind, options: [String]) async throws -> TestServer {
		let server = try await TestServer(kind, options: options)

		addTeardownBlock { @MainActor in
			server.stop()
		}

		return server
	}

	/// A file as a server describes it.
	func file(_ path: String, kind: RemoteFile.Kind = .file, size: UInt64 = 0) throws -> RemoteFile {
		try RemoteFile(Fields("\(path)\u{1C}\(kind.rawValue)\u{1C}\(size)\u{1C}\u{1C}"))
	}

	/// Logs in a user with preferences of their own, which stay the same for a nick. All accounts but that of guests have a password.
	func logIn(_ nick: String, to server: TestServer, at host: String? = nil, login: String = Credentials.guest, password: String? = nil,
		image: Data? = nil, pictureCache: PictureCache? = nil, memberIconCache: MemberIconCache? = nil) async throws -> Session {
		let defaults = try XCTUnwrap(UserDefaults(suiteName: "\(applicationID) \(nick)"))
		let settings = Settings(defaults: defaults)

		self.settings[nick] = settings
		settings.profile = Profile(nick: nick, status: "", image: image)

		var address = server.address

		if let host {
			address.host = host
		}

		let credentials = Credentials(login: login, password: password ?? (login == Credentials.guest ? "" : "secret"))
		let login = try await Login(to: address, with: credentials, as: settings.profile, certificates: certificates)
		let session = Session(login, address: address, credentials: credentials, settings: settings,
			certificates: certificates, alerts: alerts, reservedPaths: ReservedPaths(), pictureCache: pictureCache, memberIconCache: memberIconCache, reconnectDelay: 0.1...0.2)

		addTeardownBlock { @MainActor in
			session.close()
		}

		try await wait { !session.publicChat.isLoading }

		return session
	}
}
