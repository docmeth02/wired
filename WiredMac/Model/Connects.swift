import Foundation
import Observation

/// Who has logged in to a server lately, as far as the server tells it.
@MainActor @Observable
final class Connects {
	/// A login, by its place in the list of the server.
	struct Row: Identifiable {
		let id: Int
		let connect: Connect
	}

	/// The most that a server lists.
	private static let maximumCount = 200

	/// The latest one first.
	private(set) var list: [Row] = []
	private(set) var isLoading = false
	var searchText = ""
	var selection: Row.ID?

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var loading: Task<Void, Never>?

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.canSeeConnects } == true
	}

	/// The logins whose nick or login has the text that is searched.
	var found: [Row] {
		let text = searchText.trimmingCharacters(in: .whitespaces)

		return text.isEmpty ? list : list.filter { $0.connect.nick.localizedStandardContains(text) || $0.connect.login.localizedStandardContains(text) }
	}

	var selected: Connect? {
		list.first { $0.id == selection }?.connect
	}

	/// What was listed is not for a user who has lost the right.
	func rightsChanged() {
		guard !canList else { return }

		loading?.cancel()
		(isLoading, list, selection) = (false, [], nil)
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		isLoading = true
		loading?.cancel()
		loading = Task {
			var connects: [Connect] = []

			do {
				try await session?.perform([.connects(limit: Self.maximumCount)]) { message in
					if case .connect(let connect) = message, connects.count < Self.maximumCount {
						connects.append(connect)
					}
				}

				guard !Task.isCancelled else { return }

				list = connects.enumerated().map { Row(id: $0.offset, connect: $0.element) }
				selection = nil
			} catch {
				guard !Task.isCancelled else { return }

				// The page itself shows that the connection is lost.
				if !(error is LinkError) {
					alerts.show(error, of: session?.name)
				}
			}

			isLoading = false
		}
	}
}
