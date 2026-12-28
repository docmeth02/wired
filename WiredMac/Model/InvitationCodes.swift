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
	@ObservationIgnored private var loading: Task<Void, Never>?
	/// Whether the list was loaded with the codes of everybody, or `nil` if it was not loaded.
	@ObservationIgnored private var hasLoadedAll: Bool?
	/// The data of the server, which the numbers belong to.
	@ObservationIgnored private var store: String?

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var canList: Bool {
		session.map { $0.isConnected && $0.canSeeCodes } == true
	}

	/// Why the user can't create codes, although the list can be seen.
	enum Obstacle {
		case missingRight
		/// A code would be of no use, and the server refuses to create one.
		case registrationIsOff
	}

	var obstacle: Obstacle? {
		guard canList, let session else { return nil }
		guard session.has(.invite) else { return .missingRight }

		return session.agreement?.registration == .off ? .registrationIsOff : nil
	}

	var canCreate: Bool {
		canList && obstacle == nil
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

	/// Whether others can't use the address with which the user is connected.
	var hasLocalAddress: Bool {
		session?.address.isLocal == true
	}

	static var addressHint: String {
		String(localized: "Others can't reach the server with the address that you use. Put the right one into the invitation before you send it.")
	}

	/// What the user can send to others, for each code that is known.
	func invitations(with codes: [InvitationCode]) -> String {
		guard let session else { return "" }

		let name = session.serverInfo.name

		return codes.compactMap { code in
			(code.code ?? secret(of: code)).map {
				Invitation(address: session.address, code: $0).text(serverName: name.isEmpty ? ServerNames.factoryName : name, expires: code.expires)
			}
		}.joined(separator: "\n\n--------------------\n\n")
	}

	func connectionBegan(store: String?) {
		hasLoadedAll = nil

		// The numbers mean something else now.
		if store != self.store {
			forget()
			secrets = [:]
			self.store = store
		}
	}

	/// The answer to a request that is on its way is not wanted any more either.
	private func forget() {
		loading?.cancel()
		(hasLoadedAll, isLoading) = (nil, false)
		(list, selection, deletion) = ([], [], nil)
	}

	/// The user may see other codes now, or none. Nothing is loaded if they are the same, or while the user is idle, because
	/// the command for it makes the user active for the server.
	func rightsChanged() {
		if canList {
			if hasLoadedAll != session?.has(.approveAccounts), session?.isIdle != true {
				load()
			}
		} else {
			forget()
		}
	}

	/// Loads the list. Another call begins anew.
	func load() {
		guard canList else { return }

		hasLoadedAll = session?.has(.approveAccounts)
		isLoading = true
		loading?.cancel()
		loading = Task {
			var codes: [InvitationCode] = []

			do {
				try await session?.perform([.codes]) { message in
					if case .invitationCode(let code) = message {
						// The latest come last.
						codes.append(code)
						codes.removeFirst(max(codes.count - Self.maximumCodes, 0))
					}
				}

				guard !Task.isCancelled else { return }

				list = codes.sorted { $0.id > $1.id }
				selection.formIntersection(list.map(\.id))
			} catch {
				guard !Task.isCancelled else { return }

				hasLoadedAll = nil
				show(error)
			}

			isLoading = false
		}
	}

	/// Creates codes one after the other until the server refuses one. Returns those that it has created, and why it has
	/// not created the others.
	func create(count: Int, validFor duration: Duration?, note: String) async -> (codes: [InvitationCode], error: (any Error)?) {
		guard !isCreating else { return ([], nil) }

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

	/// Why the server has not created a code, although it has created some of them if `isPartial`.
	static func explain(_ error: any Error, isPartial: Bool = false) -> String {
		if error is LinkError {
			return String(localized: "The connection was lost before the server answered. It may have created a code that nobody knows.")
		}

		let reason = switch (error as? ServerError)?.code {
		case .tooManyRequests where (error as? ServerError)?.retryDelay == nil:
			String(localized: "You have too many valid codes. Delete some that nobody needs any more.")
		case .permissionDenied: String(localized: "New accounts would have more rights than you, so you can't create codes.")
		case .contentRefused: String(localized: "The server does not accept the note or how long the code is valid.")
		default: error.reasonOrTitle
		}

		return isPartial ? String(localized: "The server has not created the other codes: \(reason)") : reason
	}

	private func show(_ error: any Error) {
		// The page itself shows that the connection is lost.
		if !(error is LinkError) {
			alerts.show(error, of: session?.name)
		}
	}
}
