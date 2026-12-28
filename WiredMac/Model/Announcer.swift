import AppKit

/// Reads what others write to users of VoiceOver, as far as they see it. If there is a lot at once, it only says how much.
@MainActor
final class Announcer {
	private static let maximumLines = 3

	private let pause: @MainActor () async -> Void
	private let speak: @MainActor (String) -> Void
	/// The first of the lines that wait.
	private var lines: [String] = []
	private var count = 0

	/// Waits with `pause` for more lines before it speaks.
	init(pause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(1)) },
		speak: @escaping @MainActor (String) -> Void = { announce($0) }) {
		self.pause = pause
		self.speak = speak
	}

	func add(_ line: String) {
		count += 1

		if count <= Self.maximumLines {
			lines.append(line)
		}

		if count == 1 {
			Task {
				await pause()
				speak(count > Self.maximumLines ? String(localized: "\(count) new lines") : lines.joined(separator: "\n"))
				lines = []
				count = 0
			}
		}
	}

	/// Says something at once.
	static func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .medium) {
		guard NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.mainWindow else { return }

		NSAccessibility.post(element: window, notification: .announcementRequested,
			userInfo: [.announcement: text, .priority: priority.rawValue])
	}
}
