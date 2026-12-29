import AppKit
import Observation

// Shared with Wired Classic Server, so it must not use the model.

/// The language of the application. It is saved like System Settings does it for a single application, so both show the same.
@MainActor
@Observable
final class AppLanguage {
	private nonisolated static var key: CFString { "AppleLanguages" as CFString }

	/// The languages that the application is translated into, with that of its sources first.
	let languages: [String]
	/// The one that was chosen for this application, or `nil` for that of the system.
	private(set) var selection: String?
	private var systemLanguages: [String] = []

	/// The preferences to change. Without them, as in a test, nothing is saved.
	private let applicationID: CFString?
	private let running: String?
	private let readSystemLanguages: () -> [String]

	init(applicationID: String? = Bundle.main.bundleIdentifier, running: String? = Bundle.main.preferredLocalizations.first,
		systemLanguages: @escaping () -> [String] = AppLanguage.systemLanguages) {
		let source = Bundle.main.developmentLocalization ?? "en"
		let translations = Bundle.main.localizations.filter { $0 != "Base" && $0 != source }

		languages = [source] + translations.sorted { Self.name(of: $0) < Self.name(of: $1) }
		self.applicationID = applicationID.map { $0 as CFString }
		self.running = running
		readSystemLanguages = systemLanguages
		reload()
	}

	/// The languages in System Settings, without those of a single application or an argument.
	nonisolated static func systemLanguages() -> [String] {
		CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
	}

	/// What a language calls itself.
	static func name(of language: String) -> String {
		let locale = Locale(identifier: language)

		return locale.localizedString(forIdentifier: language)?.capitalized(with: locale) ?? language
	}

	/// Whether the application would use another language if it started now.
	var needsRestart: Bool {
		running != nil && language(for: selection.map { [$0] } ?? systemLanguages) != running
	}

	/// Reads what was chosen meanwhile in System Settings.
	func reload() {
		systemLanguages = readSystemLanguages()

		guard let applicationID else { return }

		CFPreferencesSynchronize(applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

		let chosen = CFPreferencesCopyValue(Self.key, applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]

		selection = chosen.flatMap { $0.isEmpty ? nil : language(for: $0) }
	}

	func select(_ language: String?) {
		guard language != selection else { return }

		selection = language

		guard let applicationID else { return }

		CFPreferencesSetValue(Self.key, language.map { [$0] as CFArray }, applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
		CFPreferencesSynchronize(applicationID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
	}

	/// The translation that is used for somebody who prefers these languages.
	private func language(for preferences: [String]) -> String? {
		Bundle.preferredLocalizations(from: languages, forPreferences: preferences).first
	}
}

/// Quits the application, which can ask the user first, and opens it again.
@MainActor
enum AppRestart {
	static func begin() {
		let observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
			// The system can still take the application for running when it has just ended, and only -n doesn't mind.
			try? run(["/usr/bin/open", "-n", Bundle.main.bundlePath], afterProcess: ProcessInfo.processInfo.processIdentifier)
		}

		NSApplication.shared.terminate(nil)

		// This only goes on if the user has cancelled it.
		NotificationCenter.default.removeObserver(observer)
	}

	/// Runs a command as soon as a process has ended.
	@discardableResult
	nonisolated static func run(_ command: [String], afterProcess id: Int32) throws -> Process {
		let process = Process()

		process.executableURL = URL(filePath: "/bin/sh")
		process.arguments = ["-c", "while kill -0 \"$0\" 2> /dev/null; do sleep 0.1; done; exec \"$@\"", String(id)] + command
		try process.run()

		return process
	}
}
