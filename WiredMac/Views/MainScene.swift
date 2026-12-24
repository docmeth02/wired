import SwiftUI

/// The window of the application and its menus.
public struct MainScene: Scene {
	private let model: AppModel

	public init(delegate: AppDelegate) {
		model = delegate.model
	}

	public var body: some Scene {
		Window("Wired", id: "main") {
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
	private let presenter = SystemEventPresenter()

	public override init() {
		guard let identifier = Bundle.main.bundleIdentifier else { preconditionFailure("The application has no identifier") }

		model = AppModel(settings: Settings(defaults: .standard), certificates: CertificateStore(applicationID: identifier),
			passwords: Keychain(service: identifier), eventPresenter: presenter,
			oldClient: InstalledOldClient())

		super.init()

		presenter.open = { [model] page in
			NSApp.activate()
			model.open(page)
		}
	}

	public func applicationDidFinishLaunching(_ notification: Notification) {
		model.offerImport()
		Task { await model.connectAtStart() }
	}

	public func applicationShouldTerminateAfterLastWindowClosed(_ application: NSApplication) -> Bool {
		false
	}

	public func applicationWillTerminate(_ notification: Notification) {
		model.removePreviews()
		model.settings.statistics.saveNow()
	}

	public func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
		let losesChanges = model.sessions.contains { $0.accounts.hasChanges }

		guard losesChanges || model.settings.confirmsDisconnect && model.sessions.contains(where: \.isConnected) else { return .terminateNow }

		let alert = NSAlert()

		alert.messageText = String(localized: "Are you sure you want to quit?")
		alert.informativeText = losesChanges ? String(localized: "The changes of an account that are not saved will be lost.") :
			String(localized: "Quitting will disconnect you from all servers.")
		alert.addButton(withTitle: String(localized: "Quit"))
		alert.addButton(withTitle: String(localized: "Cancel"))

		return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
	}
}
