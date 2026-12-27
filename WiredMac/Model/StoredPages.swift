import Foundation
import Observation

/// The pages to the sysop that the server keeps until one of those who run it deletes them.
@MainActor @Observable
final class StoredPages {
	/// More are not shown.
	private static let maximumPages = 1000
	private static let maximumReceivedPages = 100

	/// The latest page first.
	private(set) var list: [StoredPage] = []
	private(set) var isLoading = false
	var selection: Set<StoredPage.ID> = []
	/// What the user has to confirm before it is deleted.
	var deletion: [StoredPage]?

	/// Those that the user has seen.
	private var seen: Set<StoredPage.ID> = []

	/// Whether the user sees the pages.
	@ObservationIgnored var isShown = false {
		didSet { markAsSeen() }
	}

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var isLoaded = false
	@ObservationIgnored private var loading: Task<Void, Never>?
	/// What has come as messages, where pages are counted and reported, and may also be stored.
	@ObservationIgnored private var received: [(login: String, text: String, date: Date?)] = []

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.canAnswerPages } == true
	}

	var unreadCount: Int {
		session?.canAnswerPages == true ? list.count { !seen.contains($0.id) } : 0
	}

	var selectedPages: [StoredPage] {
		list.filter { selection.contains($0.id) }
	}

	func isUnread(_ page: StoredPage) -> Bool {
		!seen.contains(page.id)
	}

	func connectionBegan() {
		isLoaded = false
	}

	/// The user may have got the right to answer pages, or lost it. Whoever is idle stays that way: the list is loaded later.
	func rightsChanged() {
		if canList {
			if !isLoaded, session?.ownPerson?.isIdle != true {
				load()
			}
		} else {
			isLoaded = false
			loading?.cancel()
			isLoading = false
			list = []
			selection = []
		}
	}

	/// A page has come as a message. The server stores it, too, if nobody was active. The list is loaded when the user comes
	/// back, because the command for it makes the user active: the server would not store the next page then.
	func receive(_ text: String, from login: String, date: Date?) {
		received.append((login, text, date))
		received.removeFirst(max(received.count - Self.maximumReceivedPages, 0))
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		isLoaded = true
		isLoading = true
		loading?.cancel()
		loading = Task {
			var pages: [StoredPage] = []

			do {
				try await session?.perform([.pages]) { message in
					if case .storedPage(let page) = message {
						// The latest come last.
						pages.append(page)
						pages.removeFirst(max(pages.count - Self.maximumPages, 0))
					}
				}

				guard !Task.isCancelled else { return }

				take(pages.sorted { $0.id > $1.id })
			} catch {
				guard !Task.isCancelled else { return }

				isLoaded = false
				show(error)
			}

			isLoading = false
		}
	}

	private func take(_ pages: [StoredPage]) {
		let known = Set(list.map(\.id))

		for page in pages where !known.contains(page.id) {
			if let index = received.firstIndex(where: { $0.login == page.login && $0.text == page.text && ($0.date ?? page.date) == page.date }) {
				received.remove(at: index)
				seen.insert(page.id)
			}
		}

		let new = pages.filter { !known.contains($0.id) && !seen.contains($0.id) }

		list = pages
		selection.formIntersection(pages.map(\.id))

		if let page = new.first {
			session?.report(.page, new.count == 1 ? "\(page.nick): \(page.text)" : String(localized: "\(new.count) pages are waiting for an answer."), .pages)
		}

		markAsSeen()
	}

	private func markAsSeen() {
		if isShown, unreadCount > 0 {
			seen.formUnion(list.map(\.id))
		}
	}

	func delete(_ pages: [StoredPage]) {
		guard canList, !pages.isEmpty else { return }

		Task {
			do {
				// Somebody else may have deleted it.
				try await session?.perform(pages.map { .deletePage($0.id) }, ignoring: .notFound)
			} catch {
				show(error)
			}

			load()
		}
	}

	/// Why a page was not sent.
	static func explain(_ error: any Error) -> String {
		switch error {
		case is LinkError: String(localized: "The connection was lost before the server answered. Your page may have been sent.")
		case let error as ServerError where error.code == .tooManyRequests && error.retryDelay == nil:
			String(localized: "Nobody is there, and too many pages are already waiting for an answer.")
		default: error.reasonOrTitle
		}
	}

	private func show(_ error: any Error) {
		// The page itself shows that the connection is lost.
		if !(error is LinkError) {
			alerts.show(error, of: session?.name)
		}
	}
}
