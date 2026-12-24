import Foundation

/// Runs blocking work in a thread of its own. If the task is cancelled, this returns at once and drops the result.
func runInThread<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
	let results = AsyncThrowingStream<Result, any Error> { continuation in
		Thread.detachNewThread {
			do {
				continuation.yield(try work())
				continuation.finish()
			} catch {
				continuation.finish(throwing: error)
			}
		}
	}

	for try await result in results {
		return result
	}

	throw CancellationError()
}

/// Like `runInThread`, but this only returns when the work has ended, also if the task is cancelled. `onCancel` ends
/// work that takes long.
func runInThread<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result,
	onCancel: @escaping @Sendable () -> Void) async throws -> Result {
	try await withTaskCancellationHandler {
		try await withCheckedThrowingContinuation { continuation in
			Thread.detachNewThread {
				continuation.resume(with: Swift.Result(catching: work))
			}
		}
	} onCancel: {
		onCancel()
	}
}
