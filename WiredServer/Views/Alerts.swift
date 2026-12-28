import AppKit

/// Asks with the alerts of the system.
@MainActor
final class AlertPrompter: Prompter {
	func confirms(_ question: Question) -> Bool {
		let response = Self.alert(for: question).runModal()

		// Quitting is the second button, so that the Return key does not lose what is not saved.
		return response == (question == .quitWithoutSaving ? .alertSecondButtonReturn : .alertFirstButtonReturn)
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
		let dialog = PasswordDialog(name: name)

		while dialog.alert.runModal() == .alertFirstButtonReturn {
			if let password = dialog.password() {
				return password
			}
		}

		return nil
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
		case .restartAfterUpdate:
			alert.messageText = String(localized: "Do you want to restart the server?")
			alert.informativeText = String(localized: "It still runs from the previous version of the application. A restart disconnects all users.")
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
		}

		buttons.forEach { alert.addButton(withTitle: $0) }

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

/// Asks twice for the password of an administrator that has none.
@MainActor
struct PasswordDialog {
	let alert = NSAlert()
	let first = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 240, height: 24))
	let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))

	init(name: String) {
		first.placeholderString = String(localized: "Password")
		first.setAccessibilityLabel(String(localized: "Password"))
		second.placeholderString = String(localized: "Repeat password")
		second.setAccessibilityLabel(String(localized: "Repeat password"))
		first.nextKeyView = second

		let view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56))

		view.addSubview(first)
		view.addSubview(second)
		alert.messageText = String(localized: "Choose an administrator password")
		alert.informativeText = String(localized: "The account “\(name)” can administer the server and has no password. The server does not start until you set one.")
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
