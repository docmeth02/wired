import Foundation

/// What a tracker says about its servers.
struct TrackerListing: Sendable {
	private static let maximumServers = 10_000
	private static let maximumCategories = 1000

	/// The paths of the categories, for example "Regional/Europe".
	private(set) var categories: [String] = []
	private(set) var servers: [TrackedServer] = []
	/// Whether the tracker has more, or did not come to the end in time.
	private(set) var isIncomplete = false

	/// Asks a tracker. If the task is cancelled, the connection is closed.
	init(from address: ServerAddress, certificates: CertificateStore, timeLimit: Duration = .seconds(30)) async throws {
		let link = try await Link.open(address, certificates: certificates)
		let timer = Task {
			try await Task.sleep(for: timeLimit)
			link.close()
		}

		defer {
			timer.cancel()
			link.close()
		}

		link.send(.hello)

		for try await messages in link.messages {
			for message in messages {
				if try receive(message, over: link) { return }
			}
		}

		try Task.checkCancellation()

		guard !servers.isEmpty else { throw LinkError.trackerNotAnswered }

		isIncomplete = true
	}

	/// Returns whether this was all.
	private mutating func receive(_ message: ServerMessage, over link: Link) throws -> Bool {
		switch message {
		case .serverInfo:
			link.send(.client(version: Login.clientVersion))
			link.send(.trackerCategories)
			link.send(.trackerServers)

		case .trackerCategory(let category):
			if categories.count < Self.maximumCategories, !category.isEmpty {
				categories.append(String(category.prefix(200)))
			}

		case .trackedServer(let server):
			guard servers.count < Self.maximumServers else {
				isIncomplete = true

				return true
			}

			servers.append(server.shortened)

		case .trackedServersCompleted:
			return true

		case .error(let error) where error.code != .commandFailed:
			throw error

		// A tracker without a list of categories still has servers.
		default:
			break
		}

		return false
	}
}

private extension TrackedServer {
	/// Nobody reads more in a list, but it would have to be measured and drawn.
	var shortened: Self {
		var server = self

		server.category = String(category.prefix(200))
		server.name = String(name.prefix(200))
		server.description = String(description.prefix(500))

		return server
	}
}
