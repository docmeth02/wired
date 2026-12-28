/// What was typed in a chat before, to use it again.
struct InputHistory {
	private var entries: [FormattedText] = []
	private var position = 0
	/// What was in the field before going back.
	private var draft = FormattedText()

	mutating func append(_ text: FormattedText) {
		if text != entries.last {
			entries.append(text)
		}

		position = entries.count
	}

	/// Keeps a text that is taken out of the field without being sent, unless it is the entry that is shown.
	mutating func keep(_ text: FormattedText) {
		if text == shown {
			position = entries.count
		} else {
			append(text)
		}
	}

	/// The entry that is shown, or `nil` at the end.
	var shown: FormattedText? {
		position < entries.count ? entries[position] : nil
	}

	var hasPrevious: Bool { position > 0 }

	/// The entry before the one that is shown, or `nil` at the start.
	mutating func previous(current: FormattedText) -> FormattedText? {
		guard hasPrevious else { return nil }

		if position == entries.count {
			draft = current
		}

		position -= 1

		return entries[position]
	}

	/// The entry after the one that is shown, or `nil` at the end.
	mutating func next() -> FormattedText? {
		guard position < entries.count else { return nil }

		position += 1

		return position < entries.count ? entries[position] : draft
	}
}
