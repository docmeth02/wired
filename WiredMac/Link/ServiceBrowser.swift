import Foundation

/// A server that announces itself on the local network.
struct LocalServer: Hashable, Identifiable, Sendable {
	var name: String
	var domain: String

	var id: Self { self }
}

/// Finds servers on the local network.
@MainActor
protocol ServiceBrowser {
	/// All servers that are there, whenever one comes or goes, until the task ends.
	func servers() -> AsyncStream<[LocalServer]>
	func address(of server: LocalServer) async throws -> ServerAddress
}

struct BonjourBrowser: ServiceBrowser {
	private static let type = "_wired._tcp."
	private static let timeout: TimeInterval = 10

	func servers() -> AsyncStream<[LocalServer]> {
		let (stream, continuation) = AsyncStream<[LocalServer]>.makeStream(bufferingPolicy: .bufferingNewest(1))
		let search = Search(continuation)

		continuation.onTermination = { _ in
			Task { @MainActor in search.stop() }
		}

		search.start(type: Self.type)

		return stream
	}

	func address(of server: LocalServer) async throws -> ServerAddress {
		let resolution = Resolution(NetService(domain: server.domain, type: Self.type, name: server.name))

		return try await withTaskCancellationHandler {
			try await resolution.address(timeout: Self.timeout)
		} onCancel: {
			Task { @MainActor in resolution.stop() }
		}
	}
}

/// Calls its delegate methods on the main thread, on which it was started.
@MainActor
private final class Search: NSObject, NetServiceBrowserDelegate {
	/// Anybody on the network can announce names.
	private static let maximumServers = 1000

	private let browser = NetServiceBrowser()
	private let continuation: AsyncStream<[LocalServer]>.Continuation
	private var servers: Set<LocalServer> = []

	init(_ continuation: AsyncStream<[LocalServer]>.Continuation) {
		self.continuation = continuation
	}

	func start(type: String) {
		browser.delegate = self
		browser.searchForServices(ofType: type, inDomain: "")
	}

	func stop() {
		browser.stop()
	}

	nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
		change(LocalServer(name: service.name, domain: service.domain), isThere: true, moreComing: moreComing)
	}

	nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
		change(LocalServer(name: service.name, domain: service.domain), isThere: false, moreComing: moreComing)
	}

	private nonisolated func change(_ server: LocalServer, isThere: Bool, moreComing: Bool) {
		MainActor.assumeIsolated {
			if !isThere {
				servers.remove(server)
			} else if servers.count < Self.maximumServers {
				servers.insert(server)
			}

			if !moreComing {
				continuation.yield(Array(servers))
			}
		}
	}
}

@MainActor
final class Resolution: NSObject, NetServiceDelegate {
	private let service: NetService
	private var continuation: CheckedContinuation<ServerAddress, any Error>?
	private var timer: Task<Void, Never>?

	init(_ service: NetService) {
		self.service = service
	}

	func address(timeout: TimeInterval) async throws -> ServerAddress {
		try Task.checkCancellation()

		return try await withCheckedThrowingContinuation { continuation in
			self.continuation = continuation
			service.delegate = self
			service.resolve(withTimeout: timeout)

			// The service should tell this itself, but nothing else would end the attempt.
			timer = Task {
				if (try? await Task.sleep(for: .seconds(timeout + 1))) != nil {
					service.stop()
					fail()
				}
			}
		}
	}

	func stop() {
		service.stop()
		end(with: .failure(CancellationError()))
	}

	nonisolated func netServiceDidResolveAddress(_ service: NetService) {
		let host = service.hostName
		let port = service.port

		MainActor.assumeIsolated {
			// The name ends with the dot of the root domain.
			if let host, let address = ServerAddress("\(host.trimmingCharacters(in: ["."])):\(port)") {
				end(with: .success(address))
			} else {
				fail()
			}

			self.service.stop()
		}
	}

	nonisolated func netService(_ service: NetService, didNotResolve errorDict: [String: NSNumber]) {
		MainActor.assumeIsolated { fail() }
	}

	nonisolated func netServiceDidStop(_ service: NetService) {
		MainActor.assumeIsolated { fail() }
	}

	private func fail() {
		end(with: .failure(LinkError.notConnected(String(localized: "The server could not be found on the network."))))
	}

	private func end(with result: Result<ServerAddress, any Error>) {
		timer?.cancel()
		continuation?.resume(with: result)
		continuation = nil
	}
}
