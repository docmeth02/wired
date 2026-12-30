import SwiftUI

/// The window of the application and its menus.
public struct ServerScene: Scene {
	private let model: ServerModel

	public init(delegate: AppDelegate) {
		model = delegate.model
	}

	public var body: some Scene {
		Window("Wired Classic Server", id: "main") {
			MainView(model: model)
				.background(QuittingCloseButton())
		}
		.defaultSize(width: 900, height: 700)
		.commands {
			CommandGroup(replacing: .newItem) {}
			SidebarCommands()
			ServerCommands(model: model)
		}
	}
}

private struct ServerCommands: Commands {
	let model: ServerModel

	var body: some Commands {
		CommandMenu("Server") {
			Button(model.status.isRunning ? "Stop" : "Start") { model.startOrStop() }
				.disabled(!model.canStartOrStop)
			Button("Restart") { model.restart() }
				.disabled(!model.canControl)

			Divider()

			Button("Reload Configuration") { model.reloadConfiguration() }
				.keyboardShortcut("r")
				.disabled(!model.canControl)
			Button("Register With Trackers") { model.registerWithTrackers() }
				.disabled(!model.canControl)
			Button("Index Files") { model.indexFiles() }
				.disabled(!model.canControl)

			Divider()

			Button("Save Changes") { model.save() }
				.keyboardShortcut("s")

			Divider()

			Button("Show Data Folder") { model.showDataFolder() }
			Button("Show Files Folder") { model.showFilesFolder() }
		}
	}
}

/// Closing the window quits, and the window has to stay if the user cancels that.
struct QuittingCloseButton: NSViewRepresentable {
	final class View: NSView {
		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()

			let button = window?.standardWindowButton(.closeButton)

			button?.target = NSApplication.shared
			button?.action = #selector(NSApplication.terminate(_:))
		}
	}

	func makeNSView(context: Context) -> View {
		View()
	}

	func updateNSView(_ view: View, context: Context) {}
}

/// Creates the data folder at the start, reads the files again when the user returns, and saves before quitting.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
	let model = ServerModel(prompter: AlertPrompter())

	public func applicationDidFinishLaunching(_ notification: Notification) {
		model.quit = { NSApplication.shared.terminate(nil) }
		model.finishQuitting = { NSApplication.shared.reply(toApplicationShouldTerminate: true) }

		// The window is there before the first question.
		DispatchQueue.main.async { [model] in model.open() }
	}

	public func applicationDidBecomeActive(_ notification: Notification) {
		if !isAsking {
			model.reload()
		}
	}

	/// A backup that was opened in the Finder. At the start, this comes before the data folder is read.
	public func application(_ application: NSApplication, open urls: [URL]) {
		guard let backup = urls.first(where: \.isFileURL) else { return }

		// Something else has to be answered first.
		model.isLoaded && isAsking ? NSSound.beep() : model.open(backup)
	}

	private var isAsking: Bool {
		NSApplication.shared.modalWindow != nil || NSApplication.shared.windows.contains { $0.attachedSheet != nil }
	}

	public func applicationShouldTerminateAfterLastWindowClosed(_ application: NSApplication) -> Bool {
		true
	}

	public func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
		switch model.mayQuit() {
		case .now: .terminateNow
		case .later: .terminateLater
		case .cancel: .terminateCancel
		}
	}
}
