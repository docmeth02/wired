/// Commands of which each is answered before the next one, and what waits for the end of the answers.
@MainActor
final class Exchange {
	private let handler: (ServerMessage) -> Void
	private let commandCount: Int
	private let ignoredError: ServerError.Code?
	private var answerCount = 0
	private var errors: [ServerError] = []
	private var continuation: CheckedContinuation<Void, any Error>?

	init(commandCount: Int, ignoring ignoredError: ServerError.Code?, receive: @escaping (ServerMessage) -> Void) {
		self.commandCount = commandCount
		self.ignoredError = ignoredError
		handler = receive
	}

	func start(_ continuation: CheckedContinuation<Void, any Error>) {
		self.continuation = continuation
	}

	func receive(_ message: ServerMessage) {
		if message.endsAnswer {
			answerCount += 1
		}

		handler(message)
	}

	func receive(_ error: ServerError) {
		errors.append(error)
	}

	/// Takes out a failure that belongs to none of the commands, as all of them have got an answer of their own.
	func takeStrayFailure() -> ServerError? {
		guard answerCount + errors.count > commandCount, let index = errors.lastIndex(where: { $0.code == .commandFailed }) else { return nil }

		return errors.remove(at: index)
	}

	/// Throws the first error at the caller, if there was one.
	func finish() {
		end(with: errors.first { $0.code != ignoredError || ignoredError == nil }.map(Result.failure) ?? .success(()))
	}

	func fail(with error: any Error) {
		end(with: .failure(error))
	}

	private func end(with result: Result<Void, any Error>) {
		continuation?.resume(with: result)
		continuation = nil
	}
}

private extension ServerMessage {
	/// Whether this is all that a command gets as its answer, or the end of it.
	var endsAnswer: Bool {
		switch self {
		case .filesCompleted, .fileInfo, .searchCompleted, .userAccount, .groupAccount, .userAccountsCompleted, .groupAccountsCompleted: true
		default: false
		}
	}
}
