import Foundation
import Observation

/// Those who want an account on a server, for users who may decide about it.
@MainActor @Observable
final class Applications {
	/// More are not shown.
	private static let maximumCount = 1000

	/// The first one has waited longest.
	private(set) var list: [AccountApplication] = []
	private(set) var isLoading = false
	var selection: Set<AccountApplication.ID> = []
	/// What the user has to confirm before it is declined.
	var refusal: [AccountApplication]?

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var isLoaded = false
	@ObservationIgnored private var loading: Task<Void, Never>?
	/// What has come while the list was on its way, which may lack it.
	@ObservationIgnored private var arrivals: [AccountApplication] = []

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.canDecideApplications } == true
	}

	var selected: [AccountApplication] {
		list.filter { selection.contains($0.id) }
	}

	func connectionBegan() {
		isLoaded = false
	}

	/// The list is loaded when the user gets the right. For whoever is idle, this has to wait, like that of the pages.
	func rightsChanged() {
		if canList {
			if !isLoaded, session?.isIdle != true {
				load()
			}
		} else {
			isLoaded = false
			loading?.cancel()
			(isLoading, list, selection) = (false, [], [])
		}
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		isLoaded = true
		isLoading = true
		arrivals = []
		loading?.cancel()
		loading = Task {
			var applications: [AccountApplication] = []

			do {
				try await session?.perform([.applications]) { message in
					if case .application(let application) = message, applications.count < Self.maximumCount {
						applications.append(application)
					}
				}

				guard !Task.isCancelled else { return }

				list = applications
				arrivals.forEach(add)
				selection.formIntersection(list.map(\.id))
			} catch {
				guard !Task.isCancelled else { return }

				isLoaded = false
				show(error)
			}

			isLoading = false
		}
	}

	/// Somebody has applied just now.
	func receive(_ application: AccountApplication) {
		guard session?.canDecideApplications == true else { return }

		if isLoading, arrivals.count < Self.maximumCount {
			arrivals.append(application)
		}

		add(application)
		session?.report(.page, String(localized: "\(application.login) wants an account."), .applications)
	}

	private func add(_ application: AccountApplication) {
		list.removeAll { $0.id == application.id }

		if list.count < Self.maximumCount {
			list.append(application)
		}
	}

	func decide(_ applications: [AccountApplication], isApproved: Bool) {
		guard canList, !applications.isEmpty else { return }

		Task {
			do {
				// Somebody else may have decided already.
				try await session?.perform(applications.map { .decide(login: $0.login, isApproved: isApproved) }, ignoring: .notFound)
			} catch {
				show(error)
			}

			load()
		}
	}

	private func show(_ error: any Error) {
		// The page itself shows that the connection is lost.
		if !(error is LinkError) {
			alerts.show(error, of: session?.name)
		}
	}
}
