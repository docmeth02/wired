import Foundation

typealias UserID = UInt32
typealias ChatID = UInt32
/// The number that the client gives to a command, to recognize its end.
typealias Tag = UInt32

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
	var date: Date?
	var text: String

	/// The fields after the ID of the chat.
	init(_ fields: Fields) {
		nick = fields.line(1)
		date = fields.date(4)
		text = fields.line(5)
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
		guard RemotePath.isValid(fields[0]), let kind = Kind(rawValue: try fields.number(1)) else { throw MalformedMessage() }

		path = fields[0]
		self.kind = kind
		size = try fields.number(2)
		created = fields.date(3)
		modified = fields.date(4)
	}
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
}

extension ServerError {
	/// Reads the result of a command or transfer. Returns `nil` if it was successful.
	init?(result: String, attributes: Attributes) {
		guard result != "0" else { return nil }

		self.init(code: Int(result).flatMap(Code.init(rawValue:)), text: "", retryDelay: attributes.number("retry"))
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
		case .invalidInvitation: String(localized: "The invitation code is missing, unknown, expired or has already been used.")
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
