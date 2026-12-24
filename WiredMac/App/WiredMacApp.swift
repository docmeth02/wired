import SwiftUI
import WiredMacKit

@main
struct WiredMacApp: App {
	@NSApplicationDelegateAdaptor private var delegate: AppDelegate

	var body: some Scene {
		MainScene(delegate: delegate)
	}
}
