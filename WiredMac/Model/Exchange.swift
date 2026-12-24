/// Commands whose replies somebody waits for.
@MainActor
final class Exchange {
	let receive: (ServerMessage) -> Void
	/// Whether this asks for a transfer, which is the usual reason for a command to fail.
	let isTransferRequest: Bool

	private let ignoredError: ServerError.Code?
	private var error: ServerError?
	private var continuation: CheckedContinuation<Void, any Error>?

	init(ignoring ignoredError: ServerError.Code?, isTransferRequest: Bool, receive: @escaping (ServerMessage) -> Void) {
		self.ignoredError = ignoredError
		self.isTransferRequest = isTransferRequest
		self.receive = receive
	}

	func start(_ continuation: CheckedContinuation<Void, any Error>) {
		self.continuation = continuation
	}

	/// Remembers the first error, for the end of the replies.
	func receive(_ error: ServerError) {
		if self.error == nil, error.code != ignoredError || ignoredError == nil {
			self.error = error
		}
	}

	func finish() {
		end(with: error.map(Result.failure) ?? .success(()))
	}

	func fail(with error: any Error) {
		end(with: .failure(error))
	}

	private func end(with result: Result<Void, any Error>) {
		continuation?.resume(with: result)
		continuation = nil
	}
}
