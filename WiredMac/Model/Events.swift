import Foundation

/// What the user may want to be told about. The names are saved in the preferences.
enum EventKind: String, CaseIterable, Sendable {
	case connected, disconnected, error, joined, nickChanged, statusChanged, left, chat, privateChat, highlight, invitation, message, page, news, broadcast,
		transferStarted, transferFinished

	/// What happens unless the user has chosen something else.
	var usualOptions: EventOptions {
		EventOptions(
			notifies: [.disconnected, .privateChat, .highlight, .invitation, .message, .page, .news, .broadcast, .transferFinished].contains(self),
			isShownInChat: [.joined, .nickChanged, .left].contains(self))
	}

	/// Whether it is about a user, so that the chat can show it.
	var canBeShownInChat: Bool {
		[.joined, .nickChanged, .statusChanged, .left].contains(self)
	}

	var title: String {
		switch self {
		case .connected: String(localized: "event.connected")
		case .disconnected: String(localized: "Disconnected")
		case .error: String(localized: "Error")
		case .joined: String(localized: "User Joined")
		case .nickChanged: String(localized: "User Changed Nick")
		case .statusChanged: String(localized: "User Changed Status")
		case .left: String(localized: "User Left")
		case .chat: String(localized: "Chat Received")
		case .privateChat: String(localized: "Private Chat Received")
		case .highlight: String(localized: "Highlighted Chat Received")
		case .invitation: String(localized: "Private Chat Invitation Received")
		case .message: String(localized: "Message Received")
		case .page: String(localized: "Page Received")
		case .news: String(localized: "News Posted")
		case .broadcast: String(localized: "Broadcast Received")
		case .transferStarted: String(localized: "Transfer Started")
		case .transferFinished: String(localized: "Transfer Finished")
		}
	}
}

struct EventOptions: Codable, Equatable, Sendable {
	/// The name of a sound of the system or the user, or `nil` for none.
	var sound: String?
	var notifies = false
	var bouncesInDock = false
	var isShownInChat = false
}

/// A message of the system about an event.
struct EventNotice: Equatable, Sendable {
	private static let maximumBytes = 1000

	var title: String
	/// The name of the server, or empty.
	var subtitle: String
	var text: String
	/// The server and page that a click opens.
	var page: Page?

	init(title: String, subtitle: String = "", text: String, page: Page?) {
		self.title = title.prefix(bytes: Self.maximumBytes)
		self.subtitle = subtitle.prefix(bytes: Self.maximumBytes)
		self.text = text.prefix(bytes: Self.maximumBytes)
		self.page = page
	}
}

/// The pages of the last notices, by their identifiers. Most notices are never clicked, and nobody is told about that.
struct NoticePages {
	private static let maximumPages = 200

	private var pages: [(identifier: String, page: Page)] = []

	mutating func add(_ page: Page?, for identifier: String) {
		guard let page else { return }

		pages.append((identifier, page))
		pages.removeFirst(max(pages.count - Self.maximumPages, 0))
	}

	mutating func remove(_ identifier: String) -> Page? {
		pages.firstIndex { $0.identifier == identifier }.map { pages.remove(at: $0).page }
	}
}

/// How the user gets to know about events. Tests must not use the real one.
@MainActor
protocol EventPresenter {
	func play(_ sound: String)
	func show(_ notice: EventNotice)
	func bounce()
	func setBadge(_ count: Int)
}

/// Does what the user has chosen for an event. Somebody who joins and leaves all the time must not keep the user from
/// working, so only a few events of a kind count within some seconds.
@MainActor
final class EventCenter {
	private static let maximumEvents = 5
	private static let interval = Duration.seconds(10)

	private let settings: Settings
	private let presenter: (any EventPresenter)?
	private var recent: [EventKind: [ContinuousClock.Instant]] = [:]

	init(settings: Settings, presenter: (any EventPresenter)?) {
		self.settings = settings
		self.presenter = presenter
	}

	/// `isSeen` is for an event that the user is looking at, which needs no notice.
	func post(_ kind: EventKind, title: String? = nil, server: String = "", text: String, page: Page?, isSeen: Bool) {
		let options = settings[kind]

		guard let presenter, options.sound != nil || options.notifies || options.bouncesInDock else { return }

		let now = ContinuousClock.now
		let events = recent[kind, default: []].filter { now - $0 < Self.interval }

		guard events.count < Self.maximumEvents else { return }

		recent[kind] = events + [now]

		if let sound = options.sound {
			presenter.play(sound)
		}

		if options.bouncesInDock {
			presenter.bounce()
		}

		if options.notifies, !isSeen {
			presenter.show(EventNotice(title: title ?? kind.title, subtitle: server, text: text, page: page))
		}
	}

	func setBadge(_ count: Int) {
		presenter?.setBadge(count)
	}
}

/// Calls `change` whenever something has changed that `value` reads, until that returns `nil`.
@MainActor
func observeChanges<Value: Equatable & Sendable>(of value: @escaping @MainActor () -> Value?, change: @escaping @MainActor (Value) -> Void) {
	let current = withObservationTracking(value) {
		Task { @MainActor in
			observeChanges(of: value, change: change)
		}
	}

	if let current {
		change(current)
	}
}
