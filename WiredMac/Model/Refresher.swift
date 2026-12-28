import Foundation
import Observation

/// Loads something again and again, as long as a page can be seen, and knows whether that still works.
@MainActor @Observable
final class Refresher {
	/// What to wait for if a server doesn't say it.
	private static let retryDelay: UInt32 = 10

	/// How long to wait after the first failure in a row, the second, and so on. The last one is for all others.
	@ObservationIgnored var failureDelays: [Duration] = [.seconds(10), .seconds(20), .seconds(40), .seconds(60)]
	/// Whether the last attempt has failed, so what the page shows may not be current.
	private(set) var hasFailed = false
	/// When the last attempt has worked.
	private(set) var lastSuccess: Date?
	@ObservationIgnored private var failures = 0
	@ObservationIgnored private var work: Task<Void, Never>?

	/// Begins anew. The step returns how long to wait until the next one, or `nil` if there is none. After an error it is
	/// done again later, but only the first in a row is told.
	func start(after delay: Duration = .zero, onFailure: @escaping (any Error) -> Void, _ step: @escaping () async throws -> Duration?) {
		stop()
		work = Task { [weak self] in
			var delay: Duration? = delay

			while let wait = delay {
				guard (try? await Task.sleep(for: wait)) != nil else { return }

				do {
					delay = try await step()

					guard !Task.isCancelled else { return }

					if delay != nil {
						self?.noteSuccess()
					}
				} catch {
					guard !Task.isCancelled else { return }

					delay = self?.delay(afterFailure: error, onFailure: onFailure)
				}
			}
		}
	}

	func stop() {
		work?.cancel()
		work = nil
	}

	/// The user wants to have it now, and to know if that fails.
	func forgetFailures() {
		failures = 0
	}

	/// Something else is to be loaded.
	func reset() {
		stop()
		(hasFailed, lastSuccess, failures) = (false, nil, 0)
	}

	private func noteSuccess() {
		(hasFailed, lastSuccess, failures) = (false, .now, 0)
	}

	private func delay(afterFailure error: any Error, onFailure: (any Error) -> Void) -> Duration? {
		// The page itself shows that the connection is lost, and another one begins anew.
		guard !(error is LinkError) else { return nil }

		hasFailed = true

		if let delay = Self.delay(after: error) { return delay }

		if failures == 0 {
			onFailure(error)
		}

		failures += 1

		// Only a new right helps, and the server tells about it.
		return (error as? ServerError)?.code == .permissionDenied ? nil : failureDelays[min(failures, failureDelays.count) - 1]
	}

	/// How long the server wants to be left alone, or `nil` for another error.
	static func delay(after error: any Error) -> Duration? {
		guard let error = error as? ServerError, error.code == .tooManyRequests else { return nil }

		return .seconds(max(error.retryDelay ?? retryDelay, 1))
	}
}
