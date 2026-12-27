/// The pauses of somebody who asks again because an answer was already obsolete when it came. That happens now and then, but a
/// server could go on like this forever.
struct ObsoleteAnswers {
	private static let maximumDoublings = 8

	let delay: Duration
	private var count = 0

	init(delay: Duration) {
		self.delay = delay
	}

	/// The second time in a row, there is a pause, which then doubles each time.
	mutating func wait(after isObsolete: Bool) async throws {
		count = isObsolete ? count + 1 : 0

		if count > 1 {
			try await Task.sleep(for: delay * (1 << min(count - 2, Self.maximumDoublings)))
		}
	}
}
