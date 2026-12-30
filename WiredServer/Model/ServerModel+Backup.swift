import Foundation
import WiredServerModel

/// Both also work if the application can't read the accounts or the settings.
extension ServerModel {
	/// The server goes on running.
	func backUp() async {
		guard isLoaded, progress == nil, save() else { return }

		// Saving may have restarted the server.
		await finishProgress()

		var name = ""

		guard attempt({ name = try ServerFiles().config.string(forKey: "name") }),
			let place = await prompter.placeForBackup(named: ServerBackup.name(ofServer: name), sizeOfFiles: ServerBackup.sizeOfFiles) else { return }

		await finishProgress()

		let progress = Progress(), backup = ServerBackup(url: place.url, includesFiles: place.includesFiles, progress: progress)

		run(String(localized: "Backing up the server…"), operation: progress, task: backup.write) { outcome in
			if let outcome {
				self.prompter.announceBackup(outcome)
			}
		}
	}

	/// Also what was started from the menu while a panel was open.
	private func finishProgress() async {
		while progress != nil {
			try? await Task.sleep(for: .milliseconds(50))
		}
	}

	/// Checks the backup before the question, and stops a running server only for a moment.
	func restore() async {
		guard isLoaded, progress == nil, save() else { return }

		await finishProgress()

		guard let url = await prompter.backupToRestore() else { return }

		await finishProgress()

		let progress = Progress()

		run(String(localized: "Checking the backup…"), operation: progress) {
			try ServerRestore(url, progress: progress)
		} completion: { restore in
			guard let restore, !self.isQuitting, self.prompter.confirms(.restore(restore.contents)) else { return }

			let progress = Progress(), wasRunning = WCServer.shared().isRunning()

			self.run(String(localized: "Restoring the server…"), operation: progress) {
				restore.perform(progress: progress)
			} completion: { outcome in
				self.finish(outcome)

				guard outcome?.replaced.isEmpty == false, !self.isQuitting, WCServer.shared().administratorNameWithoutPassword() != nil else { return }

				// Without a password, it could not start.
				if self.accounts.ensureAdministratorPassword(), wasRunning {
					self.startOrStop()
				}
			}
		}
	}
}
