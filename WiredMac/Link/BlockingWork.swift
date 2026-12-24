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
