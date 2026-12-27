import Foundation
import Observation

/// The invitation codes of a server that can still be used, as far as the user may see them.
@MainActor @Observable
final class InvitationCodes {
	/// More are not shown.
	private static let maximumCodes = 1000
	/// The server allows about as many for each account.
	static let maximumNewCodes = 20
	/// In bytes.
	static let maximumNoteLength = 200

	private(set) var list: [InvitationCode] = []
	private(set) var isLoading = false
	private(set) var isCreating = false
	var selection: Set<InvitationCode.ID> = []
	/// What the user has to confirm before it is deleted.
	var deletion: [InvitationCode]?

	/// The codes themselves, which the server tells only once.
	private var secrets: [InvitationCode.ID: String] = [:]

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var isLoaded = false
	@ObservationIgnored private var loading: Task<Void, Never>?

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.canSeeCodes } == true
	}

	/// While registration is off, a code would be of no use, and the server refuses to create one.
	var canCreate: Bool {
		session.map { $0.isConnected && $0.has(.invite) && $0.agreement?.registration != .off } == true && canList
	}

	func canDelete(_ codes: [InvitationCode]) -> Bool {
		guard let session, canList, !codes.isEmpty else { return false }

		return session.has(.approveAccounts) || codes.allSatisfy { $0.creator == session.login }
	}

	var selectedCodes: [InvitationCode] {
		list.filter { selection.contains($0.id) }
	}

	/// The code itself, if it was created since the connection to the server began.
	func secret(of code: InvitationCode) -> String? {
		secrets[code.id]
	}

	func connectionBegan() {
		isLoaded = false
	}

	/// The user may see other codes now, or none.
	func rightsChanged() {
		if canList {
			if isLoaded {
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

	func loadIfNeeded() {
		if !isLoaded {
			load()
		}
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		isLoaded = true
		isLoading = true
		loading?.cancel()
		loading = Task {
			var codes: [InvitationCode] = []

			do {
				try await session?.perform([.codes]) { message in
					if case .invitationCode(let code) = message, codes.count < Self.maximumCodes {
						codes.append(code)
					}
				}

				guard !Task.isCancelled else { return }

				list = codes.sorted { $0.id > $1.id }
				selection.formIntersection(list.map(\.id))
			} catch {
				guard !Task.isCancelled else { return }

				isLoaded = false
				show(error)
			}

			isLoading = false
		}
	}

	/// Creates codes one after the other until the server refuses one. Returns those that it has created, and why it has
	/// not created the others.
	func create(count: Int, validFor duration: Duration?, note: String) async -> (codes: [InvitationCode], error: (any Error)?) {
		guard canCreate, !isCreating else { return ([], nil) }

		isCreating = true

		defer {
			isCreating = false
			load()
		}

		var created: [InvitationCode] = []
		let expires = duration.flatMap { session?.serverDate(after: $0) }

		do {
			for _ in 0..<min(count, Self.maximumNewCodes) {
				try await session?.perform([.createCode(expires: expires, note: note)]) { [weak self] message in
					if case .invitationCode(let code) = message, let secret = code.code {
						self?.secrets[code.id] = secret
						created.append(code)
					}
				}
			}

			return (created, nil)
		} catch {
			return (created, error)
		}
	}

	func delete(_ codes: [InvitationCode]) {
		guard canDelete(codes) else { return }

		Task {
			do {
				// One that was used or has expired meanwhile is gone anyway.
				try await session?.perform(codes.map { .deleteCode($0.id) }, ignoring: .notFound)
			} catch {
				show(error)
			}

			load()
		}
	}

	/// Why the server has refused to create a code.
	static func explain(_ error: any Error) -> String {
		switch (error as? ServerError)?.code {
		case .tooManyRequests: String(localized: "You have too many valid codes, or have created too many of them today.")
		case .contentRefused: String(localized: "The server does not accept the note or how long the code is valid.")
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
