import AppKit
import Observation
import WiredServerModel

/// The server that the application runs, and what the pages show of it.
@MainActor @Observable
final class ServerModel {
	enum Page: CaseIterable {
		case overview, accounts, general, advanced, system, log
	}

	private(set) var page = Page.overview
	private(set) var isLoaded = false
	/// What is being waited for.
	private(set) var progress: String?

	let status = StatusModel()
	let config = ConfigModel()
	let accounts = AccountsModel()
	let log = LogModel()

	@ObservationIgnored let prompter: any Prompter
	@ObservationIgnored var language = AppLanguage()
	/// Ends the application, and answers it when it waits for that.
	@ObservationIgnored var quit: () -> Void = {}
	@ObservationIgnored var finishQuitting: () -> Void = {}
	@ObservationIgnored private let oldInstallationPath: String
	@ObservationIgnored private let applicationPath: String
	@ObservationIgnored private let otherCopies: OtherCopies
	@ObservationIgnored private var isQuitting = false
	@ObservationIgnored private var isRestarting = false

	init(prompter: any Prompter, oldInstallationPath: String = WCOldInstallationPath, applicationPath: String = Bundle.main.bundlePath,
		otherCopies: OtherCopies = OtherCopies()) {
		self.prompter = prompter
		self.oldInstallationPath = oldInstallationPath
		self.applicationPath = applicationPath
		self.otherCopies = otherCopies

		status.model = self
		config.model = self
		accounts.model = self
	}

	/// Creates the data folder at the first start, and reads it.
	func open() {
		guard !isLoaded, progress == nil else { return }

		if ServerReset.isUnfinished {
			run(String(localized: "Putting back the files of the server…"), task: ServerReset.undoUnfinished) { result in
				if result != nil {
					self.open()
				} else {
					self.quit()
				}
			}

			return
		}

		if WCInstaller.isInstalled() {
			load()

			return
		}

		let path = oldInstallationPath
		let imports = WCInstaller.hasInstallation(atPath: path) && prompter.confirms(.importInstallation(path: path))

		run(imports ? String(localized: "Copying the existing server…") : String(localized: "Creating the server folder…")) {
			if imports {
				try WCInstaller.importInstallation(atPath: path)
			} else {
				try WCInstaller.installDefaults()
			}
		} completion: { result in
			if result != nil {
				self.load()
			} else {
				self.quit()
			}
		}
	}

	private func load() {
		status.start()
		log.start()
		config.read()
		accounts.load()
		isLoaded = true
		checkLaunchAgent()
		_ = accounts.ensureAdministratorPassword()
	}

	private func checkLaunchAgent() {
		let agent = WCLaunchAgent.shared()!, oldApplication = agent.oldApplicationName()

		// Without that, the server of before is better left alone.
		guard attempt({ try agent.checkLocation(ofApplication: applicationPath) }), attempt({ try WCServer.shared().updateLaunchAgent() }) else { return }

		if let oldApplication {
			prompter.announceTakeover(from: oldApplication)
		}

		otherCopies.find(again: oldApplication != nil).forEach(prompter.report)

		if WCServer.shared().needsRestartAfterUpdate(), prompter.confirms(.restartAfterUpdate) {
			restart()
		}
	}

	/// Another program may have changed the files while the user was in it.
	func reload() {
		guard isLoaded, progress == nil else { return }

		config.reload()
		accounts.reload()
	}

	/// Leaving a page saves what was changed.
	func show(_ page: Page) {
		guard page != self.page else { return }

		self.page = page
		save()
	}

	/// Whether everything that was changed is saved.
	@discardableResult
	func save() -> Bool {
		guard isLoaded else { return true }

		// The configuration names a group, which may just have been renamed.
		accounts.applyName()

		if accounts.changesOtherFiles, !accounts.save() { return false }

		let isConfigSaved = config.save()

		return accounts.save() && isConfigSaved
	}

	/// Saves files that other programs may have changed, after asking about those. If they are one change, none is saved
	/// without the others.
	func save(_ files: [WCTextFile], isOneChange: Bool = false) -> Bool {
		func mayChange(_ file: WCTextFile) -> Bool {
			!file.isChangedByOthers() || prompter.confirms(.changedByOthers(file: URL(filePath: file.path()).lastPathComponent))
		}

		let files = isOneChange ? (files.allSatisfy(mayChange) ? files : []) : files.filter(mayChange)

		return attempt { try WCTextFile.saveFiles(files) }
	}

	/// Whether it worked; the user is told otherwise.
	@discardableResult
	func attempt(_ action: () throws -> Void) -> Bool {
		do {
			try action()

			return true
		} catch {
			prompter.show(error)

			return false
		}
	}

	/// Runs what takes a while, and shows the message meanwhile. The result is `nil` if it failed.
	private func run<Value: Sendable>(_ message: String, task: @escaping @Sendable () throws -> Value,
		completion: @escaping @MainActor (Value?) -> Void) {
		progress = message

		DispatchQueue.global(qos: .userInitiated).async {
			let result = Result { try autoreleasepool { try task() } }

			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					self.progress = nil

					var value: Value?

					self.attempt { value = try result.get() }
					completion(value)

					if self.isQuitting {
						self.finishQuitting()
					}
				}
			}
		}
	}

	private func runServer(_ message: String, task: @escaping @Sendable () throws -> Void) {
		run(message, task: task) { _ in
			self.status.update()
			// A restart may have been too quick to be seen, and the server may have created a certificate.
			self.config.updateCertificate()
		}
	}

	// MARK: - Quitting

	enum QuitReply {
		case now, later, cancel
	}

	func mayQuit() -> QuitReply {
		if save() {
			// The server must not be left half way through a restart.
			isQuitting = progress != nil

			return isQuitting ? .later : .now
		}

		return prompter.confirms(.quitWithoutSaving) ? .now : .cancel
	}

	// MARK: - The server

	var canStartOrStop: Bool { progress == nil && status.isAvailable }
	var canControl: Bool { canStartOrStop && status.isRunning }

	func startOrStop() {
		if WCServer.shared().isRunning() {
			runServer(String(localized: "Stopping the server…")) { try WCServer.shared().stop() }
		} else if save(), accounts.ensureAdministratorPassword() {
			runServer(String(localized: "Starting the server…")) { try WCServer.shared().start() }
		}
	}

	func restart() {
		// Saving changes need not ask for the restart that follows anyway.
		isRestarting = true

		let isSaved = save()

		isRestarting = false

		if isSaved {
			runServer(String(localized: "Restarting the server…")) { try WCServer.shared().restart() }
		}
	}

	func restartAfterChange() {
		if !isRestarting, prompter.confirms(.restartAfterChange) {
			restart()
		}
	}

	func reloadConfiguration() {
		attempt { try WCServer.shared().reload() }
	}

	func registerWithTrackers() {
		attempt { try WCServer.shared().registerWithTrackers() }
	}

	func indexFiles() {
		attempt { try WCServer.shared().indexFiles() }
	}

	/// A running server has to read the files that were saved.
	func didSaveFiles() {
		if WCServer.shared().isRunning() {
			reloadConfiguration()
		}
	}

	// MARK: - Reset

	/// Also works if nobody can log in any more, or if the application can't read the accounts or the settings. A running
	/// server is stopped meanwhile.
	func reset(_ kind: ServerReset.Kind) {
		var reset: ServerReset?
		var password: String?

		guard isLoaded, progress == nil, attempt({ reset = try ServerReset(kind) }), let reset,
			prompter.confirms(.reset(kind, reset.contents)) else { return }

		if kind != .settings {
			password = prompter.newPassword(forAdministrator: ServerReset.administrator)

			guard password != nil else { return }
		}

		run(String(localized: "Resetting the server…")) { [password] in
			let wasRunning = WCServer.shared().isRunning()
			let replaced: [URL]

			do {
				try ServerReset.stopServer()
				// The server may have changed its files since the question.
				replaced = try ServerReset(kind).perform(password: password)
			} catch {
				// Not with files of which only some could be put back.
				if wasRunning, !ServerReset.isUnfinished {
					try? WCServer.shared().start()
				}

				throw error
			}

			// The reset counts even if the server doesn't start.
			return (replaced, wasRunning ? Result { try WCServer.shared().start() } : .success(()))
		} completion: { result in
			self.status.update()

			guard let (replaced, start) = result else {
				// The next start tries it again.
				if ServerReset.isUnfinished {
					self.quit()
				}

				return
			}

			// Changes of the settings that are not saved yet stay if only the accounts are new.
			if kind != .accounts {
				self.config.read()
			}

			self.accounts.load()
			self.attempt { try start.get() }
			self.prompter.announceReset(replaced: replaced)
		}
	}

	// MARK: - Folders

	func showDataFolder() {
		NSWorkspace.shared.open(URL(filePath: WCDataPath()))
	}

	func showFilesFolder() {
		if let path = config.filesPath {
			NSWorkspace.shared.open(URL(filePath: path))
		}
	}
}
