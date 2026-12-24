import Foundation

/// Everything the client says to a server or tracker.
enum Command: Equatable, Sendable {
	case hello
	case client(version: String)
	case nick(String)
	case status(String)
	case icon(Data)
	case user(String)
	case pass(PasswordHash)
	case ping
	case banner
	case privileges

	case who(ChatID)
	case say(ChatID, String)
	case me(ChatID, String)
	case topic(ChatID, String)
	case privateChat
	case invite(UserID, to: ChatID)
	case join(ChatID)
	case decline(ChatID)
	case leave(ChatID)

	case message(String, to: UserID)
	case broadcast(String)
	case info(UserID)
	case kick(UserID, reason: String)
	case ban(UserID, reason: String)

	case news
	case postNews(String)
	case clearNews

	case list(path: String)
	case listRecursively(path: String)
	case stat(path: String)
	case search(String)
	case createFolder(path: String)
	case setKind(RemoteFile.Kind, path: String)
	case setComment(String, path: String)
	case move(from: String, to: String)
	case delete(path: String)

	case get(path: String, offset: UInt64)
	case put(path: String, size: UInt64, checksum: String)
	/// Claims a transfer on the transfer port.
	case transfer(hash: String)

	case users
	case groups
	case readUser(String)
	case readGroup(String)
	case createUser(UserAccount)
	case createGroup(GroupAccount)
	case editUser(UserAccount)
	case editGroup(GroupAccount)
	case deleteUser(String)
	case deleteGroup(String)

	case trackerCategories
	case trackerServers

	/// What a server says to a command. "Command Failed" doesn't tell what has failed, and can also be about an upload in
	/// the queue of the server.
	enum Answer {
		/// Either what was asked for or an error.
		case always
		/// Nothing, unless it fails.
		case failure
		/// Never "Command Failed", at most another error.
		case otherErrors
	}

	var answer: Answer {
		switch self {
		case .list, .listRecursively, .stat, .get, .put, .users, .groups, .readUser, .readGroup:
			.always

		// A search that fails ends like any other.
		case .search, .privateChat, .join, .say, .me, .message, .postNews, .clearNews, .createFolder, .setKind, .setComment, .move, .delete,
			.createUser, .createGroup, .editUser, .editGroup, .deleteUser, .deleteGroup:
			.failure

		case .hello, .client, .nick, .status, .icon, .user, .pass, .ping, .banner, .privileges, .who, .topic, .invite, .decline, .leave,
			.broadcast, .info, .kick, .ban, .news, .transfer, .trackerCategories, .trackerServers:
			.otherErrors
		}
	}

	/// The command as it is sent, with its separator.
	var encoded: String {
		let (name, arguments) = parts

		guard !arguments.isEmpty else { return name + "\u{4}" }

		return name + " " + arguments.map(Self.withoutSeparators).joined(separator: "\u{1C}") + "\u{4}"
	}

	/// A separator within an argument, for example in pasted text, would begin another argument or command, and
	/// servers read an argument only up to a null character.
	private static func withoutSeparators(_ argument: String) -> String {
		String(String.UnicodeScalarView(argument.unicodeScalars.filter { !["\u{0}", "\u{4}", "\u{1C}"].contains($0) }))
	}

	private var parts: (name: String, arguments: [String]) {
		switch self {
		case .hello: ("HELLO", [])
		case .client(let version): ("CLIENT", [version])
		case .nick(let nick): ("NICK", [nick])
		case .status(let status): ("STATUS", [status])
		case .icon(let image): ("ICON", ["0", image.base64EncodedString()])		// 0 was the number of a built-in icon
		case .user(let login): ("USER", [login])
		case .pass(let password): ("PASS", [password.string])
		case .ping: ("PING", [])
		case .banner: ("BANNER", [])
		case .privileges: ("PRIVILEGES", [])

		case .who(let chat): ("WHO", ["\(chat)"])
		case .say(let chat, let text): ("SAY", ["\(chat)", text])
		case .me(let chat, let text): ("ME", ["\(chat)", text])
		case .topic(let chat, let text): ("TOPIC", ["\(chat)", text])
		case .privateChat: ("PRIVCHAT", [])
		case .invite(let user, let chat): ("INVITE", ["\(user)", "\(chat)"])
		case .join(let chat): ("JOIN", ["\(chat)"])
		case .decline(let chat): ("DECLINE", ["\(chat)"])
		case .leave(let chat): ("LEAVE", ["\(chat)"])

		case .message(let text, let user): ("MSG", ["\(user)", text])
		case .broadcast(let text): ("BROADCAST", [text])
		case .info(let user): ("INFO", ["\(user)"])
		case .kick(let user, let reason): ("KICK", ["\(user)", reason])
		case .ban(let user, let reason): ("BAN", ["\(user)", reason])

		case .news: ("NEWS", [])
		case .postNews(let text): ("POST", [text])
		case .clearNews: ("CLEARNEWS", [])

		case .list(let path): ("LIST", [path])
		case .listRecursively(let path): ("LISTRECURSIVE", [path])
		case .stat(let path): ("STAT", [path])
		case .search(let query): ("SEARCH", [query])
		case .createFolder(let path): ("FOLDER", [path])
		case .setKind(let kind, let path): ("TYPE", [path, "\(kind.rawValue)"])
		case .setComment(let comment, let path): ("COMMENT", [path, comment])
		case .move(let source, let destination): ("MOVE", [source, destination])
		case .delete(let path): ("DELETE", [path])

		case .get(let path, let offset): ("GET", [path, "\(offset)"])
		case .put(let path, let size, let checksum): ("PUT", [path, "\(size)", checksum])
		case .transfer(let hash): ("TRANSFER", [hash])

		case .users: ("USERS", [])
		case .groups: ("GROUPS", [])
		case .readUser(let name): ("READUSER", [name])
		case .readGroup(let name): ("READGROUP", [name])
		case .createUser(let account): ("CREATEUSER", account.arguments)
		case .createGroup(let account): ("CREATEGROUP", account.arguments)
		case .editUser(let account): ("EDITUSER", account.arguments)
		case .editGroup(let account): ("EDITGROUP", account.arguments)
		case .deleteUser(let name): ("DELETEUSER", [name])
		case .deleteGroup(let name): ("DELETEGROUP", [name])

		case .trackerCategories: ("CATEGORIES", [])
		case .trackerServers: ("SERVERS", [])
		}
	}
}

private extension UserAccount {
	var arguments: [String] { [name, password.string, group] + privileges.arguments }
}

private extension GroupAccount {
	var arguments: [String] { [name] + privileges.arguments }
}
