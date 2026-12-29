import Foundation

/// What can be typed in a chat.
enum ChatInput: Equatable {
	case say(FormattedText)
	case action(FormattedText)
	case execute(String)
	case nick(String)
	case status(String)
	case clear
	case topic(FormattedText)
	case broadcast(String)
	case ping
	case statistics
	/// A command that can't be carried out. It isn't said either, because it is probably a typing error.
	case invalid(reason: String)

	static let characterLimit = 4096

	private static let commands = ["/me", "/exec", "/nick", "/status", "/clear", "/topic", "/broadcast", "/ping", "/stats"]

	/// Text that begins with a slash is only said if it has two of them, the first of which is left out.
	init(_ input: FormattedText) {
		let text = input.string
		let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
		let argument = parts.count > 1 ? String(parts[1]) : ""
		let formattedArgument = input.dropFirst(bytes: text.utf8.count - argument.utf8.count)

		switch parts.first {
		case "/me" where !argument.isEmpty: self = .action(formattedArgument)
		case "/exec" where !argument.isEmpty: self = .execute(argument)
		case "/nick" where !argument.isEmpty, "/n" where !argument.isEmpty: self = .nick(argument)
		case "/status", "/s": self = .status(argument)
		case "/clear": self = .clear
		case "/topic": self = .topic(formattedArgument)
		case "/broadcast" where !argument.isEmpty: self = .broadcast(argument)
		case "/ping": self = .ping
		case "/stats": self = .statistics
		case "/me", "/exec", "/nick", "/n", "/broadcast": self = .invalid(reason: String(localized: "This command needs some text."))
		case _ where text.hasPrefix("//"): self = .say(input.dropFirst(bytes: 1))
		case let name? where name.hasPrefix("/") && name.count > 1:
			self = .invalid(reason: String(localized: "Unknown command. Type // to say something that begins with a slash."))
		default: self = .say(input)
		}
	}

	/// How a text has to be typed to be said or done.
	static func typed(_ text: FormattedText, isAction: Bool) -> FormattedText {
		isAction ? "/me " + text : text.string.hasPrefix("/") ? "/" + text : text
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
