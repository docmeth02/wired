import Foundation

/// Cuts what arrives from a server into messages, however it was split or joined on the way.
struct MessageSplitter {
	/// Longer messages are dropped, so that a server can't fill the memory.
	static let maximumLength = 128 * 1024

	/// The limit for this server, which may have announced longer texts.
	var maximumLength = Self.maximumLength

	private static let separator: UInt8 = 4

	private var incomplete = Data()
	private var isSkipping = false

	/// Returns the messages that are now complete, without their separators.
	mutating func append(_ data: Data) -> [Data] {
		var parts = data.split(separator: Self.separator, omittingEmptySubsequences: false)
		let rest = parts.removeLast()
		var messages: [Data] = []

		for part in parts {
			collect(part)

			if !isSkipping {
				messages.append(incomplete)
			}

			incomplete = Data()
			isSkipping = false
		}

		collect(rest)

		return messages
	}

	private mutating func collect(_ part: Data) {
		guard !isSkipping else { return }

		if incomplete.count + part.count > maximumLength {
			incomplete = Data()
			isSkipping = true
		} else {
			incomplete.append(part)
		}
	}
}
