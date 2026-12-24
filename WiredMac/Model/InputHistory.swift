/// What was typed in a chat before, to use it again.
struct InputHistory {
	private var entries: [String] = []
	private var position = 0
	/// What was in the field before going back.
	private var draft = ""

	mutating func append(_ text: String) {
		if text != entries.last {
			entries.append(text)
		}

		position = entries.count
	}

	/// The entry before the one that is shown, or `nil` at the start.
	mutating func previous(current: String) -> String? {
		guard position > 0 else { return nil }

		if position == entries.count {
			draft = current
		}

		position -= 1

		return entries[position]
	}

	/// The entry after the one that is shown, or `nil` at the end.
	mutating func next() -> String? {
		guard position < entries.count else { return nil }

		position += 1

		return position < entries.count ? entries[position] : draft
	}
}
