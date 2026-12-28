import Foundation

/// What a user who is online is doing.
struct UserActivity: Equatable, Sendable {
	var id: UserID
	var loginDate: Date?
	var activeDate: Date?
	var clientVersion: String

	init(_ fields: Fields) throws {
		id = try fields.number(0)
		loginDate = fields.date(1)
		activeDate = fields.date(2)
		clientVersion = fields.shortLine(3)
	}
}

/// A transfer of a user, with its path as this user sees it.
struct UserTransfer: Equatable, Sendable {
	enum State: Equatable, Sendable {
		/// The place in the queue is only told by some servers.
		case queued(Int?)
		/// It can start, but the client has not connected yet.
		case waiting
		case running(transferred: UInt64, speed: UInt64)
		/// Something that this version doesn't know.
		case unknown
	}

	var user: UserID
	var isUpload: Bool
	var path: String
	var size: UInt64
	var state: State

	init(_ fields: Fields) throws {
		let attributes = fields.attributes(from: 4)

		user = try fields.number(0)
		isUpload = fields.flag(1)
		path = fields[2].prefix(bytes: 4096).printableLine
		size = try fields.number(3)
		state = switch attributes["state"] {
		case "queued": .queued(attributes.count("position"))
		case "waiting": .waiting
		case "running": .running(transferred: attributes.number("transferred") ?? 0, speed: attributes.number("speed") ?? 0)
		default: .unknown
		}
	}
}

/// What has happened since the server was started.
struct ServerTotals: Equatable, Sendable {
	var start: Date?
	var logins: UInt64?
	var downloads: UInt64?
	var uploads: UInt64?
	/// Bytes of files.
	var sent: UInt64?
	var received: UInt64?

	init?(_ attributes: Attributes) {
		start = attributes.date("since")
		logins = attributes.number("logins")
		downloads = attributes.number("downloads")
		uploads = attributes.number("uploads")
		sent = attributes.number("sent")
		received = attributes.number("received")

		guard start != nil else { return nil }
	}
}

/// A ban that has not ended.
struct Ban: Equatable, Identifiable, Sendable {
	let id: EntryID
	var date: Date
	var end: Date
	/// Who was banned. All of this is empty if the server doesn't tell it.
	var login: String
	var nick: String
	var isMember: Bool?
	var bannedByNick: String
	var bannedByLogin: String
	var reason: String
	/// An address, or a network. Needs a privilege.
	var address: String

	init(_ fields: Fields) throws {
		let attributes = fields.attributes(from: 3)

		func line(_ key: String) -> String {
			(attributes[key] ?? "").prefix(bytes: 1000).printableLine
		}

		guard let id = EntryID(fields[0]), let date = fields.date(1), let end = fields.date(2) else { throw MalformedMessage() }

		self.id = id
		self.date = date
		self.end = end
		login = line("user")
		nick = line("user-nick")
		isMember = attributes.flag("member")
		bannedByNick = line("nick")
		bannedByLogin = line("login")
		reason = line("reason")
		address = line("ip")
	}
}
