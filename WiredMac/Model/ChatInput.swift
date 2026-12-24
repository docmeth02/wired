import Foundation

/// What can be typed in a chat.
enum ChatInput: Equatable {
	case say(String)
	case action(String)
	case execute(String)
	case nick(String)
	case status(String)
	case clear
	case topic(String)
	case broadcast(String)
	case ping
	case statistics

	static let characterLimit = 4096

	private static let commands = ["/me", "/exec", "/nick", "/status", "/clear", "/topic", "/broadcast", "/ping", "/stats"]

	/// Text that is not a known command with what it needs is said.
	init(_ text: String) {
		let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
		let argument = parts.count > 1 ? String(parts[1]) : ""

		switch parts.first {
		case "/me" where !argument.isEmpty: self = .action(argument)
		case "/exec" where !argument.isEmpty: self = .execute(argument)
		case "/nick" where !argument.isEmpty, "/n" where !argument.isEmpty: self = .nick(argument)
		case "/status", "/s": self = .status(argument)
		case "/clear": self = .clear
		case "/topic": self = .topic(argument)
		case "/broadcast" where !argument.isEmpty: self = .broadcast(argument)
		case "/ping": self = .ping
		case "/stats": self = .statistics
		default: self = .say(text)
		}
	}

	/// Completes a nick or command as far as there is only one possibility.
	static func completion(of text: String, nicks: [String]) -> String? {
		func matches(in candidates: [String]) -> [String] {
			candidates.filter { $0.range(of: text, options: [.caseInsensitive, .anchored]) != nil }
		}

		let nicks = matches(in: nicks)
		let candidates = Set(nicks + matches(in: commands)).sorted()

		guard !text.isEmpty, let first = candidates.first else { return nil }

		if candidates.count == 1 {
			return first + (nicks.isEmpty ? " " : ": ")
		}

		return candidates.dropFirst().reduce(first) { $0.commonPrefix(with: $1, options: .caseInsensitive) }
	}
}
