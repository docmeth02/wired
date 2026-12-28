import Foundation
import Observation

/// What somebody did to a server or to others, the latest first. Older events are loaded when the user gets to them.
@MainActor @Observable
final class EventLog {
	private typealias Page = (events: [ServerEvent], hasMore: Bool, keptTime: UInt32?)

	/// The server allows 120 requests a minute for all sessions of an account together.
	private static let interval = Duration.seconds(5)
	private static let pageSize = 50, maximumPageSize = 200
	/// After this many pages of new ones, the log is loaded again from the end.
	private static let maximumPages = 5
	/// For so long, the server counts more failed logins from the same address as one event.
	private static let countingTime: TimeInterval = 600
	private static let typingDelay = Duration.milliseconds(400)

	private(set) var events: [ServerEvent] = []
	private(set) var isLoaded = false
	private(set) var isLoading = false
	private(set) var isLoadingOlder = false
	/// Whether the server has older ones.
	private(set) var hasMore = false
	/// For how many seconds the server keeps them. 0 if the log is switched off, and `nil` without a limit.
	private(set) var keptTime: UInt32?
	var selection: ServerEvent.ID?

	var filter = EventFilter() {
		didSet {
			guard filter.trimmed != oldValue.trimmed else { return }

			load(after: filter.group == oldValue.group ? Self.typingDelay : .zero)
		}
	}

	/// Whether somebody can see the page. New events are only looked for then.
	@ObservationIgnored var isShown = false {
		didSet {
			guard isShown != oldValue else { return }

			if isShown {
				refresh()
			} else {
				refresher.stop()
				isLoading = false
			}
		}
	}

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	let refresher = Refresher()
	/// What the events that are there were filtered with.
	@ObservationIgnored private var loadedFilter = EventFilter()
	/// Whether older ones are only loaded when the user asks for them.
	@ObservationIgnored private var hasFailedWithOlder = false
	@ObservationIgnored private var loadingOlder: Task<Void, Never>?

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canLoad: Bool {
		session.map { $0.isConnected && $0.canReadEvents } == true
	}

	var selected: ServerEvent? {
		events.first { $0.id == selection }
	}

	/// What was listed is not for a user who has lost the right. Another right can also change what an event tells.
	func rightsChanged() {
		if session?.canReadEvents != true {
			(events, hasMore, keptTime, selection, filter) = ([], false, nil, nil, EventFilter())
			refresher.reset()
		}

		load()
	}

	/// Loads the latest events again, and then those that are added as long as somebody can see the page.
	func load(after delay: Duration = .zero) {
		loadingOlder?.cancel()
		(isLoaded, isLoadingOlder) = (false, false)
		refresher.forgetFailures()
		refresh(after: delay)
	}

	private func refresh(after delay: Duration = .zero) {
		refresher.stop()

		guard canLoad, isShown else { return isLoading = false }

		isLoading = !isLoaded
		refresher.start(after: delay) { [weak self] error in
			guard let self else { return }

			alerts.show(error, of: session?.name)
		} _: { [weak self] in
			try await self?.loadOnce()
		}
	}

	/// Returns when to do it again, or `nil` if it makes no sense any more.
	private func loadOnce() async throws -> Duration? {
		guard let session, canLoad else { return nil }

		do {
			if !isLoaded || events.isEmpty {
				try await loadLatest(of: session)
			} else {
				try await loadNew(of: session)
			}

			return Task.isCancelled ? nil : Self.interval
		} catch {
			if !Task.isCancelled {
				isLoading = false

				// They are not what the user looks for now.
				if loadedFilter != filter.trimmed {
					(events, hasMore, selection) = ([], false, nil)
				}
			}

			throw error
		}
	}

	private func loadLatest(of session: Session) async throws {
		let page = try await list(of: session, limit: Self.pageSize)

		guard !Task.isCancelled else { return }

		loadingOlder?.cancel()
		(isLoadingOlder, hasFailedWithOlder, loadedFilter) = (false, false, filter.trimmed)
		events = page.events.reversed()
		(hasMore, keptTime) = (page.hasMore, page.keptTime)
		(isLoaded, isLoading) = (true, false)

		if !events.contains(where: { $0.id == selection }) {
			selection = nil
		}
	}

	/// Failed logins can have a higher number of attempts than before, so the latest of them are asked for again.
	private func loadNew(of session: Session) async throws {
		let latest = events[0].id
		let beginning = Date.now.addingTimeInterval(session.serverTimeOffset - Self.countingTime)
		let counting = events.prefix(Self.maximumPageSize).last { $0.kind == .loginFailed && $0.date > beginning }
		var after = counting.map { $0.id - 1 } ?? latest

		for _ in 0..<Self.maximumPages {
			let page = try await list(of: session, after: after, limit: Self.maximumPageSize)

			guard !Task.isCancelled else { return }

			keptTime = page.keptTime
			add(page.events)

			guard page.hasMore, let last = page.events.last, last.id > after else { return }

			after = last.id
		}

		try await loadLatest(of: session)
	}

	private func add(_ new: [ServerEvent]) {
		for event in new {
			if event.id > events.first?.id ?? 0 {
				events.insert(event, at: 0)
			} else if let index = events.firstIndex(where: { $0.id == event.id }), events[index] != event {
				events[index] = event
			}
		}
	}

	/// Called when the user gets to one of the last events that are there.
	func reached(_ event: ServerEvent) {
		if !hasFailedWithOlder, events.suffix(10).contains(where: { $0.id == event.id }) {
			loadOlder()
		}
	}

	func loadOlder() {
		guard let session, canLoad, isLoaded, hasMore, !isLoadingOlder, let oldest = events.last?.id else { return }

		isLoadingOlder = true
		loadingOlder = Task {
			do {
				let page = try await olderPage(of: session, before: oldest)

				guard !Task.isCancelled else { return }

				events += page.events.reversed().filter { $0.id < oldest }
				hasMore = page.hasMore && !page.events.isEmpty
				hasFailedWithOlder = false
			} catch {
				guard !Task.isCancelled else { return }

				hasFailedWithOlder = true

				// The page itself shows that the connection is lost.
				if !(error is LinkError) {
					alerts.show(error, of: session.name)
				}
			}

			isLoadingOlder = false
		}
	}

	private func olderPage(of session: Session, before oldest: EntryID) async throws -> Page {
		while true {
			do {
				return try await list(of: session, before: oldest, limit: Self.pageSize)
			} catch {
				guard let delay = Refresher.delay(after: error) else { throw error }

				try await Task.sleep(for: delay)
			}
		}
	}

	/// The events are sorted by their number, the oldest first.
	private func list(of session: Session, after: EntryID? = nil, before: EntryID? = nil, limit: Int) async throws -> Page {
		var events: [ServerEvent] = [], hasMore = false, keptTime: UInt32?

		try await session.perform([.events(filter.trimmed, after: after, before: before, limit: limit)]) { message in
			switch message {
			case .event(let event) where events.count < limit && event.id > events.last?.id ?? 0: events.append(event)
			case .commandEnded(_, nil, let more, _, _, _, let summary): (hasMore, keptTime) = (more, summary?.keptTime)
			default: break
			}
		}

		return (events, hasMore, keptTime)
	}
}
