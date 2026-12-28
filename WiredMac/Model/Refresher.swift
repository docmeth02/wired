/// Does something again and again, as long as a page can be seen.
@MainActor
final class Refresher {
	/// What to wait for if a server doesn't say it.
	private static let retryDelay: UInt32 = 10

	private var work: Task<Void, Never>?

	/// Begins anew. The step returns how long to wait until the next one, or `nil` if there is none.
	func start(after delay: Duration = .zero, _ step: @escaping () async -> Duration?) {
		stop()
		work = Task {
			var delay: Duration? = delay

			while let wait = delay {
				guard (try? await Task.sleep(for: wait)) != nil else { return }

				delay = await step()
			}
		}
	}

	func stop() {
		work?.cancel()
		work = nil
	}

	/// How long the server wants to be left alone, or `nil` for another error.
	static func delay(after error: any Error) -> Duration? {
		guard let error = error as? ServerError, error.code == .tooManyRequests else { return nil }

		return .seconds(max(error.retryDelay ?? retryDelay, 1))
	}
}
