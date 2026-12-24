import Foundation

/// What a tracker says about its servers.
struct TrackerListing: Sendable {
	private static let maximumServers = 10_000
	private static let maximumCategories = 1000
	private static let maximumBytes = 16_000_000

	/// The paths of the categories, for example "Regional/Europe".
	private(set) var categories: [String] = []
	private(set) var servers: [TrackedServer] = []
	/// Whether the tracker has more, or did not come to the end in time.
	private(set) var isIncomplete = false
	private var byteCount = 0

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
				categories.append(category.prefix(bytes: 500))
			}

		case .trackedServer(let server):
			let server = server.shortened

			byteCount += server.byteCount

			guard servers.count < Self.maximumServers, byteCount <= Self.maximumBytes else {
				isIncomplete = true

				return true
			}

			servers.append(server)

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

		server.category = category.prefix(bytes: 500)
		server.name = name.prefix(bytes: 500)
		server.description = description.prefix(bytes: 1500)

		// A part of an address would be another one.
		if url.utf8.count > 500 {
			server.url = ""
		}

		return server
	}

	var byteCount: Int {
		[category, url, name, description].reduce(0) { $0 + $1.utf8.count }
	}
}

private extension String {
	/// A single character can have any length, so counting characters is no limit.
	func prefix(bytes count: Int) -> String {
		guard let end = utf8.index(startIndex, offsetBy: count, limitedBy: endIndex) else { return self }

		// This leaves out a part of a scalar.
		return String(unicodeScalars[..<end])
	}
}
