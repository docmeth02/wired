import SwiftUI

/// The window of the application and its menus.
public struct MainScene: Scene {
	private let model: AppModel

	public init(delegate: AppDelegate) {
		model = delegate.model
	}

	public var body: some Scene {
		Window("Wired Classic", id: "main") {
			MainView(model: model)
		}
		.defaultSize(width: 1180, height: 760)
		.commands {
			SidebarCommands()
			WiredCommands(model: model)
		}

		SwiftUI.Settings {
			SettingsView(model: model)
		}
	}
}

/// Keeps the application running without a window, and asks before it ends the connections.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
	let model: AppModel
	/// How long the application waits for the keychain before it ends.
	private static let savingTimeLimit = Duration.seconds(10)

	private let presenter = SystemEventPresenter()

	public override init() {
		guard let identifier = Bundle.main.bundleIdentifier else { preconditionFailure("The application has no identifier") }

		model = AppModel(settings: Settings(defaults: .standard), certificates: CertificateStore(applicationID: identifier),
			passwords: Keychain(service: identifier), pictureCache: PictureCache(folder: PictureCache.usualFolder),
			memberIconCache: MemberIconCache(folder: MemberIconCache.usualFolder), eventPresenter: presenter,
			oldClient: InstalledOldClient(), connectsAtStart: true)

		super.init()

		presenter.open = { [model] page in
			NSApp.activate()
			model.open(page)
		}
	}

	public func applicationDidFinishLaunching(_ notification: Notification) {
		model.offerImport()
		Task { await model.connectAtStart() }

		if Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") != nil {
			Task { await SystemLinkHandlers().takeLinksFromOldClient() }
		}

		// Not in a task, because the connections could not go on behind the alert.
		RunLoop.main.perform { MainActor.assumeIsolated { Self.reportOtherCopies() } }
	}

	private static func reportOtherCopies() {
		for copy in OtherCopies().find() where copy.ask(because: reasonAgainstCopy) {
			NSWorkspace.shared.activateFileViewerSelecting([copy.url])
		}
	}

	static var reasonAgainstCopy: String {
		String(localized: "Wired Classic has replaced it. macOS may open links with it, and both would change the same settings, so move it to the Trash.")
	}

	/// Opens the links of other applications.
	public func application(_ application: NSApplication, open urls: [URL]) {
		urls.last.map(model.open)
	}

	public func applicationShouldTerminateAfterLastWindowClosed(_ application: NSApplication) -> Bool {
		false
	}

	public func applicationWillTerminate(_ notification: Notification) {
		model.removePreviews()
		model.settings.statistics.saveNow()
	}

	public func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
		if model.mustConfirmEnd(of: model.sessions) {
			let losesChanges = model.sessions.contains { $0.hasUnsavedChanges }

			guard Self.quitAlert(losesChanges: losesChanges, losesPictures: model.sessions.contains(where: \.hasUnsentPictures), transferCount: model.runningTransferCount).runModal() == .alertFirstButtonReturn else { return .terminateCancel }
		}

		model.finishEditing()

		guard model.isSavingPasswords else { return .terminateNow }

		let saving = model.finishSavingPasswords(within: Self.savingTimeLimit)

		Task {
			let error = await saving.value

			application.reply(toApplicationShouldTerminate: error.map { Self.passwordAlert($0).runModal() == .alertFirstButtonReturn } ?? true)
		}

		return .terminateLater
	}

	/// Asks whether to quit although a password was not saved.
	static func passwordAlert(_ error: any Error) -> NSAlert {
		let alert = NSAlert()

		alert.messageText = String(localized: "A password could not be saved. Do you want to quit anyway?")
		alert.informativeText = error.fullDescription

		let quitButton = alert.addButton(withTitle: String(localized: "Quit"))

		quitButton.hasDestructiveAction = true
		quitButton.keyEquivalent = ""
		alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1B}"

		return alert
	}

	/// What happens to the transfers when their connections end.
	static func transferWarning(_ count: Int) -> String? {
		count > 0 ? String(localized: "\(count) transfers are running and will be stopped.") : nil
	}

	/// What happens to pictures that were chosen for a message.
	static func pictureWarning(_ losesPictures: Bool) -> String? {
		losesPictures ? String(localized: "The pictures that you have not sent will be lost.") : nil
	}

	/// Asks whether to quit. The Return key must not lose what isn't saved or sent.
	static func quitAlert(losesChanges: Bool, losesPictures: Bool = false, transferCount: Int = 0) -> NSAlert {
		let alert = NSAlert()

		alert.messageText = String(localized: "Are you sure you want to quit?")
		alert.informativeText = losesChanges ? String(localized: "The changes that are not saved will be lost.") :
			String(localized: "Quitting will disconnect you from all servers.")

		for warning in [pictureWarning(losesPictures), transferWarning(transferCount)].compactMap(\.self) {
			alert.informativeText += " " + warning
		}

		let quitButton = alert.addButton(withTitle: String(localized: "Quit"))

		if losesChanges || losesPictures {
			quitButton.hasDestructiveAction = true
			quitButton.keyEquivalent = ""
		}

		alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1B}"

		return alert
	}
}
