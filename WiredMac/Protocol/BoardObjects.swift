import Foundation

/// A place for topics on a server, as this user can use it.
struct Board: Equatable, Identifiable, Sendable {
	/// What the board says about an account or a group, or `nil` where it says nothing.
	struct Access: Equatable, Sendable {
		var canRead: Bool?
		var canStartTopics: Bool?
		var canReply: Bool?

		var isEmpty: Bool { self == Access() }
	}

	/// More accounts are not shown.
	private static let maximumGrants = 10_000

	var id: EntryID
	var name: String
	var about: String
	/// Whether new topics have to be shown to everybody.
	var isBulletin: Bool
	/// Whether its topics are the News of older clients.
	var isNews: Bool
	/// Whether everybody can read it, so that its pictures can be found among the files.
	var isPublic: Bool
	var canStartTopics: Bool
	var canReply: Bool
	var position: Int
	var topicCount: Int
	/// The latest entry in all of its topics.
	var lastEntry: EntryID?
	/// Guests don't get it.
	var unreadCount: Int?
	/// Whether only those can use it for whom the board says something.
	var isClosed: Bool
	/// Only told to those who may manage boards.
	var access: [AccountID: Access]?

	init(_ fields: Fields) throws {
		guard let id = EntryID(fields[0]), id > 0 else { throw MalformedMessage() }

		let attributes = fields.attributes(from: 2)

		self.id = id
		name = fields.shortLine(1)
		about = (attributes["about"] ?? "").prefix(bytes: 1000).printableLine
		isBulletin = attributes.flag("bulletin") == true
		isNews = attributes.flag("news") == true
		isPublic = attributes.flag("public") == true
		canStartTopics = attributes.flag("write") == true
		canReply = attributes.flag("answer") == true
		position = attributes.count("position") ?? 0
		topicCount = attributes.count("topics") ?? 0
		lastEntry = attributes.entryID("last")
		unreadCount = attributes.count("unread")
		isClosed = attributes.flag("closed") == true
		access = attributes["access"].map { grants in
			Dictionary(grants.split(separator: "\u{1D}", maxSplits: Self.maximumGrants).prefix(Self.maximumGrants).compactMap(Self.grant), uniquingKeysWith: { first, _ in first })
		}
	}

	/// Grants are separated by GS, their parts by RS.
	private static func grant(_ string: Substring) -> (AccountID, Access)? {
		let parts = string.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)

		guard parts.count >= 5, let kind = AccountID.Kind(protocolName: parts[0]) else { return nil }

		func value(_ index: Int) -> Bool? {
			["1": true, "0": false][parts[index]]
		}

		return (AccountID(kind: kind, name: parts[1]), Access(canRead: value(2), canStartTopics: value(3), canReply: value(4)))
	}
}

/// What a command changes in a board. Everything else stays as it is.
struct BoardChanges: Equatable, Sendable {
	var name: String?
	var about: String?
	var isBulletin: Bool?
	var isNews: Bool?
	var isClosed: Bool?
	var position: Int?
	/// The accounts and groups that get other values. Those with none count like all others again.
	var access: [AccountID: Board.Access] = [:]

	var isEmpty: Bool { self == BoardChanges() }

	/// The attributes of a command, without the name.
	var attributes: [String] {
		func flag(_ value: Bool?) -> String {
			value.map { $0 ? "1" : "0" } ?? ""
		}

		let flags: [(String, Bool?)] = [("bulletin", isBulletin), ("news", isNews), ("closed", isClosed)]
		let grants = access.sorted { ($0.key.kind.rawValue, $0.key.name) < ($1.key.kind.rawValue, $1.key.name) }.map { id, access in
			[id.kind.protocolName, id.name.plainLine, flag(access.canRead), flag(access.canStartTopics), flag(access.canReply)].joined(separator: "\u{1E}")
		}

		return [about.map { "about=\($0.plainLine)" }, position.map { "position=\($0)" }].compactMap(\.self)
			+ flags.compactMap { name, value in value.map { _ in "\(name)=\(flag(value))" } }
			+ (grants.isEmpty ? [] : ["access=" + grants.joined(separator: "\u{1D}")])
	}
}

private extension AccountID.Kind {
	init?(protocolName: String) {
		switch protocolName {
		case "user": self = .user
		case "group": self = .group
		default: return nil
		}
	}

	var protocolName: String {
		switch self {
		case .user: "user"
		case .group: "group"
		}
	}
}

/// Who has written the latest reply to a topic.
struct LatestReply: Equatable, Sendable {
	var id: EntryID
	var nick: String
	var date: Date

	/// Returns `nil` if the message says nothing about it.
	init?(_ attributes: Attributes) {
		guard let id = attributes.entryID("last"), let nick = attributes["last-nick"], let date = attributes.date("last-time") else { return nil }

		self.init(id: id, nick: nick.prefix(bytes: 1024).printableLine, date: date)
	}

	init(_ entry: StoredEntry) {
		self.init(id: entry.id, nick: entry.nick, date: entry.date)
	}

	private init(id: EntryID, nick: String, date: Date) {
		(self.id, self.nick, self.date) = (id, nick, date)
	}
}

/// How much a topic contains, apart from what was deleted.
struct TopicState: Equatable, Sendable {
	/// The entries without the first one.
	var replyCount: Int
	/// The latest one, if there is any left.
	var lastEntry: EntryID?

	/// Returns `nil` if the message says nothing about a topic.
	init?(_ attributes: Attributes) {
		guard let count = attributes.count("replies") else { return nil }

		self.init(replyCount: count, lastEntry: attributes.entryID("last"))
	}

	init(replyCount: Int, lastEntry: EntryID?) {
		self.replyCount = replyCount
		self.lastEntry = lastEntry
	}
}
