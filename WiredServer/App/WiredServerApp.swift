import SwiftUI
import WiredServerKit

@main
struct WiredServerApp: App {
	@NSApplicationDelegateAdaptor private var delegate: AppDelegate

	var body: some Scene {
		ServerScene(delegate: delegate)
	}
}
