import Foundation

/// What somebody did to a server or to others, from its log.
struct ServerEvent: Equatable, Identifiable, Sendable {
	enum Group: String, CaseIterable, Sendable {
		case logins, moderation, accounts, boards, files, settings
	}

	/// Those that this client knows. A server can have others.
	enum Kind: String, CaseIterable, Sendable {
		case loginFailed = "login-failed"
		case userKicked = "user-kicked"
		case userBanned = "user-banned"
		case banLifted = "ban-lifted"
		case entryDeleted = "entry-deleted"
		case newsCleared = "news-cleared"
		case userCreated = "user-created"
		case userChanged = "user-changed"
		case userDeleted = "user-deleted"
		case userRegistered = "user-registered"
		case groupCreated = "group-created"
		case groupChanged = "group-changed"
		case groupDeleted = "group-deleted"
		case applicationApproved = "application-approved"
		case applicationRefused = "application-refused"
		case codeCreated = "code-created"
		case codeDeleted = "code-deleted"
		case boardCreated = "board-created"
		case boardChanged = "board-changed"
		case boardDeleted = "board-deleted"
		case folderCreated = "folder-created"
		case fileChanged = "file-changed"
		case fileMoved = "file-moved"
		case fileDeleted = "file-deleted"
		case fileUploaded = "file-uploaded"
		case settingChanged = "setting-changed"
	}

	/// What a server can tell about an event. It leaves out what the user can't see otherwise.
	enum Field: String, CaseIterable, Sendable {
		case login, nick, member
		case user
		case userNick = "user-nick"
		case ip, group, changes, code, board, name, path, to, size, complete, setting, old, new, reason, until, count, last, entries
	}

	private static let maximumLength = 4096

	let id: EntryID
	var date: Date
	/// The name of the kind, which this client may not know.
	var name: String
	private var values: [Field: String] = [:]
	/// The values of a setting of which the server only sends the beginning.
	private let shortened: Set<Field>

	init(_ fields: Fields) throws {
		let attributes = fields.attributes(from: 3)

		guard let id = EntryID(fields[0]), id > 0, let date = fields.date(1), !fields[2].isEmpty else { throw MalformedMessage() }

		self.id = id
		self.date = date
		name = fields.shortLine(2)
		shortened = Set((attributes["shortened"] ?? "").split(separator: "\u{1D}").compactMap { Field(rawValue: String($0)) })

		for field in Field.allCases {
			values[field] = attributes[field.rawValue]?.prefix(bytes: Self.maximumLength)
		}
	}

	var kind: Kind? { Kind(rawValue: name) }

	/// As the server has sent it, or `nil` if it has not.
	func value(_ field: Field) -> String? {
		values[field]
	}

	/// The same as a line that can be shown, or `nil` if there is nothing to see.
	subscript(field: Field) -> String? {
		values[field].flatMap { $0.isEmpty ? nil : $0.printableLine }
	}

	func isShortened(_ field: Field) -> Bool {
		shortened.contains(field)
	}

	func number(_ field: Field) -> UInt64? {
		values[field].flatMap { $0.isNumber ? UInt64($0) : nil }
	}

	func flag(_ field: Field) -> Bool? {
		switch values[field] {
		case "1": true
		case "0": false
		default: nil
		}
	}

	func date(_ field: Field) -> Date? {
		values[field].flatMap(Date.init(protocolString:))
	}

	/// What was changed of an account, with the words of the protocol.
	var changes: [String] {
		(values[.changes] ?? "").split(separator: "\u{1D}").map { String($0).printableLine }
	}
}

/// Which events a server shall list.
struct EventFilter: Equatable, Sendable {
	private static let maximumSearchBytes = 200

	var group: ServerEvent.Group?
	/// Those that this account has caused, or that concern it.
	var login = ""
	var search = ""

	var isEmpty: Bool { self == EventFilter() }

	/// Spaces around the texts are only there because somebody is typing.
	var trimmed: EventFilter {
		EventFilter(group: group, login: login.trimmingCharacters(in: .whitespaces),
			search: search.trimmingCharacters(in: .whitespaces).prefix(bytes: Self.maximumSearchBytes))
	}
}
