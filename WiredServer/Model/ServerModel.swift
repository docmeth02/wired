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
	/// How far it is, and whether it can be cancelled, if it can take long.
	private(set) var operation: Progress?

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
	@ObservationIgnored private(set) var isQuitting = false
	@ObservationIgnored private var isRestarting = false
	/// One that was opened in the Finder, until it can be restored.
	@ObservationIgnored var waitingBackup: URL?
	/// The one that is being checked or restored.
	@ObservationIgnored var restoredBackup: URL?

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

		if FileExchange.isUnfinished {
			let message = FileExchange.isReplaced ? String(localized: "Starting the server…") : String(localized: "Putting back the files of the server…")

			run(message, task: { Result { try FileExchange.recover() } }) { result in
				switch result {
				case .success(let outcome)?:
					self.open()

					if let outcome {
						outcome.errors.forEach(self.prompter.show)

						if outcome.replaced.isEmpty {
							self.prompter.announceRecovery(unused: outcome.unused, isRunning: outcome.isRunning, isRestore: outcome.isRestore)
						} else {
							self.announce(outcome)
						}
					}
				case .failure(let error)?:
					self.prompter.triesAgain(after: error) ? self.open() : self.quit()
				case nil:
					break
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

		if waitingBackup != nil {
			Task { await restoreWaitingBackup() }
		}
	}

	private func checkLaunchAgent() {
		let agent = WCLaunchAgent.shared()!, oldApplication = agent.oldApplicationName()

		// Without that, the server of before is better left alone.
		guard attempt({ try agent.checkLocation(ofApplication: applicationPath) }), attempt({ try WCServer.shared().updateLaunchAgent() }) else { return }

		if let oldApplication {
			prompter.announceTakeover(from: oldApplication)
		}

		otherCopies.find(again: oldApplication != nil).forEach(prompter.report)

		if WCServer.shared().needsRestartAfterUpdate(), prompter.confirms(.restartAfterUpdate(storesChat: config.beginsToStoreChat)) {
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
		} catch is CancellationError {
			return false
		} catch {
			prompter.show(error)

			return false
		}
	}

	/// Runs what takes a while, and shows the message meanwhile. The result is `nil` if it failed.
	func run<Value: Sendable>(_ message: String, operation: Progress? = nil, task: @escaping @Sendable () throws -> Value,
		completion: @escaping @MainActor (Value?) -> Void) {
		progress = message
		self.operation = operation

		DispatchQueue.global(qos: .userInitiated).async {
			let result = Result { try autoreleasepool { try task() } }

			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					self.progress = nil
					self.operation = nil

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
		if let operation {
			// Everything was saved before it began.
			operation.cancel()
			isQuitting = true

			return .later
		}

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
			ServerReset.perform(kind, password: password)
		} completion: { outcome in
			// Changes of the settings that are not saved yet stay if only the accounts are new.
			self.finish(outcome, hasNewSettings: kind != .accounts)
		}
	}

	/// Shows the files that are there after a reset or a restore.
	func finish(_ outcome: FileExchange.Outcome?, hasNewSettings: Bool = true) {
		guard let outcome else { return }

		status.update()
		outcome.errors.forEach { error in attempt { throw error } }

		if outcome.isStuck {
			// The next start tries it again.
			quit()
		}

		guard !outcome.replaced.isEmpty else { return }

		if hasNewSettings {
			config.read()
		}

		accounts.load()
		announce(outcome)
	}

	private func announce(_ outcome: FileExchange.Outcome) {
		if outcome.isRestore {
			prompter.announceRestore(replaced: outcome.replaced, filesPath: config.filesPath ?? "")
		} else {
			prompter.announceReset(replaced: outcome.replaced)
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
