import SwiftUI
import WiredServerModel
import XCTest

@testable import WiredServerKit

/// Draws the window without showing it. If WIRED_SERVER_IMAGES names a folder, the images are saved there.
final class ImageTests: ServerAppTestCase {
	/// What VoiceOver was told in the test.
	private var labels: Set<String> = []
	private let images = ProcessInfo.processInfo.environment["WIRED_SERVER_IMAGES"].map { URL(filePath: $0) }

	override func setUp() async throws {
		try await super.setUp()
		showAllToAccessibility()
	}

	/// The other tests only check texts in English, so this one checks that the language is used at all.
	func testLanguage() async throws {
		let language = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_TEST_LANGUAGE"], "run this with ctest")
		// The heading in the sidebar.
		let texts = ["en": "Settings", "de": "Einstellungen", "fr": "Réglages", "it": "Impostazioni", "ja": "設定"]
		let model = try await openModel()

		XCTAssertEqual(Bundle.main.preferredLocalizations.first, language)
		XCTAssertEqual(Locale.current.language.languageCode?.identifier, language)
		try await draw(PageList(model: model), name: "sidebar", size: NSSize(width: 220, height: 400))
		XCTAssertTrue(labels.contains(try XCTUnwrap(texts[language])), "\(labels)")
	}

	private func draw(_ view: some View, name: String, size: NSSize, showing texts: [String] = [], line: UInt = #line) async throws {
		labels.formUnion(try await drawImages(of: view, name: name, size: size, into: images, showing: texts, line: line))
	}

	/// The window in its default and its smallest size; the texts are those that have to be readable in the former.
	private func draw(_ model: ServerModel, name: String, showing texts: String..., line: UInt = #line) async throws {
		try await draw(MainView(model: model), name: name, size: NSSize(width: 900, height: 700), showing: texts, line: line)
		try await draw(MainView(model: model), name: "\(name)-small", size: NSSize(width: 720, height: 480), line: line)
	}

	/// Every page of a new server, which is not running.
	func testNewServer() async throws {
		let model = try await openModel()

		try await draw(model, name: "overview-new", showing: "administrator password", "Start")
		try await draw(PageList(model: model), name: "sidebar", size: NSSize(width: 220, height: 400))
		model.show(.accounts)
		try await draw(model, name: "accounts-admin", showing: "admin", "Privileges", "Basic", "Select All")
		model.accounts.select(nil)
		try await draw(model, name: "accounts-none", showing: "No Account Selected")
		model.show(.general)
		try await draw(model, name: "general-new", showing: "Application Language", "Name", "Port")
		model.language.select(Bundle.main.preferredLocalizations.first == "en" ? "ja" : "en")
		try await draw(model, name: "general-language", showing: "The language changes when", "Restart Application")
		model.show(.advanced)
		try await draw(model, name: "advanced-new", showing: "Bandwidth")
		model.show(.system)
		try await draw(model, name: "system", showing: "Data folder")
		try await draw(Form { ResetSection(model: model) }.formStyle(.grouped), name: "system-reset", size: NSSize(width: 620, height: 400),
			showing: ["Restore Default Settings", "Reset Accounts and Permissions", "Reset Server", "The shared files are never touched"])
		try await draw(Form { BackupSection(model: model) }.formStyle(.grouped), name: "system-backup", size: NSSize(width: 620, height: 300),
			showing: ["Back Up Server", "Restore from Backup", "the private key of the server"])
		try await draw(BackupOptionsView(options: BackupOptions()), name: "backup-options-counting", size: NSSize(width: 400, height: 70), showing: ["Include the shared files"])
		try await draw(BackupOptionsView(options: BackupOptions(size: .bytes(12_345_678_901))), name: "backup-options", size: NSSize(width: 400, height: 70),
			showing: ["Their size"])
		model.show(.log)
		try await draw(model, name: "log-empty")
	}

	/// Every page of a server that is in use.
	func testRunningServer() async throws {
		let model = try await openModel()
		let accounts = model.accounts
		let config = model.config

		try await start(model)
		accounts.add()
		accounts.draft.name = "members"
		accounts.selectType(isGroup: true)
		accounts.draft.privileges = [.getUserInfo, .download]
		accounts.add()
		accounts.draft.name = "Mira"
		accounts.selectGroup("members")
		config.name = "Harbor Lights"
		config.serverDescription = "Field recordings, zines and quiet conversation"
		config.registersWithTrackers = true
		config.url = "wired://harbor.example.com/"
		config.trackers = [ConfigModel.Tracker(url: "wiredtracker://tracker.example.com/Music")]
		config.limitsNews = true
		config.newsLimit = "100"
		config.allowsLegacyTLS = true
		config.showsAddresses = true
		config.newAccountsGroup = "members"
		config.setBanner(NSImage(size: NSSize(width: 200, height: 32), flipped: false) { bounds in
			NSColor.systemTeal.setFill()
			bounds.fill()

			return true
		})
		XCTAssertTrue(model.save())
		model.status.update()

		model.show(.overview)
		try await draw(model, name: "overview-running", showing: "running since", "Stop", "Restart")
		model.show(.accounts)
		try await draw(model, name: "accounts-member", showing: "Mira", "members", "decides the privileges")
		accounts.select(accounts.rows.first { $0.isGroup }?.id)
		try await draw(model, name: "accounts-group", showing: "members")
		accounts.draft.rights["invite"] = WCRightGiven
		accounts.draft.rights["page-sysop"] = WCRightDenied
		// With what the window only shows after scrolling.
		try await draw(AccountsView(model: model, accounts: accounts), name: "accounts-group-page", size: NSSize(width: 720, height: 1220),
			showing: ["Create Invitation Codes", "Automatic: Yes", "Hidden from Activities", "Not listed in Last Connects"])
		accounts.select(accounts.rows.first { $0.name == "Mira" }?.id)
		try await draw(AccountsView(model: model, accounts: accounts), name: "accounts-member-page", size: NSSize(width: 720, height: 1220),
			showing: ["The group decides the rights", "Manage Boards"])
		model.show(.general)
		try await draw(model, name: "general", showing: "Harbor Lights")
		model.show(.advanced)
		try await draw(model, name: "advanced", showing: "harbor.example.com", "tracker.example.com", "Everybody can see the addresses of others")
		// With what the window only shows after scrolling.
		try await draw(AdvancedPage(config: config, accounts: accounts), name: "advanced-page", size: NSSize(width: 620, height: 1600),
			showing: ["New Accounts", "With an invitation code", "Keep events", "Store the public chat"])
		config.newAccountsGroup = ""
		try await draw(AdvancedPage(config: config, accounts: accounts), name: "advanced-no-group", size: NSSize(width: 620, height: 1600),
			showing: ["Without a group, nobody can create", "Members"])
		config.newAccountsGroup = "gone"
		try await draw(AdvancedPage(config: config, accounts: accounts), name: "advanced-missing-group", size: NSSize(width: 620, height: 1600),
			showing: ["Without it, nobody can create", "Members"])
		config.newAccountsGroup = "members"
		// The window can not be higher than the screen.
		try await draw(Form { ChatSection(config: config) }.formStyle(.grouped), name: "advanced-chat", size: NSSize(width: 620, height: 280),
			showing: ["Store the public chat", "Days", "Size in MB"])
		try await draw(Form { PicturesSection(config: config) }.formStyle(.grouped), name: "advanced-pictures", size: NSSize(width: 620, height: 480),
			showing: ["Users of new clients can send pictures", "Size of all pictures in MB", "Put public pictures into the files folder"])
		model.show(.system)
		try await draw(model, name: "system-legacy", showing: "Old Clients")
		model.log.read()
		model.show(.log)
		try await draw(model, name: "log")
		try await draw(ProgressSheet(message: "Restarting the server…"), name: "progress", size: NSSize(width: 320, height: 60))

		let operation = Progress(totalUnitCount: 10)

		operation.completedUnitCount = 4
		try await draw(ProgressSheet(message: String(localized: "Backing up the server…"), operation: operation), name: "progress-backup",
			size: NSSize(width: 360, height: 110), showing: ["Backing up the server", "Cancel"])
	}

	private static let backup = ServerRestore.Contents(name: "Harbor Lights", date: Date(timeIntervalSince1970: 1_798_800_000), version: "2.1",
		counts: Backup.Counts(accounts: 38, groups: 4, bans: 7, boards: 6, posts: 1284, pictures: 310), includesFiles: true,
		filesPath: NSHomeDirectory() + "/Music/Harbor Lights 2027-01-04 20.15.00", newTrackers: ["tracker.example.org", "wired.example.net:2100"],
		isNewInLocalNetwork: true)

	/// Nothing is lost by the Return key, and the Escape key always cancels. The system chooses the keys by the titles, so this
	/// depends on the language.
	func testKeysOfDialogs() throws {
		for question in [Question.quitWithoutSaving, .restore(Self.backup)] + ServerReset.Kind.allCases.map({ .reset($0, ServerReset.Contents()) }) {
			let alert = AlertPrompter.alert(for: question)

			for key in ["\r", "\u{1B}"] {
				XCTAssertEqual(try pressed(key, in: alert), alert.buttons[0].title, "\(question)")
			}
		}

		for dialog in [PasswordDialog(name: "admin"), PasswordDialog(nameForReset: "admin")] {
			for field in [nil, dialog.first] {
				XCTAssertEqual(try pressed("\u{1B}", in: dialog.alert, field: field), dialog.alert.buttons[1].title)
			}
		}
	}

	/// The dialogs, which the system lays out.
	func testDialogImages() async throws {
		let questions: [Question] = [.importInstallation(path: "/Library/Wired"), .restartAfterUpdate(storesChat: false), .restartAfterUpdate(storesChat: true), .restartAfterChange, .quitWithoutSaving,
			.changedByOthers(file: "wired.conf"), .replaceCertificate, .deleteAccount(name: "Mira")]
			+ ServerReset.Kind.allCases.map {
				.reset($0, ServerReset.Contents(settings: 12, accounts: 38, groups: 4, boards: 6, posts: 1284, lines: 15230, pictures: 310, bans: 7,
					guest: .open, attachments: "Attachments"))
			}
			+ [.restore(Self.backup), .restore(ServerRestore.Contents(name: "Harbor Lights", date: Self.backup.date, version: "2.0",
				counts: Backup.Counts(accounts: 38, groups: 4, bans: 7), includesFiles: false, filesPath: "/Volumes/Archive"))]
		var alerts = questions.map { AlertPrompter.alert(for: $0) }
		let password = PasswordDialog(name: "admin")

		alerts.append(AlertPrompter.refusal(of: "guest"))
		alerts.append(AlertPrompter.takeover(from: "Wired Server"))
		alerts.append(OtherCopy(url: URL(filePath: "/Applications/Wired Server.app")).alert(reason: AlertPrompter.reasonAgainstCopy))
		alerts.append(password.alert)
		alerts.append(PasswordDialog(nameForReset: "admin").alert)
		alerts.append(AlertPrompter.resetNotice(replaced: [URL(filePath: NSHomeDirectory() + "/Library/Application Support/Wired Server/Replaced Files/2027-01-04 20.15.00")]))
		alerts.append(AlertPrompter.recoveryNotice(unused: [], isRunning: false))
		alerts.append(AlertPrompter.recoveryNotice(unused: [], isRunning: true, isRestore: true))
		alerts.append(AlertPrompter.restoreNotice(replaced: [URL(filePath: NSHomeDirectory() + "/Library/Application Support/Wired Server/Replaced Files/2027-01-04 20.15.00")],
			filesPath: Self.backup.filesPath))
		alerts.append(AlertPrompter.backupNotice(ServerBackup.Outcome(url: URL(filePath: NSHomeDirectory() + "/Documents/Harbor Lights 2027-01-04 20.15.00.wiredbackup"), leftOut: 0)))
		alerts.append(AlertPrompter.backupNotice(ServerBackup.Outcome(url: URL(filePath: NSHomeDirectory() + "/Documents/Harbor Lights 2027-01-04 20.15.00.wiredbackup"), leftOut: 3)))
		alerts.append(AlertPrompter.recoveryFailure(WCErrorWithDescription(String(localized: "The files of the server could not be put back"),
			String(localized: "The folder “\("/Volumes/Archive")” is missing. If it is on a volume that is not connected, connect it and try again. The old files are in “\("/Users/anna/Library/Application Support/Wired Server/Replaced Files/2027-01-04 20.15.00.unfinished")”, or beside their places on other volumes."))))
		alerts.append(AlertPrompter.recoveryNotice(unused: [URL(filePath: NSHomeDirectory() + "/Library/Application Support/Wired Server/news 2027-01-04 20.15.00.unused")], isRunning: true))

		// Without the window behind them, they can only be drawn light.
		for (index, alert) in alerts.enumerated() {
			alert.window.appearance = NSAppearance(named: .aqua)
			alert.layout()
			try await Task.sleep(for: .milliseconds(50))

			let view = try XCTUnwrap(alert.window.contentView)
			let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			view.cacheDisplay(in: view.bounds, to: image)

			if let images {
				try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: images.appending(path: "dialog-\(index).png"))
			}
		}

		XCTAssertFalse(password.first.accessibilityLabel()?.isEmpty ?? true)
		XCTAssertFalse(password.second.accessibilityLabel()?.isEmpty ?? true)
	}
}
