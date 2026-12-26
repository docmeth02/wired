import AppKit
import UserNotifications

/// Shows events as notifications, sounds and in the Dock.
@MainActor
final class SystemEventPresenter: NSObject, EventPresenter {
	private var pages = NoticePages()
	private var sound: NSSound?

	/// Called with the page of a notice that the user has clicked.
	var open: (Page?) -> Void = { _ in }

	override init() {
		super.init()

		UNUserNotificationCenter.current().delegate = self
	}

	func play(_ sound: String) {
		self.sound = NSSound(named: sound)
		self.sound?.play()
	}

	func bounce() {
		NSApp?.requestUserAttention(.informationalRequest)
	}

	func setBadge(_ count: Int) {
		// On macOS 14, the delegate and with it the model are created before the application. There is nothing to count then.
		NSApp?.dockTile.badgeLabel = count > 0 ? count.formatted() : nil
	}

	/// Asks the user for the permission when the first notice is due. The system remembers the answer.
	func show(_ notice: EventNotice) {
		let identifier = UUID().uuidString
		let content = UNMutableNotificationContent()

		content.title = notice.title
		content.subtitle = notice.subtitle
		content.body = notice.text
		pages.add(notice.page, for: identifier)

		let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)

		Task {
			let center = UNUserNotificationCenter.current()

			// Without the permission, there is nothing that the user would want to be told.
			if (try? await center.requestAuthorization(options: .alert)) == true {
				try? await center.add(request)
			}
		}
	}
}

extension SystemEventPresenter: UNUserNotificationCenterDelegate {
	nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
		willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
		[.banner, .list]
	}

	nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
		let identifier = response.notification.request.identifier

		await MainActor.run {
			open(pages.remove(identifier))
		}
	}
}
