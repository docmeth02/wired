import Foundation

extension Date {
	/// "Today, 10:58 AM", or the date of another day with its time.
	var relativeDescription: String { relativeDescription(in: .standalone) }

	/// The same for the middle of a sentence, where some languages write "today".
	func relativeDescription(in context: Formatter.Context) -> String {
		let formatter = DateFormatter()

		formatter.dateStyle = .medium
		formatter.timeStyle = .short
		formatter.doesRelativeDateFormatting = true
		formatter.formattingContext = context

		return formatter.string(from: self)
	}

	/// "10:58 AM"
	var timeDescription: String {
		DateFormatter.localizedString(from: self, dateStyle: .none, timeStyle: .short)
	}

	/// "Dec 25, 2026 at 10:58 AM", also for today.
	var fullDescription: String {
		DateFormatter.localizedString(from: self, dateStyle: .medium, timeStyle: .short)
	}

	/// The time since this date, such as "1:03" or "2 days, 4 hr".
	var elapsedTime: String { elapsedTime(at: .now) }

	func elapsedTime(at date: Date) -> String {
		let elapsed = Duration.seconds(max(0, date.timeIntervalSince(self).rounded()))

		if elapsed < .seconds(3600) {
			return elapsed.formatted(.time(pattern: .minuteSecond))
		} else if elapsed < .seconds(24 * 3600) {
			return elapsed.formatted(.time(pattern: .hourMinuteSecond))
		} else {
			return elapsed.formatted(.units(allowed: [.days, .hours], width: .abbreviated))
		}
	}
}

extension UInt64 {
	/// "14.7 MB"
	var byteDescription: String {
		Int64(clamping: self).formatted(.byteCount(style: .file, spellsOutZero: false))
	}
}

extension Double {
	/// Bytes per second.
	var speedDescription: String {
		"\((UInt64(exactly: rounded()) ?? 0).byteDescription)/s"
	}
}

extension [String] {
	/// "3 items, 2 KB", with what separates phrases in the language of the user.
	var joinedPhrases: String {
		joined(separator: String(localized: ", "))
	}
}

extension String {
	/// A long fingerprint. The system would add a hyphen where it breaks the line.
	var inTwoLines: String {
		let half = index(startIndex, offsetBy: count / 2)

		return "\(self[..<half])\n\(self[half...])"
	}
}
