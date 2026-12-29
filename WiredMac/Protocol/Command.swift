import Foundation

/// Everything the client says to a server or tracker.
enum Command: Equatable, Sendable {
	case hello
	/// The offer says what the client can do beyond Wired 1.1. Older servers ignore it.
	case client(version: String, offer: String? = nil)
	case nick(String)
	case status(String)
	case icon(Data)
	case user(String)
	case pass(PasswordHash)
	/// Creates an account before the login. The code is missing if the server needs none.
	/// `text` introduces the applicant if somebody has to approve the account.
	case register(String, PasswordHash, code: String?, text: String? = nil)
	/// Lists who wants an account.
	case applications
	case decide(login: String, isApproved: Bool)
	/// Changes the own password.
	case changePassword(from: PasswordHash, to: PasswordHash)
	case ping
	case banner
	case privileges

	case who(ChatID)
	/// In the public chat, this can answer a stored entry. The pictures were transferred before.
	case say(ChatID, FormattedText, answering: EntryID? = nil, pictures: [EntryID] = [])
	case me(ChatID, FormattedText, answering: EntryID? = nil)
	case topic(ChatID, FormattedText)
	case privateChat
	case invite(UserID, to: ChatID)
	case join(ChatID)
	case decline(ChatID)
	case leave(ChatID)

	/// Lists stored entries, the last ones before the number. The topics of a board can be listed by their latest entry, which
	/// the number is then about.
	case entries(Place, before: EntryID?, limit: Int, sortedByLast: Bool = false)
	/// Lists only the first entry of a topic, with what it says about the topic.
	case topicStart(EntryID)
	/// Only topics on boards have a title.
	case edit(EntryID, FormattedText, title: String? = nil)
	/// Deletes an entry, or a topic on a board with all of its replies.
	case deleteEntry(EntryID, withReplies: Bool = false)
	/// Adds an emoji to an entry, or takes it back.
	case react(EntryID, String, isAdded: Bool)
	/// Lists the files that are new since a time, the latest first and only those before a number.
	case newFiles(since: Date, before: UInt64?, limit: Int)
	/// Lists the last logins.
	case connects(limit: Int)
	/// Asks for the profile of a member.
	case profile(login: String)
	case setProfile(ProfileChanges)
	/// Lists who has reacted to an entry.
	case reactions(EntryID)
	case seen(Place, EntryID)
	case markers

	case boards
	case createBoard(String, BoardChanges)
	case editBoard(EntryID, BoardChanges)
	case deleteBoard(EntryID)
	/// Begins a topic on a board, or answers an entry of a topic.
	case write(Place, FormattedText, title: String = "", answering: EntryID? = nil, pictures: [EntryID] = [])

	/// Asks for a key to transfer a picture, which a message can then have.
	case attach(name: String, size: Int)
	/// Asks for a key to load a picture.
	case picture(EntryID)

	case message(FormattedText, to: UserID, pictures: [EntryID] = [])
	case broadcast(String)
	case info(UserID)
	case kick(UserID, reason: String)
	case ban(UserID, reason: String)

	/// Calls those who run the server.
	case page(String)
	case pages
	case deletePage(EntryID)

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
	/// The rights are what changes, and not those of the account.
	case createUser(UserAccount, rights: RightChanges = [:])
	case createGroup(GroupAccount, rights: RightChanges = [:])
	case editUser(UserAccount, rights: RightChanges = [:])
	case editGroup(GroupAccount, rights: RightChanges = [:])
	/// With everything that the user has written, if wanted. This needs the capability for changes.
	case deleteUser(String, withEntries: Bool = false)
	case deleteGroup(String)

	/// Lists the invitation codes that can still be used.
	case codes
	/// Without a date, the server decides how long the code is valid.
	case createCode(expires: Date?, note: String)
	case deleteCode(EntryID)

	/// Lists the settings of the server.
	case settings
	/// Changes some of them by their names, all or none. An empty value stands for the default.
	case setSettings([String: String])
	/// Lists who is online, with their transfers. The user stays idle.
	case monitor
	/// Lists the bans that have not ended.
	case bans
	case liftBan(EntryID)
	/// Lists events, the latest ones without `after`.
	case events(EventFilter, after: EntryID?, before: EntryID?, limit: Int)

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
		case .search, .privateChat, .join, .say, .me, .entries, .topicStart, .edit, .deleteEntry, .react, .reactions, .newFiles, .connects, .profile, .setProfile, .seen, .markers, .message, .postNews, .clearNews, .createFolder, .setKind, .setComment, .move, .delete,
			.createUser, .createGroup, .editUser, .editGroup, .deleteUser, .deleteGroup, .register, .applications, .decide, .changePassword, .page, .pages, .deletePage,
			.codes, .createCode, .deleteCode, .settings, .setSettings, .monitor, .bans, .liftBan, .events, .boards, .createBoard, .editBoard, .deleteBoard, .write, .attach, .picture:
			.failure

		case .hello, .client, .nick, .status, .icon, .user, .pass, .ping, .banner, .privileges, .who, .topic, .invite, .decline, .leave,
			.broadcast, .info, .kick, .ban, .news, .transfer, .trackerCategories, .trackerServers:
			.otherErrors
		}
	}

	/// The command as it is sent, with its separator.
	var encoded: String {
		encode { $0.string }
	}

	/// The command as a server for Wired 1.2 expects it, which answers with the tag. It refuses control characters in texts.
	///
	/// The formatting comes as an attribute. Who sends it has to know that the server takes it.
	func encoded(with tag: Tag) -> String {
		let style = parts.arguments.lazy.compactMap(\.style).first.map { ["style=\($0)"] } ?? []

		return "@\(tag) " + encode(style) { $0.plainString }
	}

	private func encode(_ attributes: [String] = [], _ string: (Argument) -> String) -> String {
		let (name, arguments) = parts

		guard !arguments.isEmpty else { return name + "\u{4}" }

		return name + " " + (arguments.map { Self.withoutSeparators(string($0)) } + attributes).joined(separator: "\u{1C}") + "\u{4}"
	}

	/// A separator within an argument, for example in pasted text, would begin another argument or command, and
	/// servers read an argument only up to a null character.
	private static func withoutSeparators(_ argument: String) -> String {
		String(String.UnicodeScalarView(argument.unicodeScalars.filter { !["\u{0}", "\u{4}", "\u{1C}"].contains($0) }))
	}

	private enum Argument: ExpressibleByStringInterpolation {
		case line(String)
		/// Text that may have several lines.
		case text(String)
		case formatted(FormattedText, isLine: Bool = false)
		/// A path, which has to be the one that the server has sent.
		case path(String)
		/// A list with separators in it, whose parts have nothing that Wired 1.2 forbids.
		case list(String)

		init(stringLiteral value: String) {
			self = .line(value)
		}

		var string: String {
			switch self {
			case .line(let string), .text(let string), .path(let string), .list(let string): string
			case .formatted(let text, _): text.string
			}
		}

		/// Without what Wired 1.2 forbids.
		var plainString: String {
			switch self {
			case .line(let string): string.plainLine
			case .text(let string): string.plainText
			case .formatted(let text, let isLine): text.plain(isLine: isLine).string
			case .path(let string), .list(let string): string
			}
		}

		/// The formatting for the plain string, or `nil` if there is none.
		var style: String? {
			guard case .formatted(let text, let isLine) = self, case let style = text.plain(isLine: isLine).attribute, !style.isEmpty else { return nil }

			return style
		}
	}

	private var parts: (name: String, arguments: [Argument]) {
		switch self {
		case .hello: ("HELLO", [])
		case .client(let version, let offer): ("CLIENT", [.line(version)] + (offer.map { [.line($0)] } ?? []))
		case .nick(let nick): ("NICK", [.line(nick)])
		case .status(let status): ("STATUS", [.line(status)])
		case .icon(let image): ("ICON", ["0", .line(image.base64EncodedString())])		// 0 was the number of a built-in icon
		case .user(let login): ("USER", [.line(login)])
		case .pass(let password): ("PASS", [.line(password.string)])
		case .applications: ("APPLICATIONS", [])
		case .decide(let login, let isApproved): ("DECIDE", [.line(login), isApproved ? "1" : "0"])
		case .register(let login, let password, let code, let text):
			("REGISTER", [.line(login), .line(password.string)] + (code.map { [.line("code=\($0)")] } ?? []) + (text.map { [.text("text=\($0)")] } ?? []))
		case .changePassword(let old, let new): ("PASSWORD", [.line(old.string), .line(new.string)])
		case .ping: ("PING", [])
		case .banner: ("BANNER", [])
		case .privileges: ("PRIVILEGES", [])

		case .who(let chat): ("WHO", ["\(chat)"])
		case .say(let chat, let text, let id, let pictures):
			("SAY", ["\(chat)", .formatted(text)] + Self.reply(to: id) + Self.attribute(pictures))
		case .me(let chat, let text, let id): ("ME", ["\(chat)", .formatted(text)] + Self.reply(to: id))
		case .topic(let chat, let text): ("TOPIC", ["\(chat)", .formatted(text, isLine: true)])
		case .privateChat: ("PRIVCHAT", [])
		case .invite(let user, let chat): ("INVITE", ["\(user)", "\(chat)"])
		case .join(let chat): ("JOIN", ["\(chat)"])
		case .decline(let chat): ("DECLINE", ["\(chat)"])
		case .leave(let chat): ("LEAVE", ["\(chat)"])

		case .entries(let place, let id, let limit, let isSortedByLast):
			("ENTRIES", [.line(place.string)] + (id.map { ["before=\($0)"] } ?? []) + ["limit=\(limit)"] + (isSortedByLast ? ["sort=last"] : []))
		case .topicStart(let id): ("ENTRIES", [.line(Place.topic(id).string), "after=0", "limit=1"])
		case .edit(let id, let text, let title): ("EDIT", ["\(id)", .formatted(text)] + (title.map { [.line("title=\($0)")] } ?? []))
		case .react(let id, let emoji, let isAdded): ("REACT", ["\(id)", .line(emoji), isAdded ? "1" : "0"])
		case .newFiles(let since, let number, let limit):
			("NEWFILES", [.line(since.protocolString)] + (number.map { ["before=\($0)"] } ?? []) + ["limit=\(limit)"])
		case .connects(let limit): ("CONNECTS", ["limit=\(limit)"])
		case .profile(let login): ("PROFILE", [.line(login)])
		case .setProfile(let changes): ("SETPROFILE", changes.attributes.map { .list($0) })
		case .reactions(let id): ("REACTIONS", ["\(id)"])
		case .deleteEntry(let id, let hasReplies): ("DELETEENTRY", ["\(id)"] + (hasReplies ? ["tree=1"] : []))
		case .seen(let place, let id): ("SEEN", [.line(place.string), "\(id)"])
		case .markers: ("MARKERS", [])

		case .boards: ("BOARDS", [])
		case .createBoard(let name, let changes): ("CREATEBOARD", [.line(name)] + changes.attributes.map { .list($0) })
		case .editBoard(let id, let changes):
			("EDITBOARD", ["\(id)"] + (changes.name.map { [.line("name=\($0)")] } ?? []) + changes.attributes.map { .list($0) })
		case .deleteBoard(let id): ("DELETEBOARD", ["\(id)"])
		case .write(let place, let text, let title, let id, let pictures):
			("WRITE", [.line(place.string), .formatted(text)] + (title.isEmpty ? [] : [.line("title=\(title)")]) + Self.reply(to: id)
				+ Self.attribute(pictures))
		case .attach(let name, let size): ("ATTACH", [.line(name), "\(size)"])
		case .picture(let id): ("PICTURE", ["\(id)"])

		case .message(let text, let user, let pictures): ("MSG", ["\(user)", .formatted(text)] + Self.attribute(pictures))
		case .broadcast(let text): ("BROADCAST", [.text(text)])
		case .info(let user): ("INFO", ["\(user)"])
		case .kick(let user, let reason): ("KICK", ["\(user)", .text(reason)])
		case .ban(let user, let reason): ("BAN", ["\(user)", .text(reason)])

		case .page(let text): ("PAGE", [.text(text)])
		case .pages: ("PAGES", [])
		case .deletePage(let id): ("DELETEPAGE", ["\(id)"])

		case .news: ("NEWS", [])
		case .postNews(let text): ("POST", [.text(text)])
		case .clearNews: ("CLEARNEWS", [])

		case .list(let path): ("LIST", [.path(path)])
		case .listRecursively(let path): ("LISTRECURSIVE", [.path(path)])
		case .stat(let path): ("STAT", [.path(path)])
		case .search(let query): ("SEARCH", [.line(query)])
		case .createFolder(let path): ("FOLDER", [.path(path)])
		case .setKind(let kind, let path): ("TYPE", [.path(path), "\(kind.rawValue)"])
		case .setComment(let comment, let path): ("COMMENT", [.path(path), .text(comment)])
		case .move(let source, let destination): ("MOVE", [.path(source), .path(destination)])
		case .delete(let path): ("DELETE", [.path(path)])

		case .get(let path, let offset): ("GET", [.path(path), "\(offset)"])
		case .put(let path, let size, let checksum): ("PUT", [.path(path), "\(size)", .line(checksum)])
		case .transfer(let hash): ("TRANSFER", [.line(hash)])

		case .users: ("USERS", [])
		case .groups: ("GROUPS", [])
		case .readUser(let name): ("READUSER", [.line(name)])
		case .readGroup(let name): ("READGROUP", [.line(name)])
		case .createUser(let account, let rights): ("CREATEUSER", Self.arguments(account.arguments, rights))
		case .createGroup(let account, let rights): ("CREATEGROUP", Self.arguments(account.arguments, rights))
		case .editUser(let account, let rights): ("EDITUSER", Self.arguments(account.arguments, rights))
		case .editGroup(let account, let rights): ("EDITGROUP", Self.arguments(account.arguments, rights))
		case .deleteUser(let name, let withEntries): ("DELETEUSER", [.line(name)] + (withEntries ? [.line("entries=1")] : []))
		case .deleteGroup(let name): ("DELETEGROUP", [.line(name)])

		case .codes: ("CODES", [])
		case .createCode(let date, let note):
			("CREATECODE", (date.map { [.line("expires=\($0.protocolString)")] } ?? []) + (note.isEmpty ? [] : [.line("note=\(note)")]))
		case .deleteCode(let id): ("DELETECODE", ["\(id)"])
		case .settings: ("SETTINGS", [])
		case .monitor: ("MONITOR", [])
		case .bans: ("BANS", [])
		case .liftBan(let id): ("LIFTBAN", ["\(id)"])
		case .events(let filter, let after, let before, let limit):
			("EVENTS", (after.map { ["after=\($0)"] } ?? []) + (before.map { ["before=\($0)"] } ?? []) + ["limit=\(limit)"]
				+ (filter.group.map { ["group=\($0.rawValue)"] } ?? []) + (filter.login.isEmpty ? [] : [.line("login=\(filter.login)")])
				+ (filter.search.isEmpty ? [] : [.line("search=\(filter.search)")]))
		case .setSettings(let values): ("SETSETTINGS", values.sorted { $0.key < $1.key }.map { .line("\($0.key)=\($0.value)") })

		case .trackerCategories: ("CATEGORIES", [])
		case .trackerServers: ("SERVERS", [])
		}
	}

	private static func reply(to id: EntryID?) -> [Argument] {
		id.map { ["reply=\($0)"] } ?? []
	}

	private static func attribute(_ pictures: [EntryID]) -> [Argument] {
		pictures.isEmpty ? [] : [.list("pictures=" + pictures.map(String.init).joined(separator: "\u{1D}"))]
	}

	private static func arguments(_ fields: [String], _ rights: RightChanges) -> [Argument] {
		(fields + [rights.attribute].compactMap(\.self)).map { .line($0) }
	}
}

private extension UserAccount {
	var arguments: [String] { [name, password.string, group] + privileges.arguments }
}

private extension GroupAccount {
	var arguments: [String] { [name] + privileges.arguments }
}
