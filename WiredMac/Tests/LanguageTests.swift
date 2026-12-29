import AppKit
import XCTest

@testable import WiredMacKit

/// The setting for the language, which Wired Classic Server has as well.
@MainActor
final class LanguageTests: XCTestCase {
	private let applicationID = "com.zanka.WiredMac.test.\(UUID().uuidString)"

	override func tearDown() async throws {
		UserDefaults.standard.removePersistentDomain(forName: applicationID)
	}

	private var saved: [String]? {
		UserDefaults.standard.persistentDomain(forName: applicationID)?["AppleLanguages"] as? [String]
	}

	private func language(running: String = "en", system: [String] = ["en-DE"]) -> AppLanguage {
		AppLanguage(applicationID: applicationID, running: running) { system }
	}

	func testNames() {
		let languages = language().languages

		XCTAssertEqual(languages, ["en", "de", "fr", "it", "ja"])
		XCTAssertEqual(languages.map(AppLanguage.name), ["English", "Deutsch", "Français", "Italiano", "日本語"])
	}

	func testSelection() {
		let language = language()

		XCTAssertNil(language.selection)
		XCTAssertFalse(language.needsRestart)

		language.select("de")
		XCTAssertEqual(saved, ["de"])
		XCTAssertTrue(language.needsRestart)
		XCTAssertEqual(self.language().selection, "de", "after the next start")
		XCTAssertFalse(self.language(running: "de").needsRestart)

		language.select(nil)
		XCTAssertNil(saved)
		XCTAssertFalse(language.needsRestart)
		XCTAssertNil(self.language().selection)
	}

	/// The language of the system can be one that the application doesn't have.
	func testLanguageOfTheSystem() {
		XCTAssertFalse(language(running: "fr", system: ["fr-CA", "en-CA"]).needsRestart)
		XCTAssertFalse(language(running: "it", system: ["es-ES", "it-IT"]).needsRestart)
		XCTAssertFalse(language(running: "en", system: ["es-ES"]).needsRestart)
		XCTAssertTrue(language(running: "en", system: ["ja-JP"]).needsRestart)
	}

	/// System Settings saves all languages, with the chosen one first.
	func testChoiceInSystemSettings() {
		let language = language()

		UserDefaults.standard.setPersistentDomain(["AppleLanguages": ["fr-DE", "en-DE", "de-DE"]], forName: applicationID)
		language.reload()
		XCTAssertEqual(language.selection, "fr")
		XCTAssertTrue(language.needsRestart)

		// The list stays as it is until something else is chosen.
		language.select("fr")
		XCTAssertEqual(saved, ["fr-DE", "en-DE", "de-DE"])
		language.select("ja")
		XCTAssertEqual(saved, ["ja"])
	}

	/// The language given to the tests is no choice of the user, and nothing is saved for a program without an identifier.
	func testLanguageOfAnArgument() {
		XCTAssertNotNil(UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["AppleLanguages"])
		XCTAssertNil(Bundle.main.bundleIdentifier)
		XCTAssertNil(language().selection)
		XCTAssertEqual(AppLanguage.systemLanguages(), UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String] ?? [])
	}

	/// The application is only opened again when it has ended.
	func testCommandAfterProcess() async throws {
		let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
		let file = folder.appending(path: "with a space")
		let process = Process()

		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }

		process.executableURL = URL(filePath: "/bin/sleep")
		process.arguments = ["60"]
		try process.run()

		let command = try AppRestart.run(["/usr/bin/touch", file.path], afterProcess: process.processIdentifier)

		try await Task.sleep(for: .milliseconds(500))
		XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
		process.terminate()

		await Task.detached { command.waitUntilExit() }.value
		XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
	}
}
