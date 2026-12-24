/// Commands of which each is answered before the next one, and what waits for the end of the answers.
@MainActor
final class Exchange {
	private let handler: (ServerMessage) -> Void
	private let commands: [Command]
	private let ignoredError: ServerError.Code?
	private var answerCount = 0
	private var errors: [ServerError] = []
	private var continuation: CheckedContinuation<Void, any Error>?

	init(_ commands: [Command], ignoring ignoredError: ServerError.Code?, receive: @escaping (ServerMessage) -> Void) {
		self.commands = commands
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

	/// Takes out the failures that belong to none of the commands: all of them have got an answer of their own, or can't fail like this.
	func takeStrayFailures() -> [ServerError] {
		let failures = errors.filter { $0.code == .commandFailed }
		let count = if commands.allSatisfy({ $0.answer == .otherErrors }) {
			failures.count
		} else if commands.allSatisfy({ $0.answer == .always }) {
			min(max(answerCount + errors.count - commands.count, 0), failures.count)
		} else {
			0
		}

		for _ in 0..<count {
			errors.remove(at: errors.lastIndex { $0.code == .commandFailed } ?? 0)
		}

		return failures.suffix(count)
	}

	/// Whether there is a failure that may be about something else than the commands.
	var hasDoubtfulFailure: Bool {
		errors.contains { $0.code == .commandFailed } && commands.contains { $0.answer == .failure }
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
