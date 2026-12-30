import AppKit

/// Asks with the alerts of the system.
@MainActor
final class AlertPrompter: Prompter {
	func confirms(_ question: Question) -> Bool {
		let response = Self.alert(for: question).runModal()

		return response == (Self.isCancelDefault(for: question) ? .alertSecondButtonReturn : .alertFirstButtonReturn)
	}

	/// Whether the Return key keeps things as they are, because too much would be lost.
	private static func isCancelDefault(for question: Question) -> Bool {
		switch question {
		case .quitWithoutSaving, .reset, .restore: true
		default: false
		}
	}

	func refuse(name: String) {
		Self.refusal(of: name).runModal()
	}

	func announceTakeover(from application: String) {
		Self.takeover(from: application).runModal()
	}

	func report(_ copy: OtherCopy) {
		if copy.ask(because: Self.reasonAgainstCopy) {
			NSWorkspace.shared.activateFileViewerSelecting([copy.url])
		}
	}

	func password(forAdministrator name: String) -> String? {
		password(from: PasswordDialog(name: name))
	}

	private func password(from dialog: PasswordDialog) -> String? {
		while dialog.alert.runModal() == .alertFirstButtonReturn {
			if let password = dialog.password() {
				return password
			}
		}

		return nil
	}

	func newPassword(forAdministrator name: String) -> String? {
		password(from: PasswordDialog(nameForReset: name))
	}

	func announceReset(replaced urls: [URL]) {
		if Self.resetNotice(replaced: urls).runModal() == .alertSecondButtonReturn {
			NSWorkspace.shared.activateFileViewerSelecting(urls)
		}
	}

	func triesAgain(after error: any Error) -> Bool {
		Self.recoveryFailure(error).runModal() == .alertFirstButtonReturn
	}

	func announceRestore(replaced urls: [URL], filesPath: String) {
		if Self.restoreNotice(replaced: urls, filesPath: filesPath).runModal() == .alertSecondButtonReturn {
			NSWorkspace.shared.activateFileViewerSelecting(urls)
		}
	}

	func placeForBackup(named name: String, sizeOfFiles: @escaping @Sendable () throws -> UInt64) async -> BackupPlace? {
		await BackupPanels.placeForBackup(named: name, sizeOfFiles: sizeOfFiles)
	}

	func backupToRestore() async -> URL? {
		await BackupPanels.backupToRestore()
	}

	func announceBackup(_ outcome: ServerBackup.Outcome) {
		if Self.backupNotice(outcome).runModal() == .alertSecondButtonReturn {
			NSWorkspace.shared.activateFileViewerSelecting([outcome.url])
		}
	}

	func announceRecovery(unused urls: [URL], isRunning: Bool, isRestore: Bool) {
		if Self.recoveryNotice(unused: urls, isRunning: isRunning, isRestore: isRestore).runModal() == .alertSecondButtonReturn {
			NSWorkspace.shared.activateFileViewerSelecting(urls)
		}
	}

	func show(_ error: any Error) {
		NSApplication.shared.presentError(error)
	}

	static func alert(for question: Question) -> NSAlert {
		let alert = NSAlert()
		let buttons: [String]

		switch question {
		case .importInstallation(let path):
			alert.messageText = String(localized: "Do you want to import your existing Wired Classic server?")
			alert.informativeText = String(localized: "The settings, accounts, news and files in \(path) are copied. The original is not changed.")
			buttons = [String(localized: "Import"), String(localized: "Start New")]
		case .restartAfterUpdate(let storesChat):
			alert.messageText = String(localized: "Do you want to restart the server?")
			alert.informativeText = String(localized: "It still runs from the previous version of the application. A restart disconnects all users.")

			if storesChat {
				alert.informativeText += "\n\n" + String(localized: "The new version stores the public chat for some days, also what people with old clients say. Please tell them, or switch it off under Advanced.")
			}

			buttons = [String(localized: "Restart"), String(localized: "Later")]
		case .restartAfterChange:
			alert.messageText = String(localized: "Do you want to restart the server?")
			alert.informativeText = String(localized: "Some of your changes take effect only after a restart, which disconnects all users.")
			buttons = [String(localized: "Restart"), String(localized: "Later")]
		case .quitWithoutSaving:
			alert.messageText = String(localized: "Do you want to quit without saving?")
			alert.informativeText = String(localized: "Your last changes would be lost.")
			buttons = [String(localized: "Cancel"), String(localized: "Quit")]
		case .changedByOthers(let file):
			alert.messageText = String(localized: "“\(file)” was changed by another program")
			alert.informativeText = String(localized: "Your changes can be added to the current file. Where both changed the same setting, yours is used.")
			buttons = [String(localized: "Add My Changes"), String(localized: "Discard My Changes")]
		case .replaceCertificate:
			alert.messageText = String(localized: "Do you want to replace the certificate?")
			alert.informativeText = String(localized: "The server creates a new one with another fingerprint when it starts. Users who know the old one will be warned. A running server is restarted.")
			buttons = [String(localized: "Replace"), String(localized: "Cancel")]
		case .deleteAccount(let name):
			alert.messageText = String(localized: "Are you sure you want to delete “\(name)”?")
			alert.informativeText = String(localized: "This cannot be undone.")
			buttons = [String(localized: "Delete"), String(localized: "Cancel")]
		case .reset(let kind, let contents):
			alert.alertStyle = .critical
			alert.messageText = kind.question
			alert.informativeText = [kind.list(of: contents), kind.explanation(for: contents), String(localized: "Nothing is deleted: what is replaced goes to a folder with the date. The shared files are not touched. A running server is restarted, which disconnects all users.")]
				.joined(separator: "\n\n")
			buttons = [String(localized: "Cancel"), kind == .settings ? String(localized: "Restore") : String(localized: "Reset")]
		case .restore(let contents):
			alert.alertStyle = .critical
			alert.messageText = String(localized: "Do you want to restore “\(contents.name)” from this backup?")
			alert.informativeText = [contents.list, contents.effects, String(localized: "All of this replaces what the server has now. Nothing is deleted: what is replaced goes to a folder with the date. Shared files that are there already stay. A running server is restarted, which disconnects all users.")]
				.joined(separator: "\n\n")
			buttons = [String(localized: "Cancel"), String(localized: "Restore Server")]
		}

		buttons.forEach { alert.addButton(withTitle: $0) }

		if isCancelDefault(for: question) {
			// A button has only one key: the system gives it Escape in English, and Return in other languages.
			alert.buttons[0].keyEquivalent = "\r"
			alert.window.contentView?.addSubview(EscapeKeyView(button: alert.buttons[0]))
		}

		switch question {
		case .reset, .restore: alert.buttons[1].hasDestructiveAction = true
		default: break
		}

		if buttons.last == String(localized: "Cancel") {
			alert.buttons.last?.keyEquivalent = "\u{1B}"
		}

		return alert
	}

	static func refusal(of name: String) -> NSAlert {
		let alert = NSAlert()

		alert.messageText = String(localized: "The name “\(name)” cannot be used")
		alert.informativeText = String(localized: "There is already an account with this name.")

		return alert
	}

	static func resetNotice(replaced urls: [URL]) -> NSAlert {
		notice(String(localized: "The reset is finished"), String(localized: "What was replaced is here:\n\(paths(of: urls))"), of: urls)
	}

	static func restoreNotice(replaced urls: [URL], filesPath: String) -> NSAlert {
		notice(String(localized: "The server is restored"), [
			String(localized: "All users log in with the password that they had at the time of the backup."),
			String(localized: "Shared folder: \((filesPath as NSString).abbreviatingWithTildeInPath)"),
			String(localized: "What was replaced is here:\n\(paths(of: urls))"),
		].joined(separator: "\n\n"), of: urls)
	}

	static func backupNotice(_ outcome: ServerBackup.Outcome) -> NSAlert {
		let leftOut = String(localized: "Shared files that are not in it, because they are links or aliases, can’t be read or have names that begin with “._”: \(outcome.leftOut.formatted())")

		return notice(String(localized: "The backup is finished"), ([paths(of: [outcome.url])] + (outcome.leftOut > 0 ? [leftOut] : [])
			+ [String(localized: "Keep it in a safe place: it has the password hashes of all accounts and the private key of the server.")])
			.joined(separator: "\n\n"), of: [outcome.url])
	}

	static func recoveryFailure(_ error: any Error) -> NSAlert {
		let alert = NSAlert(error: error)

		alert.addButton(withTitle: String(localized: "Try Again"))
		alert.addButton(withTitle: String(localized: "Quit"))

		return alert
	}

	static func recoveryNotice(unused urls: [URL], isRunning: Bool, isRestore: Bool = false) -> NSAlert {
		let explanation = String(localized: "The application or the Mac stopped before it was finished. The files were put back, and everything is as it was before.")
		let unused = String(localized: "What the server wrote meanwhile is not used, but still here:\n\(paths(of: urls))")

		let state = isRunning ? String(localized: "The server is running.") : String(localized: "The server is not running.")

		return notice(isRestore ? String(localized: "Restoring the server was interrupted") : String(localized: "A reset of the server was interrupted"),
			([explanation + " " + state] + (urls.isEmpty ? [] : [unused])).joined(separator: "\n\n"), of: urls)
	}

	private static func paths(of urls: [URL]) -> String {
		urls.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
	}

	private static func notice(_ message: String, _ explanation: String, of urls: [URL]) -> NSAlert {
		let alert = NSAlert()

		alert.messageText = message
		alert.informativeText = explanation
		alert.addButton(withTitle: String(localized: "OK"))

		if !urls.isEmpty {
			alert.addButton(withTitle: String(localized: "Show in Finder"))
		}

		return alert
	}

	static var reasonAgainstCopy: String {
		String(localized: "Wired Classic Server has replaced it. When opened, it would take the server back and run it with its old version, so move it to the Trash.")
	}

	static func takeover(from application: String) -> NSAlert {
		let alert = NSAlert()

		alert.messageText = String(localized: "Wired Classic Server has taken over the server of “\(application)”")
		alert.informativeText = String(localized: "It starts the server when you log in from now on. The settings, accounts and files stay the same.")

		return alert
	}
}

/// Lets the Escape key press a button that already has another key. There is nothing to see.
private final class EscapeKeyView: NSView {
	private weak var button: NSButton?

	init(button: NSButton) {
		self.button = button
		super.init(frame: .zero)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("not in a nib")
	}

	override func performKeyEquivalent(with event: NSEvent) -> Bool {
		guard event.charactersIgnoringModifiers == "\u{1B}", let button else { return super.performKeyEquivalent(with: event) }

		button.performClick(nil)

		return true
	}
}

private extension ServerReset.Kind {
	var question: String {
		switch self {
		case .settings: String(localized: "Do you want to restore the default settings?")
		case .accounts: String(localized: "Do you want to reset the accounts and permissions?")
		case .server: String(localized: "Do you want to reset the whole server?")
		}
	}

	/// What is different afterwards, and what somebody could expect to be gone.
	func explanation(for contents: ServerReset.Contents) -> String {
		let guest: String? = switch contents.guest {
		case .none: nil
		case .open: String(localized: "“guest” can log in without a password and download files.")
		case .closed: String(localized: "“guest” had a password and is not created again.")
		}
		let password = String(localized: "You choose a new password for “admin” in the next step.")

		let sentences: [String?] = switch self {
		case .settings:
			[String(localized: "The port, the address, the folders and the certificate stay as they are, and so does how long the server keeps chat, pictures and events. Accounts, chat and boards are not changed.")]
		case .accounts:
			[contents.guest == .open ? String(localized: "Only “admin”, “guest” and the groups of a new server are left.")
				: String(localized: "Only “admin” and the groups of a new server are left."), guest, password,
				String(localized: "The settings, the chat, the pictures and the bans stay, and so do the boards with what was set there for these accounts and groups, the invitation codes of “admin” and the applications for accounts.")]
		case .server:
			[String(localized: "Everything is as on a new server afterwards, except for the port, the address, the folders and the certificate."), guest, password,
				contents.attachments.map { String(localized: "The pictures in the folder “\($0)” among the shared files stay there.") }]
		}

		return sentences.compactMap { $0 }.joined(separator: " ")
	}

	/// What is moved away, in numbers.
	func list(of contents: ServerReset.Contents) -> String {
		func number(_ count: Int?) -> String { count.map { $0.formatted() } ?? String(localized: "can’t be counted") }

		let settings = [String(localized: "Settings that change: \(number(contents.settings))")]
		let accounts = [String(localized: "Accounts: \(number(contents.accounts))"), String(localized: "Groups: \(number(contents.groups))")]

		switch self {
		case .settings: return settings.joined(separator: "\n")
		case .accounts: return accounts.joined(separator: "\n")
		case .server:
			return (accounts + [
				String(localized: "Boards, also that of the news: \(number(contents.boards))"),
				String(localized: "Topics and replies: \(number(contents.posts))"),
				String(localized: "Lines of the stored chat: \(number(contents.lines))"),
				String(localized: "Pictures: \(number(contents.pictures))"),
				String(localized: "Bans: \(number(contents.bans))"),
			] + settings).joined(separator: "\n")
		}
	}
}

private extension ServerRestore.Contents {
	/// What is in the backup. A server from before 2.1 had no boards.
	var list: String {
		func number(_ count: Int?) -> String { count.map { $0.formatted() } ?? String(localized: "can’t be counted") }

		return ([
			String(localized: "Made on \(date.formatted(date: .long, time: .shortened)) with version \(version)"),
			"",
			String(localized: "Accounts: \(number(counts.accounts))"),
			String(localized: "Groups: \(number(counts.groups))"),
			counts.boards.map { String(localized: "Boards, also that of the news: \(number($0))") },
			counts.posts.map { String(localized: "Topics and replies: \(number($0))") },
			counts.pictures.map { String(localized: "Pictures: \(number($0))") },
			String(localized: "Bans: \(number(counts.bans))"),
			includesFiles ? String(localized: "Shared files: are in the backup") : String(localized: "Shared files: are not in the backup"),
			String(localized: "Shared folder afterwards: \((filesPath as NSString).abbreviatingWithTildeInPath)"),
		] as [String?]).compactMap { $0 }.joined(separator: "\n")
	}

	/// Who can reach what afterwards. The addresses are from the backup, and must not push everything else out of sight.
	var effects: String {
		let trackers = newTrackers.prefix(3).map { $0.count > 60 ? $0.prefix(60) + "…" : $0 } + (newTrackers.count > 3 ? ["…"] : [])

		return ([
			String(localized: "The accounts of the backup can then use the shared folder, each with its rights."),
			trackers.isEmpty ? nil : String(localized: "Unlike now, the server will announce itself to trackers: \(trackers.joined(separator: ", "))"),
			isNewInLocalNetwork ? String(localized: "Unlike now, the server will announce itself in the local network.") : nil,
		] as [String?]).compactMap { $0 }.joined(separator: "\n")
	}
}

/// Asks twice for the password of an administrator that has none.
@MainActor
struct PasswordDialog {
	let alert = NSAlert()
	let first = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 240, height: 24))
	let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))

	init(name: String) {
		self.init(explanation: String(localized: "The account “\(name)” can administer the server and has no password. The server does not start until you set one."))
	}

	init(nameForReset name: String) {
		self.init(explanation: String(localized: "The account “\(name)” gets this password. The reset begins when you set it."))
	}

	private init(explanation: String) {
		first.placeholderString = String(localized: "Password")
		first.setAccessibilityLabel(String(localized: "Password"))
		second.placeholderString = String(localized: "Repeat password")
		second.setAccessibilityLabel(String(localized: "Repeat password"))
		first.nextKeyView = second

		let view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56))

		view.addSubview(first)
		view.addSubview(second)
		alert.messageText = String(localized: "Choose an administrator password")
		alert.informativeText = explanation
		alert.addButton(withTitle: String(localized: "Set Password"))
		alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1B}"
		alert.accessoryView = view
		alert.window.initialFirstResponder = first
	}

	/// The password that was typed, or `nil` after saying what is wrong with it.
	func password() -> String? {
		if first.stringValue.isEmpty {
			alert.informativeText = String(localized: "The password must not be empty.")
		} else if first.stringValue != second.stringValue {
			alert.informativeText = String(localized: "The two passwords are not the same.")
		} else {
			return first.stringValue
		}

		return nil
	}
}
