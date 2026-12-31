import Foundation
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// Answers the dialogs, and keeps what was asked and reported.
@MainActor
final class TestPrompter: Prompter {
	/// The questions that are agreed to; all others are declined.
	var agreements: [Question] = []
	/// The same for all resets, whatever the numbers are.
	var agreesToResets = false
	/// Given in this order; without one, the user cancels.
	var passwords: [String] = []
	private(set) var questions: [Question] = []
	private(set) var passwordRequests: [String] = []
	private(set) var refusedNames: [String] = []
	private(set) var takeovers: [String] = []
	private(set) var copies: [OtherCopy] = []
	private(set) var errors: [NSError] = []
	private(set) var replaced: [[URL]] = []
	private(set) var recoveries: [[URL]] = []
	private(set) var recoveredRestores = 0
	private(set) var restored: [[URL]] = []
	private(set) var sharedPaths: [String] = []
	private(set) var backups: [ServerBackup.Outcome] = []
	/// Without one, the user cancels. The names are those that were suggested.
	var backupPlace: BackupPlace?
	var backupToOpen: URL?
	private(set) var suggestedNames: [String] = []
	private(set) var sizesOfFiles: [UInt64] = []
	var agreesToRestores = false
	private(set) var recoveryErrors: [NSError] = []
	/// Removes what is in the way, and says whether to try again.
	var onRecoveryError: (() -> Bool)?

	func confirms(_ question: Question) -> Bool {
		questions.append(question)

		if case .reset = question { return agreesToResets }
		if case .restore = question { return agreesToRestores }

		return agreements.contains(question)
	}

	func refuse(name: String) {
		refusedNames.append(name)
	}

	func announceTakeover(from application: String) {
		takeovers.append(application)
	}

	func report(_ copy: OtherCopy) {
		copies.append(copy)
	}

	func password(forAdministrator name: String) -> String? {
		passwordRequests.append(name)

		return passwords.isEmpty ? nil : passwords.removeFirst()
	}

	func newPassword(forAdministrator name: String) -> String? {
		password(forAdministrator: name)
	}

	func announceReset(replaced urls: [URL]) {
		replaced.append(urls)
	}

	func announceRestore(replaced urls: [URL], filesPath: String) {
		restored.append(urls)
		sharedPaths.append(filesPath)
	}

	func announceRecovery(unused urls: [URL], isRunning: Bool, isRestore: Bool) {
		recoveries.append(urls)
		recoveredRestores += isRestore ? 1 : 0
	}

	func placeForBackup(named name: String, sizeOfFiles: @escaping @Sendable () throws -> UInt64) async -> BackupPlace? {
		suggestedNames.append(name)
		sizesOfFiles.append((try? sizeOfFiles()) ?? 0)

		return backupPlace
	}

	func backupToRestore() async -> URL? {
		backupToOpen
	}

	func announceBackup(_ outcome: ServerBackup.Outcome) {
		backups.append(outcome)
	}

	func triesAgain(after error: any Error) -> Bool {
		recoveryErrors.append(error as NSError)

		return onRecoveryError?() ?? false
	}

	func show(_ error: any Error) {
		errors.append(error as NSError)
	}
}

private final class ButtonSpy: NSObject {
	private(set) var title: String?

	@objc func press(_ button: NSButton) {
		title = button.title
	}
}

/// A data folder of its own for each test, whose server never uses the ports or the job of a real one.
@MainActor
class ServerAppTestCase: XCTestCase {
	nonisolated static let commonFolder = FileManager.default.temporaryDirectory.appending(path: "WiredServerTest-\(UUID().uuidString)")

	private(set) var folder = commonFolder
	let prompter = TestPrompter()
	private var models: [ServerModel] = []

	nonisolated static func useFolder(_ url: URL) {
		setenv(WCDataPathEnvironmentKey, url.path, 1)
		precondition(WCSettings.hasCustomDataPath())
	}

	override func setUp() async throws {
		// The name is that of the launch agent of the test.
		let name = UUID().uuidString

		folder = Self.commonFolder.appending(path: name)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		Self.useFolder(folder.appending(path: name))
		WCSettings.shared().reload()
	}

	override func tearDown() async throws {
		models.forEach {
			$0.status.stop()
			$0.log.stop()
		}

		XCTAssertTrue(WCLaunchAgent.shared().label().hasPrefix("com.zanka.WiredServer.agent.test."))

		if WCServer.shared().isRunning() {
			try WCServer.shared().stop()
		}

		try WCLaunchAgent.shared().remove()
		chmod(path(""), 0o700)
		chmod(path("etc"), 0o700)
		try FileManager.default.removeItem(at: folder)
	}

	/// With the whole error, of which only the title would be in the log.
	nonisolated override func record(_ issue: XCTIssue) {
		var issue = issue

		if let suggestion = (issue.associatedError as NSError?)?.localizedRecoverySuggestion {
			issue.compactDescription += " " + suggestion
		}

		super.record(issue)
	}

	func path(_ name: String) -> String {
		WCExpandWiredPath(name)
	}

	func read(_ name: String) -> String {
		(try? String(contentsOfFile: path(name), encoding: .utf8)) ?? ""
	}

	func write(_ string: String, to name: String) throws {
		try string.write(toFile: path(name), atomically: true, encoding: .utf8)
	}

	/// All files in a folder, which is the data folder if there is no other, by their path.
	func contents(of folder: String? = nil) throws -> [String: Data] {
		let folder = folder ?? path("")
		var contents: [String: Data] = [:]

		for name in try FileManager.default.subpathsOfDirectory(atPath: folder) {
			var isDirectory: ObjCBool = false

			FileManager.default.fileExists(atPath: folder + "/" + name, isDirectory: &isDirectory)

			if !isDirectory.boolValue {
				contents[name] = try Data(contentsOf: URL(filePath: folder + "/" + name))
			}
		}

		return contents
	}

	func makeModel(oldInstallationPath: String? = nil, applicationPath: String = Bundle.main.bundlePath, otherCopies: OtherCopies = OtherCopies(urls: { _ in [] })) -> ServerModel {
		let model = ServerModel(prompter: prompter, oldInstallationPath: oldInstallationPath ?? folder.appending(path: "None").path,
			applicationPath: applicationPath, otherCopies: otherCopies)

		// Whatever the language of the system is, the images are the same.
		model.language = AppLanguage(applicationID: nil) { Bundle.main.preferredLocalizations }
		models.append(model)

		return model
	}

	/// The application after its first start, with a configuration that no real server uses.
	func openModel() async throws -> ServerModel {
		if !WCInstaller.isInstalled() {
			try WCInstaller.installDefaults()

			let port = try freePort()
			let config = try WCConfig(contentsOfFile: path("etc/wired.conf"))

			config.setString(String(port), forKey: "port")
			config.setString("127.0.0.1", forKey: "address")
			config.setString("no", forKey: "zeroconf")
			config.setString("", forKey: "tracker")
			try config.save()
		}

		let model = makeModel()

		model.open()
		XCTAssertTrue(model.isLoaded)

		return model
	}

	func wait(file: StaticString = #filePath, line: UInt = #line, until condition: @escaping () -> Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(60)

		while !condition() {
			if ContinuousClock.now > deadline {
				XCTFail("timeout: \(prompter.errors)", file: file, line: line)

				throw CancellationError()
			}

			try await Task.sleep(for: .milliseconds(50))
		}
	}

	/// Starts the server after setting the password of the administrator, if it has none. It writes its number when everything is
	/// ready, also the identities of the accounts, a new database and the folder for pictures.
	func start(_ model: ServerModel) async throws {
		prompter.passwords = ["secret"]
		model.startOrStop()
		try await wait { model.progress == nil && model.status.isRunning && !self.read("wired.pid").isEmpty }
	}

	/// What the server reads in a file with settings, in the order of the lines, without those that it doesn't know.
	func settings(readByServerFrom data: Data) throws -> [(key: String, value: Data)] {
		let file = folder.appending(path: "Read.conf"), log = folder.appending(path: "Read.log"), process = Process()

		FileManager.default.createFile(atPath: log.path, contents: nil)
		// It writes its default values first, and never these.
		try (Data("total downloads = 4242\n".utf8) + data).write(to: file)
		process.executableURL = URL(filePath: try XCTUnwrap(WCServer.shared().executablePath()))
		process.arguments = ["-t", "-D", "-l", "-d", path(""), "-f", file.path]
		process.standardError = try FileHandle(forWritingTo: log)
		process.standardOutput = FileHandle.nullDevice
		try process.run()
		process.waitUntilExit()

		let lines = try Data(contentsOf: log).split(separator: UInt8(ascii: "\n")).compactMap { line in
			line.range(of: Data(": Debug:   ".utf8)).map { Data(line[$0.upperBound...]) }
		}
		let first = try XCTUnwrap(lines.firstIndex(of: Data("total downloads = 4242".utf8)), "the server has not read it")

		return try lines[(first + 1)...].map { line in
			let range = try XCTUnwrap(line.range(of: Data(" = ".utf8)))

			return (String(decoding: line[..<range.lowerBound], as: UTF8.self).lowercased(), Self.unescaped(line[range.upperBound...]))
		}
	}

	/// The log has "\x1f" for what can't be printed.
	private static func unescaped(_ data: Data) -> Data {
		var result = Data(), rest = data[...]

		while let byte = rest.first {
			if rest.starts(with: Data("\\x".utf8)), let value = UInt8(String(decoding: rest.dropFirst(2).prefix(2), as: UTF8.self), radix: 16) {
				result.append(value)
				rest = rest.dropFirst(4)
			} else {
				result.append(byte)
				rest = rest.dropFirst()
			}
		}

		return result
	}

	/// What `session.py` finds.
	struct Found: Decodable, Equatable {
		var chat: [String]
		var ownsChat: Bool
		var boards: [String]
		var boardsOfGuests: [String]
	}

	@discardableResult
	func runSession(_ action: String, _ model: ServerModel, password: String = "secret", input: Pipe = Pipe(),
		line: UInt = #line) async throws -> Data {
		let environment = ProcessInfo.processInfo.environment
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(filePath: try XCTUnwrap(environment["PYTHON"], "run this with ctest"))
		process.arguments = [try XCTUnwrap(environment["WIRED_SERVER_SOURCES"]) + "/Tests/session.py", model.config.port, password, action]
		process.standardInput = input
		process.standardOutput = output
		try process.run()
		try await wait { !process.isRunning }
		XCTAssertEqual(process.terminationStatus, 0, line: line)

		return output.fileHandleForReading.readDataToEndOfFile()
	}

	func look(_ model: ServerModel, password: String = "new password", line: UInt = #line) async throws -> Found {
		try JSONDecoder().decode(Found.self, from: await runSession("look", model, password: password, line: line))
	}

	func stop(_ model: ServerModel) async throws {
		model.startOrStop()
		try await wait { model.progress == nil && !model.status.isRunning }
	}

	func identity(of name: String, in file: String) -> String? {
		file.split(separator: "\n").first { $0.hasPrefix(name + ":") }?.split(separator: ":").first { $0.hasPrefix("id=") }.map(String.init)
	}

	func query(_ statement: String, at path: String) throws -> String {
		let process = Process()
		let output = Pipe()

		process.executableURL = URL(filePath: "/usr/bin/sqlite3")
		process.arguments = ["file:\(path.replacing(" ", with: "%20"))?immutable=1", statement]
		process.standardOutput = output
		try process.run()

		// A pipe holds only a part of a long answer.
		let answer = output.fileHandleForReading.readDataToEndOfFile()

		process.waitUntilExit()
		XCTAssertEqual(process.terminationStatus, 0)

		return String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .newlines)
	}

	func hdiutil(_ arguments: String...) throws {
		let process = Process()

		process.executableURL = URL(filePath: "/usr/bin/hdiutil")
		process.arguments = arguments + ["-quiet"]
		try process.run()
		process.waitUntilExit()

		guard process.terminationStatus == 0 else {
			throw WCErrorWithDescription("hdiutil \(arguments.joined(separator: " ")) failed", "")
		}
	}

	/// A port whose next one is free as well, below those that the system hands out by itself. Both are reserved until this
	/// process ends, in the same way as `reserve_ports()` in harness.py does it.
	func freePort() throws -> Int {
		func isFree(_ port: Int) -> Bool {
			let descriptor = socket(AF_INET, SOCK_STREAM, 0)
			var address = sockaddr_in()

			address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
			address.sin_family = sa_family_t(AF_INET)
			address.sin_port = in_port_t(port).bigEndian
			address.sin_addr.s_addr = in_addr_t(0x7F00_0001).bigEndian

			defer { close(descriptor) }

			return withUnsafePointer(to: &address) { pointer in
				pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
					Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
				}
			}
		}

		let reservations = FileManager.default.temporaryDirectory.appending(path: "wired-integration-ports-\(getuid())")

		try FileManager.default.createDirectory(at: reservations, withIntermediateDirectories: true)

		while true {
			let port = 2 * Int.random(in: 16_000..<22_500)
			let reservation = open(reservations.appending(path: String(port)).path, O_CREAT | O_RDWR | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)

			guard reservation >= 0 else {
				guard errno == EWOULDBLOCK else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

				continue
			}

			if isFree(port), isFree(port + 1) { return port }

			close(reservation)
		}
	}

	/// The button that a key presses, without ending the dialog, also while somebody types in a field.
	func pressed(_ key: String, in alert: NSAlert, field: NSView? = nil) throws -> String? {
		let window = alert.window
		let spy = ButtonSpy()

		alert.layout()

		for button in alert.buttons {
			button.target = spy
			button.action = #selector(ButtonSpy.press)
		}

		// A field only passes the key on in a window that is open, which nobody sees here.
		if let field {
			window.alphaValue = 0
			window.ignoresMouseEvents = true
			window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
			window.orderBack(nil)
			XCTAssertTrue(window.makeFirstResponder(field))
		}

		defer { window.orderOut(nil) }

		window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
			windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
			keyCode: key == "\r" ? 36 : 53)))

		return spy.title
	}
}
