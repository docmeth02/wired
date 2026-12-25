import AppKit

/// Reads what others write to users of VoiceOver, as far as they see it. If there is a lot at once, it only says how much.
@MainActor
final class Announcer {
	private static let maximumLines = 3

	private let delay: Duration
	private let speak: @MainActor (String) -> Void
	private var waiting: [String] = []

	init(delay: Duration = .seconds(1), speak: @escaping @MainActor (String) -> Void = Announcer.announce) {
		self.delay = delay
		self.speak = speak
	}

	func add(_ line: String) {
		waiting.append(line)

		if waiting.count == 1 {
			Task {
				try? await Task.sleep(for: delay)
				speak(waiting.count > Self.maximumLines ? String(localized: "\(waiting.count) new lines") : waiting.joined(separator: "\n"))
				waiting = []
			}
		}
	}

	private static func announce(_ text: String) {
		guard NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.mainWindow else { return }

		NSAccessibility.post(element: window, notification: .announcementRequested,
			userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
	}
}
