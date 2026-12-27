import Foundation
import os

/// Tells work in another thread that nobody needs it any longer.
final class Cancellation: Sendable {
	private let isCancelled = OSAllocatedUnfairLock(initialState: false)

	func cancel() {
		isCancelled.withLock { $0 = true }
	}

	func check() throws {
		if isCancelled.withLock({ $0 }) {
			throw CancellationError()
		}
	}
}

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
		try Task.checkCancellation()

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

/// Runs work with many steps, which has to check before each of them whether it goes on.
func runInThread<Result: Sendable>(_ work: @escaping @Sendable (Cancellation) throws -> Result) async throws -> Result {
	let cancellation = Cancellation()

	return try await runInThread({ try work(cancellation) }, onCancel: cancellation.cancel)
}

extension Task {
	/// Waits for the end of this task. If the one that waits is cancelled, it goes on at once with an error.
	func waitUntilCancelled() async throws {
		let (end, continuation) = AsyncStream<Never>.makeStream()

		Task<Void, Never> {
			_ = await result
			continuation.finish()
		}

		for await _ in end {}

		try Task<Never, Never>.checkCancellation()
	}
}
