import Foundation
import Observation

/// The pages to the sysop. The server keeps them until one of those who run it deletes them, or for some months.
@MainActor @Observable
final class StoredPages {
	/// More are not shown.
	private static let maximumPages = 1000

	/// The latest page first.
	private(set) var list: [StoredPage] = []
	private(set) var isLoading = false
	var selection: Set<StoredPage.ID> = []
	/// What the user has to confirm before it is deleted.
	var deletion: [StoredPage]?

	/// Those that the user has seen since the application was started. The settings know the last one from before.
	private var seen: Set<StoredPage.ID> = []

	/// Whether the user sees the pages.
	@ObservationIgnored var isShown = false {
		didSet { markAsSeen() }
	}

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var isLoaded = false
	@ObservationIgnored private var loading: Task<Void, Never>?
	/// What has come while the list was on its way, which may lack it.
	@ObservationIgnored private var arrivals: [StoredPage] = []
	/// The data of the server, which the numbers belong to.
	@ObservationIgnored private var store: String?

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.canAnswerPages } == true
	}

	var unreadCount: Int {
		session?.canAnswerPages == true ? list.count(where: isUnread) : 0
	}

	var selectedPages: [StoredPage] {
		list.filter { selection.contains($0.id) }
	}

	func isUnread(_ page: StoredPage) -> Bool {
		page.id > lastSeen && !seen.contains(page.id)
	}

	private var lastSeen: EntryID {
		session.flatMap { $0.settings.seenPages[$0.address.key] }.flatMap { $0.store == store ? $0.entryID : nil } ?? 0
	}

	/// Returns whether the server has other data than before, so that the numbers mean something else.
	func connectionBegan(store: String?) -> Bool {
		isLoaded = false

		guard store != self.store else { return false }

		forget()
		seen = []
		self.store = store

		return true
	}

	/// The answer to a request that is on its way is not wanted any more either.
	private func forget() {
		loading?.cancel()
		(isLoaded, isLoading, arrivals) = (false, false, [])
		(list, selection, deletion) = ([], [], nil)
	}

	/// The user may have got the right to answer pages, or lost it. Whoever is idle stays that way: the list is loaded later.
	func rightsChanged() {
		if canList {
			if !isLoaded, session?.isIdle != true {
				load()
			}
		} else {
			forget()
		}
	}

	/// A page has come as a message. Returns whether it is new, as the list can have it already.
	func receive(_ page: StoredPage) -> Bool {
		let isNew = !list.contains { $0.id == page.id }

		if isLoading {
			arrivals.append(page)
		}

		add([page])
		markAsSeen()

		return isNew
	}

	private func add(_ pages: [StoredPage]) {
		let known = Set(list.map(\.id))

		list = Array((pages.filter { !known.contains($0.id) } + list).sorted { $0.id > $1.id }.prefix(Self.maximumPages))
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		isLoaded = true
		isLoading = true
		arrivals = []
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

				isLoading = false
				take(pages.sorted { $0.id > $1.id })
			} catch {
				guard !Task.isCancelled else { return }

				isLoading = false
				isLoaded = false
				show(error)
			}
		}
	}

	private func take(_ pages: [StoredPage]) {
		let known = Set(list.map(\.id))
		let new = pages.filter { !known.contains($0.id) && isUnread($0) }

		list = pages
		add(arrivals)
		selection.formIntersection(list.map(\.id))

		if let page = new.first {
			session?.report(.page, new.count == 1 ? "\(page.nick): \(page.text)" : String(localized: "\(new.count) pages are waiting for an answer."), .pages)
		}

		markAsSeen()
		saveLastSeen()
	}

	private func markAsSeen() {
		if isShown {
			markAsSeen(list.map(\.id))
		}
	}

	/// The user has seen these, here or as messages.
	func markAsSeen(_ ids: [StoredPage.ID]) {
		guard unreadCount > 0 else { return }

		seen.formUnion(ids)
		saveLastSeen()
	}

	/// Only when the list is complete, since this is also about all pages before the last one.
	private func saveLastSeen() {
		guard isLoaded, !isLoading, unreadCount == 0, let session, let store, let last = list.first?.id, last > lastSeen else { return }

		session.settings.seenPages[session.address.key] = ReadMarker(store: store, entryID: last)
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
