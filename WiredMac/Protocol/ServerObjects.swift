import Foundation

typealias UserID = UInt32
typealias ChatID = UInt32
/// The number that the client gives to a command, to recognize its end.
typealias Tag = UInt32
/// The number of something that the server has stored. A later entry has a higher one.
typealias EntryID = Int64

struct ServerInfo: Equatable, Sendable {
	var version: String
	var protocolVersion: Double
	var name: String
	var description: String
	var started: Date?
	var fileCount: UInt64?
	var fileSize: UInt64?

	init(_ fields: Fields) {
		version = fields.line(0)
		protocolVersion = Double(fields[1]).flatMap { $0.isFinite ? $0 : nil } ?? 1.0
		name = fields.line(2)
		description = fields.line(3)
		started = fields.date(4)
		fileCount = fields.optionalNumber(5)
		fileSize = fields.optionalNumber(6)
	}
}

struct User: Equatable, Sendable {
	var id: UserID
	var isIdle: Bool
	var isAdmin: Bool
	var nick: String
	var login: String
	var address: String
	var host: String
	var status: String
	var icon: Icon?
	/// Whether the user has an account of their own, or shares one with other guests. Only servers for Wired 1.2 tell this.
	var isMember: Bool?
	/// Whether the client of the user uses more than Wired 1.1.
	var isExtended: Bool?

	/// The fields after the ID of the chat.
	init(_ fields: Fields) throws {
		id = try fields.number(1)
		isIdle = fields.flag(2)
		isAdmin = fields.flag(3)
		nick = fields.shortLine(5)
		login = fields.shortLine(6)
		address = fields.shortLine(7)
		host = fields.shortLine(8)
		status = fields.shortLine(9)
		icon = fields.icon(10)

		let attributes = fields.attributes(from: 11)

		isMember = attributes.flag("member")
		isExtended = attributes.flag("extended")
	}
}

struct UserChange: Equatable, Sendable {
	var id: UserID
	var isIdle: Bool
	var isAdmin: Bool
	var nick: String
	var status: String

	init(_ fields: Fields) throws {
		id = try fields.number(0)
		isIdle = fields.flag(1)
		isAdmin = fields.flag(2)
		nick = fields.shortLine(4)
		status = fields.shortLine(5)
	}
}

struct UserInfo: Equatable, Sendable {
	struct Transfer: Equatable, Sendable {
		var path: String
		var transferred: UInt64
		var size: UInt64
		var speed: UInt64
	}

	/// More transfers of a user are not shown.
	private static let maximumTransfers = 100

	var id: UserID
	var isIdle: Bool
	var isAdmin: Bool
	var nick: String
	var login: String
	var address: String
	var host: String
	var clientVersion: String
	var cipher: String
	var cipherBits: UInt32?
	var loginDate: Date?
	var idleDate: Date?
	var downloads: [Transfer]
	var uploads: [Transfer]
	var status: String

	var hasTransfers: Bool {
		!downloads.isEmpty || !uploads.isEmpty
	}

	init(_ fields: Fields) throws {
		id = try fields.number(0)
		isIdle = fields.flag(1)
		isAdmin = fields.flag(2)
		nick = fields.line(4)
		login = fields.line(5)
		address = fields.line(6)
		host = fields.line(7)
		clientVersion = fields.line(8)
		cipher = fields.line(9)
		cipherBits = fields.optionalNumber(10)
		loginDate = fields.date(11)
		idleDate = fields.date(12)
		downloads = Self.transfers(fields[13])
		uploads = Self.transfers(fields[14])
		status = fields.line(15)
	}

	/// Transfers are separated by GS, their fields by RS.
	private static func transfers(_ string: String) -> [Transfer] {
		string.split(separator: "\u{1D}", maxSplits: maximumTransfers).prefix(maximumTransfers).compactMap { transfer in
			let fields = transfer.split(separator: "\u{1E}", omittingEmptySubsequences: false)

			guard fields.count >= 4, let transferred = UInt64(fields[1]), let size = UInt64(fields[2]),
				let speed = UInt64(fields[3]) else { return nil }

			return Transfer(path: String(fields[0]).printableLine, transferred: transferred, size: size, speed: speed)
		}
	}
}

struct Topic: Equatable, Sendable {
	var nick: String
	var login: String
	var date: Date?
	var text: FormattedText
	/// The number under which it is stored in the public chat.
	var entryID: EntryID?
	/// Whether its author has an account of their own, if the server tells it.
	var isMember: Bool?

	/// The fields after the ID of the chat.
	init(_ fields: Fields) {
		nick = fields.line(1)
		login = fields.shortLine(2)
		date = fields.date(4)

		let attributes = fields.attributes(from: 6)

		text = fields.formattedText(5, attributes, isLine: true)
		entryID = attributes.entryID()
		isMember = attributes.flag("member")
	}
}

/// When a server for Wired 1.2 has received something, and its number if that was stored.
struct Stamp: Equatable, Sendable {
	var entryID: EntryID?
	var date: Date?
	/// The entry that this one answers.
	var answeredEntry: EntryID?

	init(entryID: EntryID? = nil, date: Date? = nil, answeredEntry: EntryID? = nil) {
		self.entryID = entryID
		self.date = date
		self.answeredEntry = answeredEntry
	}

	init(_ attributes: Attributes) {
		entryID = attributes.entryID()
		date = attributes.date("time")
		answeredEntry = attributes.entryID("reply")
	}
}

extension Attributes {
	func entryID(_ key: String = "id") -> EntryID? {
		number(key).flatMap { $0 > 0 ? $0 : nil }
	}
}

/// What entries belong to.
enum Place: Hashable, Sendable {
	case chat(ChatID)
	/// The topics of a board, each with its first entry.
	case board(EntryID)
	/// The replies in a topic, by its first entry.
	case topic(EntryID)

	init(_ string: String) throws {
		let digits = String(string.dropFirst())

		guard digits.isNumber, let number = EntryID(digits) else { throw MalformedMessage() }

		switch string.first {
		case "c":
			guard let id = ChatID(exactly: number) else { throw MalformedMessage() }

			self = .chat(id)
		case "b": self = .board(number)
		case "t": self = .topic(number)
		default: throw MalformedMessage()
		}
	}

	var string: String {
		switch self {
		case .chat(let id): "c\(id)"
		case .board(let id): "b\(id)"
		case .topic(let id): "t\(id)"
		}
	}
}

/// An emoji that users have given to an entry.
struct Reaction: Hashable, Sendable {
	/// More different ones are not shown.
	static let maximumCount = 100
	private static let maximumBytes = 64

	var emoji: String
	/// How many users have given it.
	var count: Int
	var isOwn: Bool

	/// Whether a text is a single emoji as Wired 1.2 describes it, also one that this system can't draw.
	static func isValid(_ emoji: String) -> Bool {
		let scalars = Array(emoji.unicodeScalars)

		guard emoji.utf8.count <= maximumBytes else { return false }

		if scalars.count == 2, scalars.allSatisfy(\.isRegionalIndicator) { return true }

		// A digit is only one on a key.
		if let first = scalars.first, first.isASCII {
			return first.properties.isEmoji && ["\u{20E3}", "\u{FE0F}\u{20E3}"].contains(String(emoji.unicodeScalars.dropFirst()))
		}

		// The flag of a part of a country.
		if scalars.count > 2, scalars[0] == "\u{1F3F4}", scalars.last == "\u{E007F}" {
			return scalars[1..<(scalars.count - 1)].allSatisfy(("\u{E0020}"..."\u{E007E}").contains)
		}

		return scalars.split(separator: "\u{200D}", omittingEmptySubsequences: false).allSatisfy { element in
			guard let symbol = element.first, symbol.isEmojiSymbol else { return false }

			return element.count == 1 || element.count == 2 && (element.last == "\u{FE0F}" || element.last?.isSkinTone == true && symbol.takesSkinTone)
		}
	}
}

private extension Unicode.Scalar {
	var isRegionalIndicator: Bool { ("\u{1F1E6}"..."\u{1F1FF}").contains(self) }
	var isSkinTone: Bool { ("\u{1F3FB}"..."\u{1F3FF}").contains(self) }

	/// Whether a later version of Unicode can have an emoji here.
	var isReservedForEmoji: Bool { ("\u{1F000}"..."\u{1FAFF}").contains(self) && properties.generalCategory == .unassigned }

	var isEmojiSymbol: Bool { properties.isEmoji && !isASCII && !isRegionalIndicator && !isSkinTone || isReservedForEmoji }
	var takesSkinTone: Bool { properties.isEmojiModifierBase || isReservedForEmoji }
}

/// Somebody has given an emoji to an entry, or taken it back.
struct ReactionChange: Equatable, Sendable {
	var entryID: EntryID
	var emoji: String
	var isAdded: Bool
	var nick: String
	var login: String
	/// How many users have given it after this.
	var count: Int

	init(_ fields: Fields) throws {
		guard let id = EntryID(fields[0]), id > 0, Reaction.isValid(fields[1]) else { throw MalformedMessage() }

		entryID = id
		emoji = fields[1]
		isAdded = fields.flag(2)
		nick = fields.shortLine(3)
		login = fields.shortLine(4)
		count = Int(try fields.number(5) as UInt32)
	}
}

extension [Reaction] {
	/// Reads the summary that a list of entries has. What this client can't show is left out.
	init(summary: String) {
		self = []

		for item in summary.split(separator: " ") where count < Reaction.maximumCount {
			let parts = item.split(separator: ":", omittingEmptySubsequences: false).map(String.init)

			guard parts.count >= 2, Reaction.isValid(parts[0]), parts[1].isNumber, let number = UInt32(parts[1]), number > 0,
				!contains(where: { $0.emoji == parts[0] }) else { continue }

			append(Reaction(emoji: parts[0], count: Int(number), isOwn: parts.count > 2 && parts[2] == "1"))
		}
	}

	/// `isOwn` tells whether the user has made the change. The server counts, because this client may not know all.
	mutating func apply(_ change: ReactionChange, isOwn: Bool) {
		guard let index = firstIndex(where: { $0.emoji == change.emoji }) else {
			if change.count > 0, count < Reaction.maximumCount {
				append(Reaction(emoji: change.emoji, count: change.count, isOwn: isOwn && change.isAdded))
			}

			return
		}

		guard change.count > 0 else {
			remove(at: index)

			return
		}

		self[index].count = change.count

		if isOwn {
			self[index].isOwn = change.isAdded
		}
	}
}

/// Something that the server has stored.
struct StoredEntry: Equatable, Identifiable, Sendable {
	enum Kind: String, Sendable {
		case said = "say", action = "me", topic, post
	}

	var place: Place
	var id: EntryID
	var kind: Kind
	var date: Date
	var nick: String
	var login: String
	var text: FormattedText
	var pictures: [Picture]
	var isMember: Bool?
	var isEdited: Bool
	/// Whether this only keeps the place of an entry that was deleted, since others have answered it.
	var isDeleted: Bool
	/// The entry that this one answers.
	var answeredEntry: EntryID?
	/// Only a list has them, and not the message about a change.
	var reactions: [Reaction]
	/// The title of a topic on a board, or an empty string.
	var title: String
	/// Only for a topic on a board, or when a reply was deleted.
	var topicState: TopicState?
	/// Only for a listed topic with replies.
	var latestReply: LatestReply?
	/// The board of a new reply.
	var board: EntryID?
	/// The unread entries of a topic. Only listed topics have it, and only for members.
	var unreadCount: Int?

	init(_ fields: Fields) throws {
		guard let id = EntryID(fields[1]), id > 0, let kind = Kind(rawValue: fields[2]), let date = fields.date(3) else { throw MalformedMessage() }

		let attributes = fields.attributes(from: 7)

		place = try Place(fields[0])
		self.id = id
		self.kind = kind
		self.date = date
		nick = fields.shortLine(4)
		login = fields.shortLine(5)
		text = fields.formattedText(6, attributes, isLine: kind == .topic)
		isMember = attributes.flag("member")
		isEdited = attributes["edited"] != nil
		isDeleted = attributes.flag("deleted") == true
		answeredEntry = attributes.entryID("reply")
		pictures = isDeleted ? [] : Picture.all(in: attributes)
		reactions = isDeleted ? [] : [Reaction](summary: attributes["reactions"] ?? "")
		title = (attributes["title"] ?? "").prefix(bytes: 1000).printableLine
		topicState = TopicState(attributes)
		latestReply = LatestReply(attributes)
		board = attributes.entryID("board")
		unreadCount = attributes.count("unread")
	}
}

/// What has become of a page to the sysop.
struct PageDelivery: Equatable, Sendable {
	var isStored: Bool
	/// Whether somebody who is not idle has received it.
	var isActive: Bool

	init(isStored: Bool, isActive: Bool) {
		self.isStored = isStored
		self.isActive = isActive
	}

	init?(_ attributes: Attributes) {
		guard let isStored = attributes.flag("stored") else { return nil }

		self.init(isStored: isStored, isActive: attributes.flag("active") == true)
	}
}

/// A page to the sysop, which the server keeps for all who run it until one of them deletes it.
struct StoredPage: Equatable, Identifiable, Sendable {
	/// Servers take much less.
	private static let maximumLength = 10_000

	var id: EntryID
	var date: Date
	var nick: String
	var login: String
	var text: String
	var isMember: Bool?

	/// One that has just come as a message.
	@MainActor
	init(id: EntryID, date: Date, sender: Person, text: String) {
		self.id = id
		self.date = date
		nick = sender.nick
		login = sender.login
		self.text = text.prefix(bytes: Self.maximumLength)
		isMember = sender.isMember
	}

	init(_ fields: Fields) throws {
		guard let id = EntryID(fields[0]), id > 0, let date = fields.date(1) else { throw MalformedMessage() }

		self.id = id
		self.date = date
		nick = fields.shortLine(2)
		login = fields.shortLine(3)
		text = fields[4].prefix(bytes: Self.maximumLength).printableText
		isMember = fields.attributes(from: 5).flag("member")
	}
}

/// What somebody has written who wants an account.
struct AccountApplication: Equatable, Identifiable, Sendable {
	private static let maximumTextLength = 8192

	var login: String
	var date: Date
	var text: String
	/// Only for those who may see addresses.
	var address: String?

	var id: String { login }

	init(_ fields: Fields) throws {
		guard !fields[0].isEmpty, let date = fields.date(1) else { throw MalformedMessage() }

		login = fields.shortLine(0)
		self.date = date
		text = fields[2].prefix(bytes: Self.maximumTextLength).printableText
		address = fields.attributes(from: 3)["ip"].map { $0.prefix(bytes: 64).printableLine }.flatMap { $0.isEmpty ? nil : $0 }
	}
}

/// A code with which one person can create an account.
struct InvitationCode: Equatable, Identifiable, Sendable {
	var id: EntryID
	var creator: String
	var created: Date
	var expires: Date
	var note: String
	/// Only known after the code was created.
	var code: String?

	init(_ fields: Fields) throws {
		guard let id = EntryID(fields[0]), id > 0, let created = fields.date(2), let expires = fields.date(3) else { throw MalformedMessage() }

		let attributes = fields.attributes(from: 4)

		self.id = id
		creator = fields.shortLine(1)
		self.created = created
		self.expires = expires
		note = (attributes["note"] ?? "").prefix(bytes: 1000).printableLine
		code = attributes["code"].flatMap(Self.normalized)
	}

	private static let length = 16
	private static let characters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

	/// The code that somebody means who has typed this, or `nil` if it can't be one.
	static func normalized(_ text: String) -> String? {
		let code = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }

		return code.count == length && code.allSatisfy(characters.contains) ? code : nil
	}

	/// The code in groups, which are easier to read. Whoever types it can leave out the spaces.
	static func grouped(_ code: String) -> String {
		stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }.joined(separator: " ")
	}
}

struct NewsPost: Equatable, Sendable {
	var nick: String
	var date: Date?
	var text: String

	init(_ fields: Fields) {
		nick = fields.line(0)
		date = fields.date(1)
		text = fields.text(2)
	}
}

/// A file or folder. The path is exactly what the server sent, because commands have to repeat it.
struct RemoteFile: Hashable, Sendable {
	/// No system has longer paths.
	private static let maximumPathLength = 4096

	enum Kind: UInt32, Sendable {
		case file, folder, uploads, dropBox
	}

	var path: String
	var kind: Kind
	/// The size of a file in bytes, or the number of items in a folder.
	var size: UInt64
	var created: Date?
	var modified: Date?

	init(_ fields: Fields) throws {
		guard RemotePath.isValid(fields[0]), fields[0].utf8.count <= Self.maximumPathLength, let kind = Kind(rawValue: try fields.number(1)) else { throw MalformedMessage() }

		path = fields[0]
		self.kind = kind
		size = try fields.number(2)
		created = fields.date(3)
		modified = fields.date(4)
	}
}

/// A file that is new on the server.
struct NewFile: Hashable, Sendable {
	/// Later files have higher ones.
	var number: UInt64
	/// When the server has found it, which is what makes it new.
	var found: Date
	var file: RemoteFile
}

struct TrackedServer: Equatable, Sendable {
	var category: String
	var url: String
	var name: String
	var userCount: UInt32?
	var speed: UInt32?
	var allowsGuests: Bool
	var allowsDownloads: Bool
	var fileCount: UInt64?
	var fileSize: UInt64?
	var description: String

	init(_ fields: Fields) {
		category = fields.line(0)
		url = fields.line(1)
		name = fields.line(2)
		userCount = fields.optionalNumber(3)
		speed = fields.optionalNumber(4)
		allowsGuests = fields.flag(5)
		allowsDownloads = fields.flag(6)
		fileCount = fields.optionalNumber(7)
		fileSize = fields.optionalNumber(8)
		description = fields.line(9)
	}
}

struct ServerError: Error, Equatable, Sendable {
	enum Code: Int, Sendable {
		case commandFailed = 500
		case commandNotRecognized = 501
		case commandNotImplemented = 502
		case syntaxError = 503
		case loginFailed = 510
		case banned = 511
		case clientNotFound = 512
		case accountNotFound = 513
		case accountExists = 514
		case cannotBeDisconnected = 515
		case permissionDenied = 516
		case fileNotFound = 520
		case fileExists = 521
		case checksumMismatch = 522
		case queueLimitExceeded = 523
		case notFound = 540
		case tooManyRequests = 541
		case contentRefused = 542
		case invalidInvitation = 543
		case registrationClosed = 544
		case waitingForApproval = 545
		case tooLate = 546
	}

	/// `nil` for a code that this client doesn't know.
	var code: Code?
	/// The words of the server. The result of a command has none.
	var text: String
	/// The seconds after which the command can be repeated, if the server has told them.
	var retryDelay: UInt32?
	/// The name of the setting that was refused.
	var setting: String?
	var file: ConfigurationFile?
}

extension ServerError {
	/// Reads the result of a command or transfer. Returns `nil` if it was successful.
	init?(result: String, attributes: Attributes) {
		guard result != "0" else { return nil }

		self.init(code: Int(result).flatMap(Code.init(rawValue:)), text: "", retryDelay: attributes.number("retry"),
			setting: attributes["setting"], file: attributes["file"].flatMap(ConfigurationFile.init))
	}
}

extension ServerError: LocalizedError {
	var errorDescription: String? {
		switch code {
		case .loginFailed: String(localized: "Login Failed")
		case .banned: String(localized: "Banned")
		case .clientNotFound: String(localized: "Client Not Found")
		case .accountNotFound: String(localized: "Account Not Found")
		case .accountExists: String(localized: "Account Exists")
		case .cannotBeDisconnected: String(localized: "Cannot Be Disconnected")
		case .permissionDenied: String(localized: "Permission Denied")
		case .fileNotFound: String(localized: "File or Folder Not Found")
		case .fileExists: String(localized: "File or Folder Exists")
		case .checksumMismatch: String(localized: "Checksum Mismatch")
		case .queueLimitExceeded: String(localized: "Queue Limit Exceeded")
		case .notFound: String(localized: "Not Found")
		case .tooManyRequests: String(localized: "Too Many Requests")
		case .contentRefused: String(localized: "Content Refused")
		case .invalidInvitation: String(localized: "Invalid Invitation")
		case .registrationClosed: String(localized: "Registration Closed")
		case .waitingForApproval: String(localized: "Waiting for Approval")
		case .tooLate: String(localized: "Too Late")
		default: String(localized: "Server Error")
		}
	}

	var failureReason: String? {
		switch code {
		case .loginFailed: String(localized: "Could not log in, the user name and/or password you supplied was rejected.")
		case .banned: String(localized: "Could not log in, you are banned from this server.")
		case .clientNotFound: String(localized: "Could not find the client you referred to. Perhaps that client left before the command could be completed.")
		case .accountNotFound: String(localized: "Could not find the account you referred to. Perhaps someone deleted it.")
		case .accountExists: String(localized: "The account you tried to create already exists on the server.")
		case .cannotBeDisconnected: String(localized: "The client you tried to disconnect is protected.")
		case .permissionDenied: String(localized: "The command could not be completed due to insufficient privileges.")
		case .fileNotFound: String(localized: "Could not find the file or folder you referred to. Perhaps someone deleted it.")
		case .fileExists: String(localized: "Could not create the file or folder, it already exists.")
		case .checksumMismatch: String(localized: "Could not start an upload, the checksums do not match.")
		case .queueLimitExceeded: String(localized: "Could not start a transfer, the limit has been exceeded.")
		case .notFound: String(localized: "What you referred to does not exist, or you have no access to it.")
		case .tooManyRequests:
			if let retryDelay {
				String(localized: "The server received too many requests. Please wait: \(Duration.seconds(retryDelay).formatted(.units(width: .wide)))")
			} else {
				String(localized: "The server received too many requests. Please try again later.")
			}
		case .contentRefused: String(localized: "The text is too long, or contains something that the server doesn't accept.")
		case .invalidInvitation: String(localized: "This invitation code is not valid. It may be mistyped, used, expired or withdrawn, or the one who created it may not invite others any more. Please ask for another one.")
		case .registrationClosed: String(localized: "The server does not accept registrations.")
		case .waitingForApproval: String(localized: "Your account has not been approved yet.")
		case .tooLate: String(localized: "The time in which this could be changed has passed.")
		case .commandFailed where text.isEmpty: String(localized: "The server could not carry out the command.")
		case .commandNotRecognized where text.isEmpty, .commandNotImplemented where text.isEmpty, .syntaxError where text.isEmpty:
			String(localized: "The server did not understand the command.")
		case nil where text.isEmpty: String(localized: "The server reported an unknown error.")
		default: text
		}
	}
}
