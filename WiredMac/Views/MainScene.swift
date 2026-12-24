import SwiftUI

/// The window of the application.
public struct MainScene: Scene {
	@State private var model: AppModel

	public init() {
		guard let identifier = Bundle.main.bundleIdentifier else { preconditionFailure("The application has no identifier") }

		model = AppModel(settings: Settings(defaults: .standard), certificates: CertificateStore(applicationID: identifier),
			passwords: Keychain(service: identifier))
	}

	public var body: some Scene {
		Window("Wired", id: "main") {
			MainView(model: model)
		}
		.windowStyle(.hiddenTitleBar)
		.defaultSize(width: 1180, height: 760)
		.commands {
			SidebarCommands()
		}
	}
}
