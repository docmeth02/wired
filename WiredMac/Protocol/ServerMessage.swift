import Foundation

/// Everything a server or tracker says.
enum ServerMessage: Equatable, Sendable {
	case serverInfo(ServerInfo)
	/// With the begin of the last visit, if the server knows it.
	case loggedIn(UserID, lastVisit: Date? = nil)
	case newFile(NewFile)
	case pong
	case banner(Data?)
	/// What the server agrees to beyond Wired 1.1, or `nil` if this client can't use it.
	case agreement(Agreement?)
	/// The end of a command with a tag, and its error if it has failed. A list of entries can have more than were sent, and
	/// a page to the sysop is stored or not. The number is that of what was created.
	case commandEnded(Tag, ServerError?, hasMore: Bool = false, delivery: PageDelivery? = nil, created: EntryID? = nil, isWaiting: Bool = false,
		summary: AnswerSummary? = nil)

	case chat(ChatID, from: UserID, text: FormattedText, stamp: Stamp = Stamp(), pictures: [Picture] = [])
	case action(ChatID, from: UserID, text: FormattedText, stamp: Stamp = Stamp())
	case userJoined(ChatID, User)
	case userLeft(ChatID, UserID)
	case userChanged(UserChange)
	case userIconChanged(UserID, Icon?)
	case userKicked(UserID, by: UserID, reason: String)
	case userBanned(UserID, by: UserID, reason: String)
	case user(ChatID, User)
	case usersCompleted(ChatID)
	case userInfo(UserInfo)
	case topic(ChatID, Topic)

	case entry(StoredEntry)
	/// A new entry on a board.
	case entryAdded(StoredEntry)
	/// An entry with its new state, after it was edited or replaced by a placeholder.
	case entryChanged(StoredEntry)
	/// If it was a reply on a board, this also tells what is left of the topic.
	case entryRemoved(Place, EntryID, TopicState? = nil)
	case application(AccountApplication)
	/// Somebody has just applied for an account.
	case applicationAdded(AccountApplication)
	case connect(Connect)
	case profile(MemberProfile)
	/// Somebody has reacted to an entry of the chat or a board, now or earlier.
	case reactionChanged(ReactionChange)
	/// How far the user has read, and how many entries follow.
	case readMarker(Place, EntryID, unreadCount: Int)
	/// What the client knows about the entries may be wrong.
	case entriesOutdated(Place)
	case board(Board)
	/// The board is new for this user, or has changed.
	case boardChanged(Board)
	/// The board was deleted, or this user can't read it any more.
	case boardRemoved(EntryID)

	/// It can be a page to those who run the server.
	case message(from: UserID, text: FormattedText, date: Date? = nil, isPage: Bool = false, pageID: EntryID? = nil, pictures: [Picture] = [])
	case storedPage(StoredPage)
	case broadcast(from: UserID, text: String)

	case privateChatCreated(ChatID)
	case privateChatInvitation(ChatID, from: UserID)
	case privateChatDeclined(ChatID, by: UserID)

	case news(NewsPost)
	case newsCompleted
	case newsPosted(NewsPost)

	case file(RemoteFile)
	case filesCompleted(path: String, available: UInt64?)
	case fileInfo(RemoteFile, checksum: String, comment: String)
	case foundFile(RemoteFile)
	case searchCompleted

	/// The tag is that of the request, if the server has agreed to tell it.
	case transferReady(path: String, offset: UInt64, hash: String, tag: Tag? = nil)
	case transferQueued(path: String, position: UInt32, tag: Tag? = nil)
	case transferEnded(Tag, ServerError?)
	/// A picture can be transferred with this key.
	case pictureReady(EntryID, hash: String)
	/// The server has got a picture, or refused it.
	case pictureReceived(EntryID, ServerError?)

	/// The rights are missing if the server doesn't tell them.
	case privileges(Privileges, Set<Right>? = nil)
	case userAccount(UserAccount)
	case groupAccount(GroupAccount)
	case userAccountName(String)
	case userAccountsCompleted
	case groupAccountName(String)
	case groupAccountsCompleted
	case invitationCode(InvitationCode)
	case setting(ServerSetting)
	/// Somebody has changed a setting of the server.
	case settingChanged(ServerSetting)
	case activity(UserActivity)
	case userTransfer(UserTransfer)
	case ban(Ban)
	case event(ServerEvent)

	case trackerCategory(String)
	case trackerCategoriesCompleted
	case trackedServer(TrackedServer)
	case trackedServersCompleted

	case error(ServerError)

	/// Reads "NNN fields". Returns `nil` for messages that are malformed or unknown.
	init?(_ data: Data) {
		let digits = data.prefix(3)

		guard data.count >= 4, data.dropFirst(3).first == UInt8(ascii: " "),
			digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }

		let code = digits.reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
		let content = Data(data.dropFirst(4))

		// Text that is not UTF-8 stays readable instead of getting lost.
		guard let string = String(data: content, encoding: .utf8) ?? String(data: content, encoding: .isoLatin1),
			let message = try? Self(code: code, fields: Fields(string)) else { return nil }

		self = message
	}

	private init?(code: Int, fields: Fields) throws {
		switch code {
		case 200: self = .serverInfo(ServerInfo(fields))
		case 201: self = .loggedIn(try fields.number(0), lastVisit: fields.attributes(from: 1).date("last"))
		case 202: self = .pong
		case 203: self = .banner(fields.image(0))
		case 210: self = .agreement(Agreement(fields[0], parameters: fields[1]))
		case 211:
			let attributes = fields.attributes(from: 2)

			self = .commandEnded(try fields.number(0), ServerError(result: fields[1], attributes: attributes), hasMore: attributes.flag("more") == true,
				delivery: PageDelivery(attributes), created: attributes.entryID(), isWaiting: attributes.flag("waiting") == true,
				summary: AnswerSummary(attributes))

		case 300, 301:
			let attributes = fields.attributes(from: 3)
			let (chat, user, text) = (try fields.number(0) as ChatID, try fields.number(1) as UserID, fields.formattedText(2, attributes))
			let stamp = Stamp(attributes)

			self = code == 300 ? .chat(chat, from: user, text: text, stamp: stamp, pictures: Picture.all(in: attributes))
				: .action(chat, from: user, text: text, stamp: stamp)

		case 302: self = .userJoined(try fields.number(0), try User(fields))
		case 303: self = .userLeft(try fields.number(0), try fields.number(1))
		case 304: self = .userChanged(try UserChange(fields))
		case 305:
			let attributes = fields.attributes(from: 2)

			self = .message(from: try fields.number(0), text: fields.formattedText(1, attributes), date: attributes.date("time"),
				isPage: attributes.flag("page") == true, pageID: attributes.entryID(), pictures: Picture.all(in: attributes))

		case 306: self = .userKicked(try fields.number(0), by: try fields.number(1), reason: fields.line(2))
		case 307: self = .userBanned(try fields.number(0), by: try fields.number(1), reason: fields.line(2))
		case 308: self = .userInfo(try UserInfo(fields))
		case 309: self = .broadcast(from: try fields.number(0), text: fields.text(1))
		case 310: self = .user(try fields.number(0), try User(fields))
		case 311: self = .usersCompleted(try fields.number(0))
		case 320: self = .news(NewsPost(fields))
		case 321: self = .newsCompleted
		case 322: self = .newsPosted(NewsPost(fields))
		case 330: self = .privateChatCreated(try fields.number(0))
		case 331: self = .privateChatInvitation(try fields.number(0), from: try fields.number(1))
		case 332: self = .privateChatDeclined(try fields.number(0), by: try fields.number(1))
		case 340: self = .userIconChanged(try fields.number(0), fields.icon(1))
		case 341: self = .topic(try fields.number(0), Topic(fields))

		case 350: self = .entry(try StoredEntry(fields))
		case 352: self = .entryAdded(try StoredEntry(fields))
		case 353: self = .entryChanged(try StoredEntry(fields))
		case 354: self = .entryRemoved(try Place(fields[0]), try fields.number(1), TopicState(fields.attributes(from: 2)))
		case 355: self = .reactionChanged(try ReactionChange(fields))
		case 356: self = .readMarker(try Place(fields[0]), try fields.number(1), unreadCount: Int(try fields.number(2) as UInt32))
		case 357: self = .entriesOutdated(try Place(fields[0]))
		case 360: self = .board(try Board(fields))
		case 361: self = .boardChanged(try Board(fields))
		case 362: self = .boardRemoved(try fields.number(0))

		case 640: self = .application(try AccountApplication(fields))
		case 641: self = .applicationAdded(try AccountApplication(fields))
		case 370: self = .connect(try Connect(fields))
		case 371: self = .profile(try MemberProfile(fields))
		case 380: self = .storedPage(try StoredPage(fields))

		case 400: self = .transferReady(path: fields[0], offset: try fields.number(1), hash: fields[2],
			tag: fields.attributes(from: 3).number("tag"))
		case 401: self = .transferQueued(path: fields[0], position: try fields.number(1), tag: fields.attributes(from: 2).number("tag"))
		case 402: self = .fileInfo(try RemoteFile(fields), checksum: fields[5], comment: fields.text(6))
		case 403: self = .pictureReady(try fields.number(0), hash: fields[1])
		case 404: self = .pictureReceived(try fields.number(0), ServerError(result: fields[1], attributes: fields.attributes(from: 2)))
		case 405:
			let attributes = fields.attributes(from: 3)

			// Every request has a tag.
			guard let tag: Tag = attributes.number("tag") else { return nil }

			self = .transferEnded(tag, ServerError(result: fields[2], attributes: attributes))

		case 410: self = .file(try RemoteFile(fields))
		case 411: self = .filesCompleted(path: fields[0], available: fields.optionalNumber(1))
		case 420:
			let file = try RemoteFile(fields), attributes = fields.attributes(from: 5)

			if let number: UInt64 = attributes.number("id"), let found = attributes.date("found") {
				self = .newFile(NewFile(number: number, found: found, file: file))
			} else {
				self = .foundFile(file)
			}
		case 421: self = .searchCompleted

		case 500...599: self = .error(ServerError(code: ServerError.Code(rawValue: code), text: fields.line(0)))

		case 600:
			let attributes = fields.attributes(from: 3 + Privileges.fieldCount)

			self = .userAccount(UserAccount(name: fields[0], password: PasswordHash(received: fields[1]), group: fields[2],
				privileges: try Privileges(fields, from: 3), rights: AccountRights(attributes), inviter: attributes["inviter"]?.printableLine))

		case 601: self = .groupAccount(GroupAccount(name: fields[0], privileges: try Privileges(fields, from: 1),
			rights: AccountRights(fields.attributes(from: 1 + Privileges.fieldCount))))
		case 602: self = .privileges(try Privileges(fields), Set<Right>(fields.attributes(from: Privileges.fieldCount)))
		case 610: self = .userAccountName(fields[0])
		case 611: self = .userAccountsCompleted
		case 620: self = .groupAccountName(fields[0])
		case 621: self = .groupAccountsCompleted
		case 630: self = .invitationCode(try InvitationCode(fields))
		case 650: self = .setting(try ServerSetting(fields))
		case 651: self = .settingChanged(try ServerSetting(fields))
		case 660: self = .activity(try UserActivity(fields))
		case 661: self = .userTransfer(try UserTransfer(fields))
		case 662: self = .ban(try Ban(fields))
		case 670: self = .event(try ServerEvent(fields))

		case 710: self = .trackerCategory(fields.line(0))
		case 711: self = .trackerCategoriesCompleted
		case 720: self = .trackedServer(TrackedServer(fields))
		case 721: self = .trackedServersCompleted

		default: return nil
		}
	}
}
