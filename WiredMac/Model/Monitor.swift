import Foundation
import Observation

/// Who is on a server and what they transfer, and the bans that have not ended.
@MainActor @Observable
final class Monitor {
	enum Part: CaseIterable {
		case users, bans
	}

	struct Row: Identifiable {
		let person: Person
		let activity: UserActivity
		let transfers: [UserTransfer]

		var id: UserID { person.id }
	}

	/// The server allows 120 requests a minute for all sessions of an account together.
	private static let intervals: [Part: Duration] = [.users: .seconds(3), .bans: .seconds(15)]
	private static let maximumTransfersOfUser = 100
	private static let maximumBans = 10_000

	private(set) var rows: [Row] = []
	private(set) var totals: ServerTotals?
	private(set) var bans: [Ban] = []
	/// The time on the server when this was loaded, or `nil` before that.
	private(set) var date: Date?
	private(set) var isLoading = false
	var selection: UserID?
	var selectedBan: Ban.ID?
	/// The one that the user is asked about.
	var question: Ban?

	/// The part that the user has chosen last.
	private var wantedPart = Part.users

	/// Whether somebody can see the page. It is only loaded again and again then.
	@ObservationIgnored var isShown = false {
		didSet {
			if isShown, !oldValue {
				refresh()
			} else if !isShown {
				stop()
			}
		}
	}

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	let refresher = Refresher()

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	/// Those that the user may see.
	var parts: [Part] {
		guard let session, session.hasMonitor else { return [] }

		return Part.allCases.filter { $0 == .users ? session.privileges.getUserInfo : session.privileges.banUsers }
	}

	var part: Part {
		get { parts.contains(wantedPart) ? wantedPart : parts.first ?? .users }
		set {
			guard newValue != wantedPart else { return }

			wantedPart = newValue
			date = nil
			refresher.reset()
			refresh()
		}
	}

	var canLoad: Bool {
		session?.isConnected == true && !parts.isEmpty
	}

	/// What was listed is not for a user who has lost the privilege. After another connection, everything is loaded again.
	func rightsChanged() {
		let parts = parts

		if !parts.contains(.users) {
			(rows, totals, selection) = ([], nil, nil)
		}

		if !parts.contains(.bans) {
			(bans, selectedBan, question) = ([], nil, nil)
		}

		if parts.isEmpty {
			refresher.reset()
		}

		load()
	}

	/// Loads what the page shows, at once and then again as long as somebody can see it.
	func load() {
		refresher.forgetFailures()
		refresh()
	}

	private func refresh() {
		stop()

		guard canLoad, isShown else { return }

		isLoading = true
		refresher.start { [weak self] error in
			guard let self else { return }

			alerts.show(error, of: session?.name)
		} _: { [weak self] in
			try await self?.loadOnce()
		}
	}

	private func stop() {
		refresher.stop()
		isLoading = false
	}

	/// Returns when to do it again, or `nil` if it makes no sense any more.
	private func loadOnce() async throws -> Duration? {
		guard let session, canLoad else { return nil }

		let part = part

		do {
			switch part {
			case .users: try await loadUsers(of: session)
			case .bans: try await loadBans(of: session)
			}

			guard !Task.isCancelled else { return nil }

			date = .now + session.serverTimeOffset
			isLoading = false

			return Self.intervals[part]
		} catch {
			if !Task.isCancelled {
				isLoading = false
			}

			throw error
		}
	}

	private func loadUsers(of session: Session) async throws {
		var activities: [UserID: UserActivity] = [:], transfers: [UserID: [UserTransfer]] = [:], totals: ServerTotals?

		try await session.perform([.monitor]) { message in
			switch message {
			// The others have just come or gone, and the server says next who they are.
			case .activity(let activity) where session.person(activity.id) != nil: activities[activity.id] = activity
			case .userTransfer(let transfer) where session.person(transfer.user) != nil && transfers[transfer.user, default: []].count < Self.maximumTransfersOfUser:
				transfers[transfer.user, default: []].append(transfer)
			case .commandEnded(_, nil, _, _, _, _, let summary): totals = summary?.totals
			default: break
			}
		}

		guard !Task.isCancelled else { return }

		self.totals = totals
		rows = activities.values.compactMap { activity in
			session.person(activity.id).map { Row(person: $0, activity: activity, transfers: transfers[activity.id] ?? []) }
		}
		.sorted {
			let order = $0.person.nick.localizedStandardCompare($1.person.nick)

			return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
		}

		if !rows.contains(where: { $0.id == selection }) {
			selection = nil
		}
	}

	private func loadBans(of session: Session) async throws {
		var bans: [Ban] = []

		try await session.perform([.bans]) { message in
			if case .ban(let ban) = message, bans.count < Self.maximumBans, bans.last.map({ $0.id < ban.id }) ?? true {
				bans.append(ban)
			}
		}

		guard !Task.isCancelled else { return }

		// The latest one first.
		self.bans = bans.reversed()

		if !bans.contains(where: { $0.id == selectedBan }) {
			selectedBan = nil
		}
	}

	/// How long a ban still lasts.
	func timeLeft(of ban: Ban) -> TimeInterval {
		max(ban.end.timeIntervalSince(date ?? .now), 0)
	}

	/// Ends a ban before its time. One that is gone already is no error.
	func lift(_ ban: Ban) {
		guard let session, canLoad else { return }

		Task {
			do {
				try await session.perform([.liftBan(ban.id)], ignoring: .notFound)
				bans.removeAll { $0.id == ban.id }
			} catch {
				if !(error is LinkError) {
					alerts.show(error, of: session.name)
				}
			}

			load()
		}
	}
}
