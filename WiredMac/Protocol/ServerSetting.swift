/// A setting of the server, as those with the right see it.
struct ServerSetting: Equatable, Sendable {
	/// Those that this client knows. A server can have others.
	enum Key: String, CaseIterable, Sendable {
		case name, description, banner
		case idleTime = "idle-time"
		case banTime = "ban-time"
		case newAccounts = "new-accounts"
		case newAccountsGroup = "new-accounts-group"
		case historyTime = "history-time"
		case historySize = "history-size"
		case connectsTime = "connects-time"
		case newsLimit = "news-limit"
		case pictures
		case pictureSize = "picture-size"
		case messagePictures = "message-pictures"
		case pictureSpace = "picture-space"
		case attachments
		case indexTime = "index-time"
		case totalDownloads = "total-downloads"
		case totalUploads = "total-uploads"
		case clientDownloads = "client-downloads"
		case clientUploads = "client-uploads"
		case downloadSpeed = "total-download-speed"
		case uploadSpeed = "total-upload-speed"

		case port
		case totalConnections = "total-connections"
		case clientConnections = "client-connections"
		case loginTimeout = "login-timeout"
		case zeroconf
		case legacyTLS = "legacy-tls"
		case showsAddresses = "show-addresses"
		case showsDotFiles = "show-dot-files"
		case showsInvisibleFiles = "show-invisible-files"
		case ignoreExpression = "ignore-expression"
		case attachmentsFolder = "attachments-folder"
		case searchMethod = "search-method"
		case register, tracker, url, bandwidth
		case eventsTime = "events-time"
	}

	private static let maximumLength = 8192

	var name: String
	/// What is in effect. The parts of a list have a separator between them. The banner is always empty.
	var value: String
	/// Whether it can only be changed in the file of the server.
	var isFixed: Bool

	init(_ fields: Fields) throws {
		name = fields.shortLine(0)

		guard !name.isEmpty else { throw MalformedMessage() }

		value = fields[1].prefix(bytes: Self.maximumLength)
		isFixed = fields.attributes(from: 2).flag("fixed") == true
	}

	var key: Key? { Key(rawValue: name) }
}

/// Whether the server can change its settings, which are in a file.
enum ConfigurationFile: String, Sendable {
	case writable
	/// The server can't replace the file.
	case unwritable
	/// The file has something that the server has not read, or an error.
	case changed
}

/// What a server says about a whole answer at its end.
struct AnswerSummary: Equatable, Sendable {
	var file: ConfigurationFile?
	var totals: ServerTotals?
	/// For how many seconds events are kept, 0 for none.
	var keptTime: UInt32?
	/// Whether a ban was stored. The server only disconnects users with the same address as the one who bans them.
	var isBanned: Bool?

	init?(_ attributes: Attributes) {
		file = attributes["file"].flatMap(ConfigurationFile.init)
		totals = ServerTotals(attributes)
		keptTime = attributes.number("kept")
		isBanned = attributes.flag("banned")

		guard file != nil || totals != nil || keptTime != nil || isBanned != nil else { return nil }
	}
}
