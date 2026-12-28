import Foundation

/// Something beyond Wired 1.1 that a client and a server can agree to use, by its name in the protocol.
enum Capability: String, CaseIterable, Sendable {
	/// What users may do is told by the names of their rights.
	case rights
	/// The server tells which request a transfer belongs to, and how it has ended.
	case transfers
	/// The public chat is stored in numbered entries, and the server remembers how far a user has read.
	case entries
	/// Entries can be edited and deleted.
	case change
	/// Text can have formatting. This needs the entries.
	case style
	/// Users can create an account with a code or without, and change their password.
	case account
	/// Users can page those who run the server.
	case page
	/// There are boards with topics and replies. This needs the entries.
	case boards
	/// Members have a profile, and the server lists the last logins.
	case profile
	/// The server lists the files that are new since a time.
	case files
	/// Messages and entries can have pictures. This needs the entries.
	case pictures
	/// Users with the right can change the settings of the server.
	case settings
	/// Users with the privileges see what all others are doing, and the bans.
	case monitor
	/// Users with the right see what others did to the server or to somebody.
	case events

	/// The highest version that this client implements.
	var version: Int {
		switch self {
		// From version 2 on, there are reactions and replies in the chat.
		case .change, .account: 2
		case .rights, .transfers, .entries, .style, .page, .boards, .profile, .files, .pictures, .settings, .monitor, .events: 1
		}
	}
}

/// How somebody without an account can get one, by its name in the protocol.
enum RegistrationMode: String, Sendable {
	case off
	/// An invitation code is needed.
	case invite
	/// Somebody has to approve it, unless there is a code.
	case approval
	case open
}

/// What this client and a server for Wired 1.2 have agreed on. Without it, both use Wired 1.1.
struct Agreement: Equatable, Sendable {
	/// What the server says about itself, which can change later.
	struct Parameters: Equatable, Sendable {
		/// More would let a server fill the memory.
		private static let maximumTextLength = 1024 * 1024

		var protocolVersion: String
		/// The most bytes of a command with its end. The server disconnects who sends more.
		var commandLength: Int
		/// The most bytes of a text.
		var textLength: Int
		/// Another one after the stored data was replaced, whose numbers then begin again.
		var store: String
		/// The seconds for which the public chat is stored at most, or 0 if it is not.
		var historyDuration: Int
		/// The seconds in which users can change what they have said, or 0 if they can't.
		var editDuration: Int
		/// How many seconds the clock of the server was ahead when it said this.
		var clockDifference: Double
		/// The most lines of what is said at once.
		var lineCount: Int
		/// The most parts of a text with formatting.
		var styleCount: Int
		/// How many different reactions an entry can have.
		var reactionCount: Int
		var registration: RegistrationMode
		/// The most bytes of the picture in a profile.
		var imageSize: Int
		/// The most pictures in a message, or 0 if the server takes none now.
		var pictureCount: Int
		/// The most bytes of such a picture.
		var pictureSize: Int

		/// The most bytes of a message with attributes.
		var messageLength: Int { textLength + 64 * 1024 }

		init(_ string: String) {
			let values = Attributes(string.split(separator: " ").map(String.init))

			protocolVersion = (values["protocol"] ?? "1.2").printableLine
			commandLength = max(values.number("command") ?? 0, 256 * 1024)
			textLength = min(max(values.number("text") ?? 0, 64 * 1024), Self.maximumTextLength)
			store = values["store"] ?? ""
			historyDuration = values.number("history") ?? 0
			editDuration = values.number("edit") ?? 0
			clockDifference = values.date("time")?.timeIntervalSinceNow ?? 0
			lineCount = max(values.number("lines") ?? 1, 1)
			styleCount = values.number("styles") ?? 256
			reactionCount = min(values.number("reactions") ?? 12, Reaction.maximumCount)
			imageSize = min(values.number("image-size") ?? 0, 48 * 1024)
			pictureCount = min(values.number("pictures") ?? 0, Picture.maximumCount)
			pictureSize = values.number("picture-size") ?? 0
			registration = values["register"].flatMap { RegistrationMode(rawValue: $0) } ?? .off
		}
	}

	/// How the offer and the answer begin. The mark of the draft is left out as soon as the protocol is final.
	private static let heading = ["x1", "draft=1"]

	/// What the client sends when it introduces itself.
	static let offer = (heading + Capability.allCases.map { "\($0.rawValue)=\($0.version)" }).joined(separator: " ")

	/// What can be used, with the version that both know.
	private let versions: [Capability: Int]
	var parameters: Parameters

	/// Reads the answer of a server. Returns `nil` if it follows another draft or framework, which this client must not use.
	init?(_ answer: String, parameters: String) {
		let items = answer.split(separator: " ").map(String.init)
		let rest = items.dropFirst(Self.heading.count)

		guard items.starts(with: Self.heading), !rest.contains(where: \.isDraftMark) else { return nil }

		let attributes = Attributes(rest, isValid: \.isNumber)

		var versions = Capability.allCases.reduce(into: [:]) { versions, capability in
			versions[capability] = attributes.number(capability.rawValue).flatMap { (1...capability.version).contains($0) ? $0 : nil }
		}

		if versions[.entries] == nil {
			(versions[.style], versions[.boards], versions[.pictures]) = (nil, nil, nil)
		}

		self.versions = versions
		self.parameters = Parameters(parameters)
	}

	var capabilities: Set<Capability> { Set(versions.keys) }

	func has(_ capability: Capability, version: Int = 1) -> Bool {
		versions[capability].map { $0 >= version } == true
	}
}

private extension String {
	var isDraftMark: Bool {
		self == "draft" || utf8.starts(with: "draft=".utf8)
	}
}
