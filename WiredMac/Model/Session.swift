import CoreGraphics
import Foundation
import Observation

/// The pages of a server.
enum SessionPage: Hashable {
	case chat
	case privateChat(Chat.ID)
	case messages
	case news
	case boards
	case files
	case search
	case transfers
	case accounts
	case codes
	/// The stored pages to the sysop.
	case pages
	/// Who wants an account.
	case applications
	/// The last logins.
	case connects
	case newFiles
	/// The settings of the server.
	case serverSettings
	case monitor
	case eventLog

	/// Whether only some users have it.
	var needsPermission: Bool {
		[.news, .boards, .accounts, .codes, .applications, .pages, .connects, .newFiles, .serverSettings, .monitor, .eventLog].contains(self)
	}
}

/// A server that the user has logged in to. It stays when the connection is lost, and can connect again.
@MainActor @Observable
final class Session: Identifiable {
	enum Status {
		case connected
		case lost
		/// Will connect again in a moment.
		case waiting
		case reconnecting
	}

	struct Invitation: Identifiable {
		let chatID: ChatID
		let person: Person
		/// Whether the user has seen it above a page.
		var isSeen = false

		var id: ChatID { chatID }
	}

	/// More users are not shown. All chats have the same ones.
	private static let maximumPeople = 10_000
	private static let maximumInvitations = 30
	private static let maximumInvitationsOfUser = 3

	let id = UUID()
	let address: ServerAddress
	private(set) var credentials: Credentials
	var bookmarkID: Bookmark.ID? {
		didSet { rememberServerName() }
	}

	/// What the user has chosen for a server without a bookmark.
	private var ownDisplay = ServerDisplay()

	private(set) var status = Status.connected
	/// Why there is no connection, as far as it is known.
	private(set) var lossReason = ""
	/// Whether the server has refused the login the last time.
	private(set) var isLoginRefused = false
	private(set) var userID: UserID
	private(set) var serverInfo: ServerInfo {
		didSet { rememberServerName() }
	}
	/// What can be used beyond Wired 1.1. Without it, everything is as in that version.
	private(set) var agreement: Agreement?
	/// The picture of the server, after `loadBanner()`.
	private(set) var banner: CGImage?
	private(set) var security: LinkSecurity
	/// Whether the certificate is trusted since this login.
	private(set) var hasNewCertificate: Bool
	/// What the user may do beyond the privileges, if the server tells it.
	private(set) var rights: Set<Right>?
	/// Those that the server has turned out not to know, although its agreement suggests it.
	private var unknownRights: Set<Right> = []
	private(set) var privileges = Privileges() {
		didSet {
			if !privileges.getUserInfo {
				inspect(nil)
			}
		}
	}

	let publicChat: Chat
	private(set) var privateChats: [Chat] = []
	private var allInvitations: [Invitation] = []
	let messages = Messages()
	/// What is typed for everybody but not sent.
	var broadcastDraft = ""
	let news = News()
	@ObservationIgnored private(set) lazy var files = Files(session: self)
	@ObservationIgnored private(set) lazy var search = FileSearch(session: self)
	@ObservationIgnored private(set) lazy var transfers = Transfers(session: self, settings: settings, reservedPaths: reservedPaths, alerts: alerts)

	/// The stored part of the public chat.
	@ObservationIgnored private(set) lazy var archive = ChatArchive(session: self, chat: publicChat)

	@ObservationIgnored private(set) lazy var boards = Boards(session: self)
	@ObservationIgnored private(set) lazy var accounts = Accounts(session: self, alerts: alerts)
	@ObservationIgnored private(set) lazy var codes = InvitationCodes(session: self, alerts: alerts)
	@ObservationIgnored private(set) lazy var applications = Applications(session: self, alerts: alerts)
	@ObservationIgnored private(set) lazy var pages = StoredPages(session: self, alerts: alerts)
	@ObservationIgnored private(set) lazy var newFiles = NewFiles(session: self)
	@ObservationIgnored private(set) lazy var pictures = Pictures(session: self, cache: pictureCache)
	@ObservationIgnored private(set) lazy var pictureUploads = PictureUploads(session: self)
	@ObservationIgnored private(set) lazy var connects = Connects(session: self, alerts: alerts)

	@ObservationIgnored private(set) lazy var configuration = ServerConfiguration(session: self, alerts: alerts)
	@ObservationIgnored private(set) lazy var monitor = Monitor(session: self, alerts: alerts)
	@ObservationIgnored private(set) lazy var eventLog = EventLog(session: self, alerts: alerts)

	/// How many times the user has connected to this server.
	@ObservationIgnored private(set) var connectionCount = 0

	/// The user whose details are shown, and the details when they have come.
	private(set) var inspectedPerson: Person?
	private(set) var inspectedInfo: UserInfo?
	private(set) var isLoadingUserInfo = false

	/// The page that the user sees, or `nil` if it is hidden.
	@ObservationIgnored var shownPage: SessionPage? {
		didSet { updateShownPage() }
	}

	/// Called when the user connects again, who may still be typing in the settings.
	@ObservationIgnored var finishEdits: () -> Void = {}
	/// The login and password that the bookmark has now, if there is one.
	@ObservationIgnored var savedCredentials: () async throws -> Credentials? = { nil }
	/// Called when the server has accepted the login after a reconnect.
	@ObservationIgnored var didReconnect: () -> Void = {}
	/// Called with what the user may want to be told about, and the page where it is.
	@ObservationIgnored var report: (EventKind, _ text: String, SessionPage) -> Void = { _, _, _ in }
	/// Called when the user leaves files whose changed details are not saved.
	@ObservationIgnored var askToSave: (FileDetails.Unsaved) -> Void = { _ in }
	/// Called when the server has taken a new password.
	@ObservationIgnored var didChangePassword: (_ login: String, _ password: String) -> Void = { _, _ in }
	/// Called when there is a new page to see, with whether the user has asked for it.
	@ObservationIgnored var show: (SessionPage, _ isWanted: Bool) -> Void = { _, _ in }

	let settings: Settings
	private let certificates: CertificateStore
	private let alerts: AlertQueue
	private let reservedPaths: ReservedPaths
	private let pictureCache: PictureCache?

	/// Everybody on the server.
	@ObservationIgnored private var people: [UserID: Person] = [:] {
		didSet {
			iconRevision += 1

			if ownPerson !== people[userID] {
				ownPerson = people[userID]

				if ownPerson != nil {
					memberRightsChanged()
				}
			}
		}
	}

	/// Counts what can change the picture of anybody, also of authors who are not online.
	private(set) var iconRevision = 0
	private let memberIcons: MemberIcons

	/// The user of this client, as the server sees it. The server sends it after the rights.
	private(set) var ownPerson: Person?

	@ObservationIgnored private var link: Link
	/// Follows the connection, or makes a new one.
	@ObservationIgnored private var work: Task<Void, Never>?
	@ObservationIgnored private var requests: any Requests
	/// Whether the user has typed other credentials for this session. They count until the server refuses them.
	@ObservationIgnored private var hasTypedCredentials = false
	/// Whether the user was kicked or banned.
	@ObservationIgnored private var wasRemoved = false
	/// Whether this session is over, whatever still happens.
	@ObservationIgnored private var isClosed = false
	@ObservationIgnored private var loadsNewsAgain = false
	/// Whether the news were requested since the connection began.
	@ObservationIgnored private var hasLoadedNews = false
	/// Whether the server has not answered yet whether it takes the new text of a line.
	@ObservationIgnored private var isSavingLine = false
	/// The reactions that the server has not answered yet.
	@ObservationIgnored var openReactions: Set<ReactionTarget> = []
	/// Those that a view shows.
	@ObservationIgnored let reactorLists = NSHashTable<ReactorList>.weakObjects()
	/// The profile as the settings had it when it was sent.
	@ObservationIgnored private var sentProfile: Profile
	@ObservationIgnored private let reconnectDelay: ClosedRange<Double>

	init(_ login: Login, acceptsCertificate: Bool = false, address: ServerAddress, credentials: Credentials, settings: Settings,
		certificates: CertificateStore, alerts: AlertQueue, reservedPaths: ReservedPaths, pictureCache: PictureCache? = nil, memberIconCache: MemberIconCache? = nil,
		reconnectDelay: ClosedRange<Double> = 10...30) {
		self.address = address
		self.credentials = credentials
		self.settings = settings
		self.certificates = certificates
		self.alerts = alerts
		self.reservedPaths = reservedPaths
		self.pictureCache = pictureCache
		memberIcons = MemberIcons(server: address, cache: memberIconCache)
		self.reconnectDelay = reconnectDelay
		link = login.link
		userID = login.userID
		serverInfo = login.serverInfo
		requests = PingedRequests(login.link) { false }
		security = login.link.security
		hasNewCertificate = acceptsCertificate || login.link.isNewServer
		sentProfile = login.profile
		publicChat = Chat(Chat.publicID) { [settings] in settings.ignores($0) }
		publicChat.archive = archive
		memberIcons.didLoad = { [weak self] in self?.iconRevision += 1 }
		messages.didShow = { [weak self] in self?.pages.markAsSeen($0.messages.compactMap(\.pageID)) }
		begin(login, acceptsCertificate: acceptsCertificate)
	}

	private(set) var bookmark: Bookmark? {
		get { settings.bookmarks.first { $0.id == bookmarkID } }
		set {
			if let newValue {
				settings.bookmarks[like: newValue] = newValue
			}
		}
	}

	var names: ServerNames {
		ServerNames(bookmark: bookmark?.name ?? "", server: serverInfo.name, address: address.displayName, chosen: display.name)
	}

	/// The name that is shown.
	var name: String { names.label }

	/// How the sidebar shows the server. The bookmark keeps it for the next time.
	var display: ServerDisplay {
		get { bookmark?.display ?? ownDisplay }
		set {
			if bookmark == nil {
				ownDisplay = newValue
			} else {
				bookmark?.display = newValue
			}
		}
	}

	/// Lets the bookmark have the same name without a connection.
	private func rememberServerName() {
		if let bookmark, bookmark.address.key == address.key, bookmark.serverName != serverInfo.name {
			self.bookmark?.serverName = serverInfo.name
		}
	}

	var isConnected: Bool {
		status == .connected
	}

	/// The version of the protocol that is used.
	var protocolVersion: String {
		agreement?.parameters.protocolVersion ?? serverInfo.protocolVersion.description
	}

	/// The invitations of users who are not ignored.
	var invitations: [Invitation] {
		allInvitations.filter { !settings.ignores($0.person) }
	}

	/// What was sent to the user and not seen yet. The public chat is for all.
	var unreadCount: Int {
		messages.unreadCount + (hasNews ? news.unreadCount : 0) + boards.unreadCount + pages.unreadCount + applications.list.count + privateChats.reduce(0) { $0 + $1.unreadCount } + invitations.count { !$0.isSeen }
	}

	/// The transfers that end with the connection.
	var runningTransferCount: Int {
		transfers.transfers.count(where: \.isActive)
	}

	// MARK: - Connection

	private func begin(_ login: Login, acceptsCertificate: Bool) {
		link = login.link
		userID = login.userID
		serverInfo = login.serverInfo
		agreement = login.agreement
		unknownRights = []
		requests = makeRequests(for: login)
		requests.handler = self
		security = login.link.security
		hasNewCertificate = acceptsCertificate || login.link.isNewServer
		sentProfile = login.profile
		wasRemoved = false
		lossReason = ""
		isLoginRefused = false
		status = .connected
		connectionCount += 1
		settings.statistics.connectionBegan()

		if hasNewCertificate {
			publicChat.note(String(localized: "The certificate of \(address.hostAndPort) is trusted from now on, SHA-256 fingerprint: \(security.fingerprint)"))
		}

		memberIcons.connectionBegan(store: agreement?.parameters.store)
		updateFormatting()
		publicChat.setTopic(nil)
		send(.privileges)
		send([.who(Chat.publicID)], for: .publicUsers)
		hasLoadedNews = false

		if !usesBoards {
			loadNews()
		}

		work = Task { [link] in
			login.firstMessages.forEach(receive)

			do {
				for try await messages in link.messages {
					messages.forEach(receive)
				}
			} catch {
				lose(error)
			}
		}

		pictures.connectionBegan()
		archive.connectionBegan()
		boards.connectionBegan()
		updateNewsPage()
		files.connectionBegan()
		transfers.connectionBegan()
		accounts.connectionBegan()
		codes.connectionBegan(store: agreement?.parameters.store)
		applications.connectionBegan()
		newFiles.connectionBegan(lastVisit: login.lastVisit)

		updatePageStore()
	}

	private func updatePageStore() {
		if pages.connectionBegan(store: agreement?.parameters.store) {
			messages.forgetPageIDs()
		}
	}

	private func makeRequests(for login: Login) -> any Requests {
		if let agreement = login.agreement {
			TaggedRequests(login.link, agreement: agreement)
		} else {
			PingedRequests(login.link) { [weak self] in self?.transfers.isWaitingForServer == true }
		}
	}

	private func lose(_ error: any Error) {
		guard !isClosed, isConnected else { return }

		if lossReason.isEmpty {
			lossReason = error.reasonOrTitle
		}

		archive.connectionEnded()
		boards.connectionEnded()
		pictures.connectionEnded()
		pictureUploads.connectionEnded()
		status = .lost
		link.close()
		settings.statistics.connectionEnded()
		endExchanges()

		for chat in privateChats {
			chat.end(in: self)
		}

		people = [:]
		allInvitations = []
		inspect(nil)
		isLoadingUserInfo = false
		loadsNewsAgain = false
		news.stopLoading()
		files.connectionEnded()
		newFiles.connectionEnded()
		transfers.connectionEnded()
		publicChat.removePeople()
		publicChat.note(String(localized: "Lost connection to \(name)"))
		report(.disconnected, String(localized: "Disconnected from \(name)"), .chat)

		reconnectAutomatically()
	}

	private func reconnectAutomatically() {
		guard !wasRemoved, settings.reconnectsAutomatically || bookmark?.reconnectsAutomatically == true else { return }

		let delay = Double.random(in: reconnectDelay)

		publicChat.note(String(localized: "Reconnecting to \(name) in \(Int(delay.rounded())) seconds…"))
		status = .waiting

		work = Task {
			if (try? await Task.sleep(for: .seconds(delay))) != nil {
				await reconnect(accepting: nil)
			}
		}
	}

	/// Connects again after the connection was lost, if necessary with another password.
	func reconnect(with credentials: Credentials? = nil) {
		finishEdits()
		reconnect(with: credentials, accepting: nil)
	}

	private func reconnect(with credentials: Credentials?, accepting change: CertificateChange?) {
		guard !isClosed, !isConnected, status != .reconnecting || credentials != nil && credentials != self.credentials else { return }

		if let credentials {
			self.credentials = credentials
			hasTypedCredentials = true
		}

		work?.cancel()
		status = .reconnecting
		publicChat.note(String(localized: "Reconnecting to \(name)…"))
		work = Task {
			await reconnect(accepting: change)
		}
	}

	private func reconnect(accepting change: CertificateChange?) async {
		status = .reconnecting

		do {
			if let change {
				try await certificates.accept(change)
			}

			if !hasTypedCredentials, let saved = try await savedCredentials() {
				try Task.checkCancellation()
				credentials = saved
			}

			let login = try await Login(to: address, with: credentials, as: settings.profile(for: bookmarkID), certificates: certificates)

			try Task.checkCancellation()
			begin(login, acceptsCertificate: change != nil)
			// The user may have changed the profile during the login.
			sendProfile()
			publicChat.note(String(localized: "Reconnected to \(name)"))
			report(.connected, String(localized: "Connected to \(name)"), .chat)
			didReconnect()
		} catch {
			guard !Task.isCancelled else { return }

			let explanation = credentials.explain(error, for: bookmark)

			status = .lost
			lossReason = explanation.reasonOrTitle
			isLoginRefused = error.isRefusedLogin

			if isLoginRefused {
				hasTypedCredentials = false
			}

			if case LinkError.certificateChanged(let change) = error {
				alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) { [weak self] in
					self?.reconnect(with: nil, accepting: change)
				}))
			} else if error is KeychainError {
				// The next attempt would ask the user again.
				alerts.show(error, of: name)
			} else {
				publicChat.note(explanation.fullDescription)

				if !(error is ServerError) {
					reconnectAutomatically()
				}
			}
		}
	}

	/// Tells the server what the user has changed in the settings since the last time. What was changed in the chat stays.
	func sendProfile() {
		let profile = settings.profile(for: bookmarkID)

		guard isConnected, profile != sentProfile else { return }

		if profile.nick != sentProfile.nick {
			send(.nick(profile.nick))
		}

		if serverInfo.protocolVersion >= 1.1 {
			if profile.status != sentProfile.status {
				send(.status(profile.status))
			}

			if profile.image != sentProfile.image {
				send(.icon(profile.image ?? Data()))
			}
		}

		sentProfile = profile
	}

	func loadBanner() {
		if isConnected, serverInfo.protocolVersion >= 1.1 {
			send(.banner)
		}
	}

	/// Ends the connection for good.
	func close() {
		if isConnected {
			archive.connectionEnded()
			boards.connectionEnded()
			settings.statistics.connectionEnded()
		}

		isClosed = true
		status = .lost
		work?.cancel()
		inspect(nil)
		pictures.connectionEnded()
		pictureUploads.connectionEnded()
		transfers.close()
		endExchanges()
		link.close()
	}

	/// Whether the user has changed something and not saved it.
	var hasUnsavedChanges: Bool {
		accounts.hasChanges || files.details.hasChanges || search.details.hasChanges
	}

	/// Whether the user has chosen pictures that were not sent yet, or not completely.
	var hasUnsentPictures: Bool {
		([publicChat] + privateChats).contains(where: \.pictures.hasPictures) || messages.conversations.contains(where: \.pictures.hasPictures) || boards.hasUnsentPictures
	}

	/// Whether the user has typed or chosen something and not sent it.
	var hasDrafts: Bool {
		hasUnsentPictures || ([publicChat] + privateChats).contains { !$0.draft.isEmpty || $0.topicDraft != nil || $0.editing != nil }
			|| messages.conversations.contains { !$0.draft.isEmpty } || boards.hasDrafts || !news.draft.isEmpty || !broadcastDraft.isEmpty
	}

	// MARK: - Commands

	private func send(_ command: Command) {
		guard isConnected else { return }

		requests.send(command)
	}

	/// Sends what the user has typed. Calls `restore` if the server refuses it or can't tell any more what became of it.
	private func send(_ command: Command, restore: @escaping () -> Void) {
		guard hasCertainErrors else { return send(command) }

		Task {
			do {
				try await perform([command])
			} catch {
				restore()

				// The session itself shows that the connection is lost.
				if !(error is LinkError) {
					show(error)
				}
			}
		}
	}

	private func send(_ commands: [Command], for purpose: Request.Purpose) {
		if isConnected {
			requests.send(commands, for: Request(purpose))
		}
	}

	/// Sends commands and waits until the server has replied to all of them. Throws the first error, after which the
	/// server has still done what the other commands ask for. If the task is cancelled, this returns at once.
	/// `transferTag` is called with the tag of a transfer, if the server names it with its tag later.
	func perform(_ commands: [Command], ignoring ignoredError: ServerError.Code? = nil,
		receive: @escaping (ServerMessage) -> Void = { _ in }, transferTag: @escaping (Tag) -> Void = { _ in }) async throws {
		try Task.checkCancellation()

		guard isConnected else { throw LinkError.closedByServer }

		let exchange = Exchange(commands, ignoring: ignoredError, receive: receive, transferTag: transferTag)

		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { continuation in
				exchange.start(continuation)
				requests.send(commands, for: Request(.exchange(exchange)))
			}
		} onCancel: {
			Task { @MainActor in exchange.cancel() }
		}
	}

	private func endExchanges() {
		let unfinished = requests.unfinished

		requests.removeAll()

		for case .exchange(let exchange) in unfinished.map(\.purpose) {
			exchange.fail(with: LinkError.closedByServer)
		}
	}

	/// Whether each error belongs to the command that has caused it. Otherwise it can also be about a transfer in the queue of the server.
	var hasCertainErrors: Bool {
		agreement != nil
	}

	/// Says what the user has typed in a chat, or does what it asks for.
	func submit(_ text: FormattedText, in chat: Chat) {
		guard isConnected, !chat.hasEnded, !text.isEmpty || chat.pictures.hasPictures || chat.editing?.hasPictures == true, !hasTooMuchFormatting(text) else { return }

		let draft = text, text = usable(text)

		guard chat.editing == nil else { return saveEditedLine(text, in: chat) }

		let input = ChatInput(text)

		// Anything else can't have pictures, which stay for the next line.
		if case .say(let words) = input, chat.pictures.hasPictures {
			return say(words, with: chat.pictures, in: chat, draft: draft)
		}

		guard !text.isEmpty else { return }

		if case .invalid(let reason) = input {
			return chat.refuse(text, because: reason)
		}

		chat.send(text)

		switch input {
		case .say(let text): say(text, in: chat, answering: takeAnswered(of: chat), draft: draft)
		case .action(let text): send(text, in: chat, answering: takeAnswered(of: chat), draft: draft, isAction: true)
		case .execute(let command): execute(command, in: chat)
		case .nick(let nick): send(.nick(nick))
		case .status(let status): send(.status(status))
		case .clear: chat.clear()
		case .topic(let topic): send(.topic(chat.chatID, topic))
		case .broadcast(let text): send(.broadcast(text))
		case .ping: send([.ping], for: .measurement(.now, chat))
		case .statistics: say(FormattedText(settings.statistics.text()), in: chat)
		case .invalid: break
		}
	}

	private func say(_ text: FormattedText, in chat: Chat, answering number: EntryID? = nil, draft: FormattedText = FormattedText()) {
		send(text, in: chat, answering: number, draft: draft, isAction: false)
		settings.statistics.addChat(text.string)
	}

	/// Everything stays in the field until the server has taken it.
	private func say(_ text: FormattedText, with pictures: PictureDraft, in chat: Chat, draft: FormattedText) {
		let parts = messages(in: text), answered = canAnswerLines(of: chat) ? chat.answered : nil

		Task {
			let outcome = await pictures.send(with: self, needing: answered == nil ? .none : .answered) { [self] pictures in
				try await perform([.say(chat.chatID, parts.first ?? FormattedText(), answering: answered?.number, pictures: pictures.map(\.id))])
			}

			if outcome != .failed, chat.answered?.number == answered?.number {
				chat.endAnswering()
			}

			guard outcome == .sent else { return }

			parts.dropFirst().forEach { send(.say(chat.chatID, $0)) }
			settings.statistics.addChat(text.string)
			chat.finishSending(draft)
		}
	}

	/// If the text has to be divided, only its beginning is the reply. If what it answers is gone, all comes back that was refused.
	private func send(_ text: FormattedText, in chat: Chat, answering number: EntryID?, draft: FormattedText, isAction: Bool) {
		let parts = messages(in: text)
		let commands = parts.enumerated().map { index, part in
			let number = index == 0 ? number : nil

			return isAction ? Command.me(chat.chatID, part, answering: number) : .say(chat.chatID, part, answering: number)
		}

		guard number != nil else { return commands.forEach { send($0) } }

		// All are sent at once, so that nothing gets between them.
		let attempts = commands.map { command in Task { try await perform([command]) } }

		Task {
			var refused: [FormattedText] = [], errors: [ServerError] = []

			for (part, attempt) in zip(parts, attempts) {
				// The session itself shows that the connection is lost.
				if case .failure(let error as ServerError) = await attempt.result {
					refused.append(part)
					errors.append(error)
				}
			}

			if errors.contains(where: { $0.code == .notFound }) {
				let text = refused.reversed().reduce(into: FormattedText()) { $0.restore($1) }

				chat.takeBack(refused.count == parts.count ? draft : ChatInput.typed(text, isAction: isAction), because: Chat.AnsweredIsGone().explanation)
			}

			if let error = errors.first(where: { $0.code != .notFound }) {
				show(error)
			}
		}
	}

	private func takeAnswered(of chat: Chat) -> EntryID? {
		defer { chat.endAnswering() }

		return canAnswerLines(of: chat) ? chat.answered?.number : nil
	}

	/// The parts of a text that the server takes as one message each, without empty lines around them. In Wired 1.1, it
	/// divides the lines itself.
	private func messages(in text: FormattedText) -> [FormattedText] {
		guard usesEntries, let agreement else { return [text] }

		let text = text.plain()
		let lines = text.lines.map(\.range)
		let count = agreement.parameters.lineCount

		return stride(from: 0, to: lines.count, by: count)
			.map { text[lines[$0].lowerBound..<lines[min($0 + count, lines.count) - 1].upperBound].withoutEmptyEnds }
			.filter { !$0.isEmpty }
	}

	private func execute(_ command: String, in chat: Chat) {
		Task {
			do {
				let output = try await ShellCommand.output(of: command)

				if !output.isEmpty, !chat.hasEnded {
					say(FormattedText(String(output.prefix(ChatInput.characterLimit))), in: chat)
				}
			} catch {
				chat.note(error.localizedDescription)
			}
		}
	}

	/// Whether the server knows types of folders and comments, and the user may change them.
	var canSetFolderKinds: Bool {
		privileges.alterFiles && serverInfo.protocolVersion >= 1.1
	}

	func setTopic(_ topic: FormattedText, of chat: Chat) {
		chat.topicDraft = nil
		send(.topic(chat.chatID, usable(topic))) { chat.topicDraft = topic }
	}

	func canSetTopic(of chat: Chat) -> Bool {
		isConnected && !chat.hasEnded && (!chat.isPublic || privileges.setTopic)
	}

	// MARK: - Formatting

	/// Whether the server takes text with formatting from this user, also if the connection is lost at the moment. A server
	/// that doesn't tell the rights lets everybody do it.
	var takesFormatting: Bool {
		agreement?.capabilities.contains(.style) == true && has(.styleText)
	}

	/// Whether the lines of a text in a chat stay together, and are not messages of their own.
	var takesLinesInChat: Bool {
		usesEntries && (agreement?.parameters.lineCount ?? 1) > 1
	}

	/// The text as the server takes it from this user.
	func usable(_ text: FormattedText) -> FormattedText {
		takesFormatting ? text : text.withoutFormatting
	}

	/// What the user has to know if the server would refuse a text because of its formatting.
	func formattingProblem(of text: FormattedText) -> String? {
		takesFormatting && hasTooMuchFormatting(text) ? String(localized: "This text has too much formatting to send it.") : nil
	}

	private func hasTooMuchFormatting(_ text: FormattedText) -> Bool {
		guard let agreement, !text.styles.isEmpty else { return false }

		let text = text.plain()

		return text.styles.count > agreement.parameters.styleCount || TextStyle.isTooLong(text.attribute)
			|| text.fallback.utf8.count > agreement.parameters.textLength
	}

	/// What was typed before must not have formatting that the server doesn't take, for example after it was replaced by an older one.
	private func updateFormatting() {
		for chat in [publicChat] + privateChats where chat.takesFormatting != takesFormatting {
			chat.takesFormatting = takesFormatting
		}

		if !takesFormatting {
			for conversation in messages.conversations where !conversation.draft.styles.isEmpty {
				conversation.draft = conversation.draft.withoutFormatting
			}

			boards.removeFormatting()
		}
	}

	// MARK: - Stored chat

	/// Whether the server numbers what it stores, and tells when it was said.
	private var usesEntries: Bool {
		agreement?.capabilities.contains(.entries) == true
	}

	/// What the user may read of the chat before the login. Usually members may read all of it.
	var historyAccess: HistoryAccess {
		has(.readHistory) ? .all : has(.readLatest) ? .latest : .none
	}

	/// How many seconds the clock of the server is ahead.
	var serverTimeOffset: TimeInterval {
		agreement?.parameters.clockDifference ?? 0
	}

	/// Whether lines of this chat can be edited and deleted at all.
	func hasChangeableLines(_ chat: Chat) -> Bool {
		isConnected && chat.isPublic && agreement.map { $0.capabilities.contains(.change) && $0.parameters.historyDuration > 0 } == true
	}

	func canEdit(_ line: Transcript.Entry, in chat: Chat) -> Bool {
		guard hasChangeableLines(chat), line.number != nil, line.isOwn, line.content.nick != nil, let agreement else { return false }

		return Date.now.addingTimeInterval(serverTimeOffset).timeIntervalSince(line.date) < Double(agreement.parameters.editDuration)
	}

	func canDelete(_ line: Transcript.Entry, in chat: Chat) -> Bool {
		guard hasChangeableLines(chat), line.number != nil, !line.isPlaceholder else { return false }

		return canEdit(line, in: chat) || has(.moderate)
	}

	/// Whether the user can answer single lines of this chat.
	func canAnswerLines(of chat: Chat) -> Bool {
		hasChangeableLines(chat) && agreement?.has(.change, version: 2) == true
	}

	func canAnswer(_ line: Transcript.Entry, in chat: Chat) -> Bool {
		canAnswerLines(of: chat) && line.number != nil
	}

	/// The last line that somebody else has said, if it can be answered.
	func lastAnswerableLine(in chat: Chat) -> Transcript.Entry? {
		chat.transcript.entries.last { $0.isFromOthers && canAnswer($0, in: chat) }
	}

	/// The last line that the user has said, if it can still be edited.
	func lastEditableLine(in chat: Chat) -> Transcript.Entry? {
		chat.transcript.entries.last { $0.isOwn && $0.content.nick != nil }.flatMap { canEdit($0, in: chat) ? $0 : nil }
	}

	/// Whether the time for editing the last line of the user is over.
	func isLastLineTooOld(in chat: Chat) -> Bool {
		guard hasChangeableLines(chat), let agreement, agreement.parameters.editDuration > 0,
			let line = chat.transcript.entries.last(where: { $0.isOwn && $0.content.nick != nil }) else { return false }

		return line.number != nil && !canEdit(line, in: chat)
	}

	/// The next line of the user before or after the one that is being edited, if it can be edited as well.
	func nextEditableLine(in chat: Chat, isForward: Bool) -> Transcript.Entry? {
		let lines = chat.transcript.entries

		guard let number = chat.editing?.number, let index = lines.lastIndex(where: { $0.number == number }) else { return nil }

		func isOwn(_ line: Transcript.Entry) -> Bool { line.isOwn && line.content.nick != nil }

		return (isForward ? lines[(index + 1)...].first(where: isOwn) : lines[..<index].last(where: isOwn)).flatMap { canEdit($0, in: chat) ? $0 : nil }
	}

	private func saveEditedLine(_ text: FormattedText, in chat: Chat) {
		guard let editing = chat.editing, !isSavingLine else { return }
		guard text != editing.text else { return chat.endEditing() }

		isSavingLine = true

		let typed = chat.draft
		let line = takesLinesInChat ? text.withoutEmptyEnds : text.plain(isLine: true)

		Task {
			defer { isSavingLine = false }

			// Otherwise the text stays in the field.
			if await change(editing.number, in: chat, with: .edit(editing.number, line)), chat.editing?.number == editing.number {
				chat.finishEditing(savedAs: line, typed: typed)
			}
		}
	}

	func delete(_ line: Transcript.Entry) {
		if let number = line.number {
			Task { await change(number, in: publicChat, with: .deleteEntry(number)) }
		}
	}

	/// Returns whether the server has done it. The user is told about a refusal.
	@discardableResult
	private func change(_ number: EntryID, in chat: Chat, with command: Command) async -> Bool {
		do {
			try await perform([command])

			return true
		} catch {
			// The chat already says when the connection was lost.
			if let error = error as? ServerError {
				show(error)

				// The server doesn't tell when a line has become too old for it.
				if error.code == .notFound {
					chat.removeStoredLine(number)
				}
			}

			return false
		}
	}

	func sendReadMarker(_ number: EntryID) {
		send(.seen(.chat(Chat.publicID), number))
	}

	func sendReadMarkers(_ markers: [Place: EntryID]) {
		markers.forEach { send(.seen($0.key, $0.value)) }
	}

	// MARK: - Rights

	/// Whether the user may do something beyond the privileges. A server that doesn't tell the rights derives them from those.
	func has(_ right: Right) -> Bool {
		rights?.contains(right) ?? right.isDerived(from: privileges, isMember: isMember)
	}

	/// Whether the user has an account of their own, and doesn't share one with other guests.
	var isMember: Bool {
		ownPerson?.isMember == true
	}

	/// Whether the server considers the user idle. Most commands end that, so nothing may send them by itself.
	var isIdle: Bool {
		ownPerson?.isIdle == true
	}

	/// The login as the server knows it.
	var login: String {
		ownPerson?.login ?? credentials.login
	}

	/// What the user can give to others.
	var power: Power {
		Power(privileges: privileges, rights: agreement?.capabilities.contains(.rights) == true ? rights ?? [] : nil,
			knownRights: Right.allCases.filter { right in agreement.map(right.isKnown) != false && !unknownRights.contains(right) })
	}

	/// The server has ignored a right.
	func removeKnownRight(_ right: Right) {
		unknownRights.insert(right)
	}

	var hasNewFiles: Bool {
		agreement?.has(.files) == true
	}

	/// Whether members have a profile on this server.
	var hasProfiles: Bool {
		agreement?.has(.profile) == true
	}

	var canSeeConnects: Bool {
		hasProfiles && has(.readConnects)
	}

	/// Whether the server lists the logins of the user for nobody, whatever the own profile says.
	var isHiddenByServer: Bool {
		hasProfiles && has(.hideActivity)
	}

	/// Whether the user can change more in the own profile than whether it is hidden.
	var canEditProfile: Bool {
		hasProfiles && isMember && has(.editProfile)
	}

	/// Whether somebody has a profile that the user can see now. Guests have none.
	func hasProfile(isMember: Bool?) -> Bool {
		isConnected && hasProfiles && isMember == true
	}

	func profile(of login: String) async throws -> MemberProfile {
		var profile: MemberProfile?

		try await perform([.profile(login: login)]) { message in
			if case .profile(let answer) = message {
				profile = answer
			}
		}

		guard let profile else { throw ServerError(code: .notFound, text: "") }

		return profile
	}

	var canDecideApplications: Bool {
		agreement?.has(.account, version: 2) == true && has(.approveAccounts)
	}

	var canSeeCodes: Bool {
		agreement?.capabilities.contains(.account) == true && (has(.invite) || has(.approveAccounts))
	}

	var canAnswerPages: Bool {
		agreement?.capabilities.contains(.page) == true && has(.answerPages)
	}

	var canPage: Bool {
		isConnected && agreement?.capabilities.contains(.page) == true && has(.pageSysop)
	}

	/// Whether everything that an account has written can be deleted with it.
	var canDeleteAuthors: Bool {
		isConnected && agreement?.capabilities.contains(.change) == true && has(.moderate)
	}

	var canChangePassword: Bool {
		isConnected && agreement?.capabilities.contains(.account) == true && isMember && has(.changePassword)
	}

	/// Whether somebody has logged in as a member with this account.
	func hasMemberOnline(as account: AccountID) -> Bool {
		account.kind == .user && publicChat.people.contains { $0.login == account.name && $0.isMember == true }
	}

	/// Whether this is a guest who can get an account.
	var canRegister: Bool {
		isConnected && ownPerson?.isMember == false && agreement.map { $0.registration != .off } == true
	}

	/// The time after a while by the clock of the server.
	func serverDate(after duration: Duration) -> Date {
		Date.now.addingTimeInterval(serverTimeOffset + duration / .seconds(1))
	}

	/// Changes the password of the user, which the next login needs.
	func changePassword(from old: String, to new: String) async throws {
		try await perform([.changePassword(from: PasswordHash(password: old), to: PasswordHash(password: new))])
		credentials.password = new
		didChangePassword(credentials.login, new)
	}

	/// Somebody has changed the password of the login with this client.
	func adoptPassword(_ password: String) {
		credentials.password = password
	}

	/// Calls those who run the server.
	func page(_ text: String) async throws -> PageDelivery {
		var delivery = PageDelivery(isStored: false, isActive: false)

		try await perform([.page(text)]) { message in
			if case .commandEnded(_, _, _, let reported?, _, _, _) = message {
				delivery = reported
			}
		}

		// The user gets no message about the own page.
		if delivery.isStored {
			pages.load()
		}

		return delivery
	}

	// MARK: - Users

	/// Whether this is the user with this or another client. All guests have the same account.
	private func isSameUser(_ id: UserID) -> Bool {
		guard id != userID else { return true }
		guard usesEntries, let person = people[id], let ownPerson else { return false }

		return person.isMember == true && ownPerson.isMember == true && person.login == ownPerson.login
	}

	/// Whether the account of the user has stored something. All guests have the same one.
	func isOwnAccount(_ login: String, isMember: Bool?) -> Bool {
		isMember == true && self.isMember && ownPerson?.login == login
	}

	/// Somebody in the public chat who has these names.
	func person(nick: String, login: String) -> Person? {
		publicChat.people.first { $0.nick == nick && $0.login == login }
	}

	func person(_ id: UserID) -> Person? {
		people[id]
	}

	func isOnline(_ person: Person) -> Bool {
		people[person.id] === person
	}

	/// The picture of the account with this login, also if nobody uses it now. Of several connections, the one with the nick
	/// counts, or else the latest. Guests share their login.
	func icon(ofLogin login: String, nick: String? = nil) -> Icon? {
		// The people themselves are not observed.
		_ = iconRevision

		guard login != Credentials.guest else { return nil }

		let online = people.values.filter { $0.login == login && $0.isMember != false }

		// Several users can have the same account if the server doesn't tell who is a member.
		guard online.allSatisfy({ $0.isMember == true }) else { return online.count == 1 ? online[0].icon : nil }

		let shown = online.filter { $0.icon != nil }

		return (shown.filter { $0.nick == nick }.max { $0.id < $1.id } ?? shown.max { $0.id < $1.id })?.icon ?? memberIcons[login]
	}

	/// The picture of somebody who may not be online any more.
	func icon(of person: Person) -> Icon? {
		if person.isMember != true || isOnline(person) && person.icon != nil { return person.icon }

		return icon(ofLogin: person.login, nick: person.nick)
	}

	/// The picture of an author, if it is certain whose it is.
	func icon(ofAuthor nick: String, login: String, isMember: Bool?) -> Icon? {
		isMember == true ? icon(ofLogin: login, nick: nick) : nil
	}

	/// Remembers the present pictures of these users for the time when they are not online.
	private func rememberIcons(of persons: some Sequence<Person>) {
		var icons = Dictionary(persons.lazy.filter { $0.isMember == true }.map { ($0.login, Icon?.none) }) { first, _ in first }
		var latest: [String: UserID] = [:]

		for person in people.values where person.isMember == true && person.icon != nil && icons.keys.contains(person.login) && person.id >= latest[person.login] ?? 0 {
			latest[person.login] = person.id
			icons.updateValue(person.icon, forKey: person.login)
		}

		memberIcons.update(icons)
		iconRevision += 1
	}

	private func finishLoading(_ chat: Chat) {
		let isNew = chat.isPublic && chat.isLoading

		chat.finishLoading()

		if isNew {
			rememberIcons(of: chat.people)
		}
	}

	private func receive(_ icon: Icon?, of id: UserID) {
		guard let person = people[id] else { return }

		person.change(icon)
		rememberIcons(of: [person])
	}

	func isOwn(_ person: Person) -> Bool {
		isOnline(person) && person.id == userID
	}

	var canInspect: Bool {
		isConnected && privileges.getUserInfo
	}

	var hasMonitor: Bool {
		agreement?.has(.monitor) == true
	}

	/// Whether the user can see the settings of the server, and change most of them.
	var canChangeSettings: Bool {
		agreement?.has(.settings) == true && isMember && has(.changeSettings)
	}

	var canReadEvents: Bool {
		agreement?.has(.events) == true && isMember && has(.readEvents)
	}

	func canKick(_ person: Person) -> Bool {
		isConnected && privileges.kickUsers && isOnline(person) && !isOwn(person)
	}

	func canBan(_ person: Person) -> Bool {
		isConnected && privileges.banUsers && isOnline(person) && !isOwn(person)
	}

	/// Disconnects a user, who may have left meanwhile. The ID could belong to somebody else later.
	func kick(_ person: Person, reason: String) {
		remove(person, with: .kick(person.id, reason: reason))
	}

	/// Disconnects a user, whose address is not let in for a while.
	func ban(_ person: Person, reason: String) {
		guard hasMonitor, isOnline(person) else { return remove(person, with: .ban(person.id, reason: reason)) }

		Task {
			var isBanned: Bool?

			do {
				try await perform([.ban(person.id, reason: reason)]) { message in
					if case .commandEnded(_, nil, _, _, _, _, let summary) = message { isBanned = summary?.isBanned }
				}

				if isBanned == false {
					let title = String(localized: "Nobody Was Banned")

					alerts.show(.failure(AlertQueue.Failure(title: String(localized: "\(name): \(title)"),
						message: String(localized: "“\(person.nick)” was disconnected, but not banned. You have the same address, so a ban would have locked you out as well."))))
				}
			} catch {
				// The session itself shows that the connection is lost.
				if !(error is LinkError) {
					show(error)
				}
			}
		}
	}

	private func remove(_ person: Person, with command: Command) {
		if isOnline(person) {
			send(command)
		} else {
			show(ServerError(code: .clientNotFound, text: ""))
		}
	}

	/// Whether the user may do something with the accounts of the server.
	var canManageAccounts: Bool {
		privileges.editAccounts || privileges.createAccounts
	}

	/// Shows the details of a user until this is called again.
	func inspect(_ person: Person?) {
		if inspectedPerson != nil {
			inspectedPerson = nil
			inspectedInfo = nil
		}

		guard let person, canInspect, isOnline(person) else { return }

		inspectedPerson = person
		loadUserInfo()
	}

	/// Asks for the details again. This never happens by itself, because each question makes the user active for the
	/// server, who would then never become idle.
	func loadUserInfo() {
		guard let person = inspectedPerson, isConnected else { return }

		isLoadingUserInfo = true
		send([.info(person.id)], for: .userInfo)
	}

	// MARK: - Private chats

	func startPrivateChat(with person: Person) {
		send([.privateChat], for: .createChat(invitee: person))
	}

	func invite(_ person: Person, to chat: Chat) {
		guard !chat.hasEnded, isOnline(person), !chat.contains(person) else { return }

		send(.invite(person.id, to: chat.chatID))
	}

	func leave(_ chat: Chat) {
		if !chat.hasEnded {
			send(.leave(chat.chatID))
		}

		privateChats.removeAll { $0 === chat }
	}

	func accept(_ invitation: Invitation) {
		let chat = openPrivateChat(invitation.chatID)

		ignore(invitation)
		send([.join(chat.chatID), .who(chat.chatID)], for: .join(chat))
	}

	func decline(_ invitation: Invitation) {
		ignore(invitation)
		send(.decline(invitation.chatID))
	}

	/// Whether the server has a page like one of another server.
	func has(_ page: SessionPage) -> Bool {
		switch page {
		case .privateChat: false
		case .accounts: canManageAccounts
		case .codes: canSeeCodes
		// In other modes, nobody comes who is not in the list already.
		case .applications: canDecideApplications && (agreement?.registration == .approval || !applications.list.isEmpty)
		case .pages: canAnswerPages
		case .connects: canSeeConnects
		case .newFiles: hasNewFiles
		case .serverSettings: canChangeSettings
		case .monitor: !monitor.parts.isEmpty
		case .eventLog: canReadEvents
		case .boards: usesBoards
		case .news: hasNews
		case .chat, .messages, .files, .search, .transfers: true
		}
	}

	/// Removes an invitation without a reply.
	func ignore(_ invitation: Invitation) {
		allInvitations.removeAll { $0.id == invitation.id }
	}

	private func openPrivateChat(_ id: ChatID) -> Chat {
		let chat = Chat(id) { [settings] in settings.ignores($0) }

		chat.takesFormatting = takesFormatting
		privateChats.append(chat)
		show(.privateChat(chat.id), true)

		return chat
	}

	private func chat(_ id: ChatID) -> Chat? {
		id == Chat.publicID ? publicChat : privateChats.first { $0.chatID == id && !$0.hasEnded }
	}

	// MARK: - Messages

	func conversation(with person: Person) -> Conversation {
		messages.conversation(with: person, kind: .messages, isOnline: isOnline)
	}

	/// Opens the private messages with a user, to write one.
	func showConversation(with person: Person) {
		messages.selection = conversation(with: person).id
		show(.messages, true)
	}

	/// Whether a message to a user makes sense.
	func canWrite(to person: Person) -> Bool {
		isConnected && !isOwn(person)
	}

	/// Who gets the replies in a conversation, or `nil` if nobody does. The user may have connected again.
	func recipient(of conversation: Conversation) -> Person? {
		let people = publicChat.people

		return people.first { $0 === conversation.person } ?? people.first(where: conversation.person.resembles)
	}

	/// Sends a private message. The answer to a broadcast is one, too.
	func reply(_ text: FormattedText, to conversation: Conversation) {
		guard isConnected, !hasTooMuchFormatting(text), let person = recipient(of: conversation) else { return }

		let usableText = usable(text)

		guard conversation.pictures.hasPictures else {
			if !text.isEmpty {
				let target = self.conversation(with: person)

				send(.message(usableText, to: person.id)) { [messages] in messages.takeBack(usableText, from: target) }
				addOwnMessage(usableText, to: target)
				conversation.draft = FormattedText()
			}

			return
		}

		Task {
			var sent: [Picture] = []

			let outcome = await conversation.pictures.send(with: self) { [self] pictures in
				try await perform([.message(usableText, to: person.id, pictures: pictures.map(\.id))])
				sent = pictures
			}

			guard outcome == .sent else { return }

			addOwnMessage(usableText, to: self.conversation(with: person), pictures: sent)

			// The user can have gone on typing.
			conversation.draft = conversation.draft.added(to: text)
		}
	}

	private func addOwnMessage(_ text: FormattedText, to conversation: Conversation, pictures: [Picture] = []) {
		settings.statistics.addSentMessage()
		messages.add(text, to: conversation, isOwn: true, pictures: pictures)
		messages.selection = conversation.id
	}

	// MARK: - Pictures

	/// Whether the server takes pictures from this user now.
	var canSendPictures: Bool {
		isConnected && maximumPictureCount > 0 && has(.sendPictures)
	}

	/// The most pictures in a message.
	var maximumPictureCount: Int {
		agreement?.has(.pictures) == true ? agreement?.parameters.pictureCount ?? 0 : 0
	}

	/// The most bytes in a picture.
	var maximumPictureBytes: Int {
		min(agreement?.parameters.pictureSize ?? 0, PictureFile.maximumBytes)
	}

	/// A new connection for a transfer to or from this server.
	var transferConnection: TransferConnection {
		TransferConnection(address: ServerAddress(host: address.host, port: address.port + 1), fingerprint: security.fingerprint)
	}

	/// Sends the draft to everybody.
	func broadcast() {
		let text = broadcastDraft

		broadcastDraft = ""
		send(.broadcast(text)) { [weak self] in self?.broadcastDraft.restore(text) }
	}

	private func receive(_ text: FormattedText, from id: UserID, kind: Conversation.Kind, date: Date = .now, isPage: Bool = false, pageID: EntryID? = nil,
		pictures: [Picture] = []) {
		// Whoever runs the server has to know about each page.
		guard let person = people[id], isPage || !settings.ignores(person) else { return }

		let conversation = messages.conversation(with: person, kind: kind, isOnline: isOnline)

		settings.statistics.addReceivedMessage()
		self.pictures.received(pictures)

		let pageID = canAnswerPages ? pageID : nil

		let isNew = pageID.map { pages.receive(StoredPage(id: $0, date: date, sender: person, text: text.string)) } ?? true

		messages.add(text, to: conversation, isOwn: id == userID, date: date, isPage: isPage, pageID: pageID, pictures: pictures)

		guard id != userID else { return }

		if isNew {
			report(isPage ? .page : kind == .messages ? .message : .broadcast, "\(person.nick): \(Transcript.Item.text(text.string, with: pictures))", pageID == nil ? .messages : .pages)
		}

		if settings.opensMessages {
			messages.selection = conversation.id
			show(.messages, false)
		}
	}

	// MARK: - News

	/// Whether the server has boards instead of the simple news.
	var usesBoards: Bool {
		agreement?.capabilities.contains(.boards) == true
	}

	/// Whether there are news apart from the boards. Usually, one of the boards has them.
	var hasNews: Bool {
		!usesBoards || boards.isLoaded && boards.newsBoard == nil
	}

	/// The page for what is new on the server.
	var newsPage: SessionPage {
		usesBoards ? .boards : .news
	}

	/// Follows the news to a board, or away from it.
	func updateNewsPage() {
		if hasNews {
			if !hasLoadedNews, !isIdle {
				loadNews()
			}
		} else if boards.isLoaded, hasLoadedNews {
			hasLoadedNews = false
			news.stopLoading()
		}

		if let shownPage, [.news, .boards].contains(shownPage), !has(shownPage), !usesBoards || boards.isLoaded {
			show(shownPage == .news ? .boards : .news, true)
		}
	}

	func loadNews() {
		guard isConnected else { return }

		guard !news.isLoading else {
			loadsNewsAgain = true

			return
		}

		loadsNewsAgain = false
		hasLoadedNews = true
		news.startLoading()
		send([.news], for: .news)
	}

	/// Posts the draft in the news.
	func postNews() {
		let text = news.draft

		news.draft = ""
		send(.postNews(text)) { [news] in news.draft.restore(text) }
	}

	func clearNews() {
		send(.clearNews)
		loadNews()
	}

	// MARK: - Replies

	private func receive(_ message: ServerMessage) {
		// The connection may have been given up because of an earlier message.
		guard isConnected else { return }

		switch message {
		case .serverInfo(let info): serverInfo = info
		case .banner(let data): banner = data.flatMap { CGImage.checked($0, maximumPixels: 1024, decodedPixels: 1024) }
		case .privileges(let privileges, let rights):
			self.rights = rights
			self.privileges = privileges
			updateFormatting()
			codes.rightsChanged()
			pages.rightsChanged()
			applications.rightsChanged()
			connects.rightsChanged()
			monitor.rightsChanged()

			// After a reconnect, that is not known yet.
			if ownPerson != nil {
				memberRightsChanged()
			}

			archive.rightsChanged()

		case .pong, .error, .commandEnded: requests.receive(message)
		case .agreement(let agreement):
			requests.receive(message)
			receive(agreement)

		case .chat(let chatID, let id, let text, let stamp, let pictures):
			receive(text, isAction: false, from: id, in: chatID, stamp: stamp, pictures: pictures)
		case .action(let chatID, let id, let text, let stamp): receive(text, isAction: true, from: id, in: chatID, stamp: stamp)
		case .topic(let chatID, let topic):
			chat(chatID)?.setTopic(topic)

			if usesEntries, chatID == Chat.publicID {
				archive.receive(topic)
			}

		case .entryChanged, .entryRemoved, .readMarker, .entriesOutdated:
			switch message {
			case .entryChanged(let entry): pictures.entryChanged(entry.id, to: entry.pictures)
			case .entryRemoved(_, let id, _): pictures.entryChanged(id)
			default: break
			}

			if usesEntries, message.place == .chat(Chat.publicID) {
				archive.receive(message)
			} else if usesBoards {
				boards.receive(message)
			}

		// It doesn't say where the entry is, but the number is the only one.
		case .reactionChanged(let change):
			if usesEntries {
				archive.receive(message)
			}

			if usesBoards {
				boards.receive(message)
			}

			reactorLists.allObjects.forEach { $0.receive(change) }

		case .entryAdded, .boardChanged, .boardRemoved:
			if usesBoards {
				boards.receive(message)
			}

		case .user(let chatID, let user), .userJoined(let chatID, let user): add(user, to: chatID)
		case .usersCompleted(let chatID): chat(chatID).map(finishLoading)
		case .userLeft(let chatID, let id): remove(id, from: chatID)
		case .userKicked(let id, let other, let reason): removeFromServer(id, by: other, reason: reason, isBanned: false)
		case .userBanned(let id, let other, let reason): removeFromServer(id, by: other, reason: reason, isBanned: true)
		case .userChanged(let change): receive(change)
		case .userIconChanged(let id, let icon): receive(icon, of: id)
		case .userInfo(let info): receive(info)

		case .privateChatCreated(let chatID): receiveChat(chatID)
		case .privateChatInvitation(let chatID, let id): receiveInvitation(to: chatID, from: id)
		case .privateChatDeclined(let chatID, let id):
			if let person = people[id] {
				chat(chatID)?.note(String(localized: "\(person.nick) has declined invitation"))
			}

		case .message(let id, let text, let date, let isPage, let pageID, let pictures):
			receive(text, from: id, kind: .messages, date: usesEntries ? date ?? .now : .now, isPage: isPage, pageID: isPage ? pageID : nil, pictures: pictures)

		case .broadcast(let id, let text): receive(FormattedText(text), from: id, kind: .broadcasts)

		case .applicationAdded(let application): applications.receive(application)
		case .settingChanged(let setting): configuration.receive(setting)

		case .news(let post): news.receive(post)
		case .newsCompleted:
			if let request = requests.current, case .news = request.purpose {
				request.isAnswered = true
			}

		case .newsPosted(let post):
			news.add(post)
			report(.news, "\(post.nick): \(post.text)", .news)

		case .file, .filesCompleted, .fileInfo, .foundFile, .searchCompleted, .entry, .board, .userAccount, .groupAccount,
			.userAccountName, .userAccountsCompleted, .groupAccountName, .groupAccountsCompleted, .invitationCode, .storedPage, .connect, .profile, .newFile, .application, .pictureReady, .setting, .activity, .userTransfer, .ban, .event:
			if case .exchange(let exchange) = requests.current?.purpose {
				exchange.receive(message)
			}

		case .pictureReceived(let id, let error): pictureUploads.receiveEnd(of: id, error: error)

		// These can also come long after the request, when others have ended their transfers.
		case .transferReady(let path, let offset, let hash, let tag):
			transfers.receive(TransferTicket(offset: offset, hash: hash), for: path, tag: tag)
		case .transferQueued(let path, let position, let tag): transfers.receiveQueuePosition(position, for: path, tag: tag)
		case .transferEnded(let tag, let error):
			requests.receive(message)
			transfers.receiveEnd(of: tag, error: error)

		default: break
		}
	}

	private func receive(_ text: FormattedText, isAction: Bool, from id: UserID, in chatID: ChatID, stamp: Stamp, pictures: [Picture] = []) {
		if id != userID {
			settings.statistics.addChat(text.string)
		}

		guard let chat = chat(chatID) else { return }

		self.pictures.received(pictures)

		let isOwn = isSameUser(id)
		var line = Chat.Line(userID: id, text: text, pictures: pictures, isAction: isAction, isOwn: isOwn)

		if usesEntries {
			if let date = stamp.date {
				line.date = date
			}

			line.answeredNumber = chat.isPublic ? stamp.answeredEntry : nil

			if let number = stamp.entryID, chat.isPublic {
				guard archive.receive(number, isOwn: isOwn) else { return }

				line.number = number
			} else {
				line.isLeftOut = chat.isPublic
			}
		}

		guard let person = chat.receive(line), !isOwn else { return }

		let isHighlighted = chat.isOwnLine(stamp.answeredEntry) || settings.chatOptions.highlights.contains { !$0.ranges(in: text.string).isEmpty }

		report(isHighlighted ? .highlight : chat.isPublic ? .chat : .privateChat, isAction ? "\(person.nick) \(text.string)" : "\(person.nick): \(Transcript.Item.text(text.string, with: pictures))", page(of: chat))
	}

	/// The configuration of the server has changed. What was agreed on when the connection began stays.
	private func receive(_ newAgreement: Agreement?) {
		guard agreement != nil else { return }

		guard let newAgreement else { return lose(LinkError.otherDraft) }

		let hasOtherData = newAgreement.parameters.store != agreement?.parameters.store

		agreement?.parameters = newAgreement.parameters
		pictures.connectionBegan()
		archive.parametersChanged()

		// All numbers mean something else now.
		if hasOtherData {
			memberIcons.connectionBegan(store: newAgreement.parameters.store)
			rememberIcons(of: publicChat.people)
			boards.connectionBegan()
			codes.connectionBegan(store: agreement?.parameters.store)
			codes.rightsChanged()
			newFiles.storeChanged()
			updatePageStore()
			pages.rightsChanged()
		}
	}

	/// A server may send many errors at once. Only the first one interrupts the user.
	func show(_ error: any Error) {
		if alerts.current == nil {
			alerts.show(error, of: name)
		} else {
			publicChat.note(error.fullDescription)
		}
	}

	/// For what only members can do. Before the server tells whether the user is one, no right counts as lost.
	private func memberRightsChanged() {
		configuration.rightsChanged()
		eventLog.rightsChanged()
	}

	/// Returns `nil` if there are too many.
	private func person(for user: User) -> Person? {
		if let person = people[user.id] { return person }

		guard people.count < Self.maximumPeople else { return nil }

		let person = Person(user)

		people[user.id] = person

		return person
	}

	private func receive(_ change: UserChange) {
		guard let person = people[change.id] else { return }

		let (oldNick, oldStatus, wasIdle) = (person.nick, person.status, person.isIdle)
		let chats = ([publicChat] + privateChats).filter { $0.contains(person) }

		person.change(change)

		// Others may have paged, deleted pages, changed the rights or written on boards meanwhile.
		if person.id == userID, wasIdle, !person.isIdle {
			archive.userReturned()
			boards.userReturned()
			updateNewsPage()
			codes.rightsChanged()

			// The command that has ended the idle time can be one for the list itself.
			if !pages.isLoading {
				pages.load()
			}

			if !applications.isLoading {
				applications.load()
			}
		}

		if person.nick != oldNick {
			iconRevision += 1
			tell(.nickChanged, String(localized: "\(oldNick) is now known as \(person.nick)"), about: person.id, in: chats)
		}

		if person.status != oldStatus {
			tell(.statusChanged, person.status.isEmpty ? String(localized: "\(person.nick) has no status any more") :
				String(localized: "\(person.nick) is now “\(person.status)”"), about: person.id, in: chats)
		}
	}

	private func add(_ user: User, to chatID: ChatID) {
		guard let chat = chat(chatID), let person = person(for: user) else { return }

		if chat.add(person) {
			if chat.isPublic {
				rememberIcons(of: [person])
			}

			tell(.joined, String(localized: "\(person.nick) has joined"), about: person.id, in: [chat])
		}
	}

	private func remove(_ id: UserID, from chatID: ChatID) {
		if chatID == Chat.publicID {
			removeFromServer(id, note: nil)
		} else if let chat = chat(chatID) {
			remove(id, from: [chat], note: nil)
		}
	}

	private func remove(_ id: UserID, from chats: [Chat], note: String?) {
		guard let nick = people[id]?.nick else { return }

		let chats = chats.filter { $0.remove(id) }

		if let note {
			chats.forEach { $0.note(note) }
		}

		tell(.left, note ?? String(localized: "\(nick) has left"), about: id, in: chats, isNoted: note != nil)
	}

	/// Notes in chats what a user has done, if the settings want that, and reports it once.
	private func tell(_ kind: EventKind, _ text: String, about id: UserID, in chats: [Chat], isNoted: Bool = false) {
		if settings[kind].isShownInChat, !isNoted {
			chats.forEach { $0.note(text) }
		}

		if chats.contains(where: \.isPublic), id != userID {
			report(kind, text, .chat)
		}
	}

	private func page(of chat: Chat) -> SessionPage {
		chat.isPublic ? .chat : .privateChat(chat.id)
	}

	private func removeFromServer(_ id: UserID, by other: UserID, reason: String, isBanned: Bool) {
		if id == userID {
			wasRemoved = true
		}

		guard let nick = people[id]?.nick, let otherNick = people[other]?.nick else { return removeFromServer(id, note: nil) }

		let note = switch (isBanned, reason.isEmpty) {
		case (false, true): String(localized: "\(nick) was kicked by \(otherNick)")
		case (false, false): String(localized: "\(nick) was kicked by \(otherNick) (\(reason))")
		case (true, true): String(localized: "\(nick) was banned by \(otherNick)")
		case (true, false): String(localized: "\(nick) was banned by \(otherNick) (\(reason))")
		}

		removeFromServer(id, note: note)
	}

	private func removeFromServer(_ id: UserID, note: String?) {
		if id == userID, let note {
			lossReason = note
		}

		remove(id, from: [publicChat], note: note)
		remove(id, from: privateChats, note: nil)

		if inspectedPerson?.id == id {
			inspect(nil)
		}

		allInvitations.removeAll { $0.person.id == id }

		people[id] = nil
	}

	private func receive(_ info: UserInfo) {
		if info.id == inspectedPerson?.id {
			inspectedInfo = info
		}
	}

	private func receiveChat(_ id: ChatID) {
		guard let request = requests.current, case .createChat(let invitee) = request.purpose, !request.isAnswered, chat(id) == nil else { return }

		request.isAnswered = true

		let chat = openPrivateChat(id)

		send([.who(id)], for: .join(chat))
		invite(invitee, to: chat)
	}

	private func receiveInvitation(to chatID: ChatID, from id: UserID) {
		guard let person = people[id], !settings.ignores(person), chat(chatID) == nil, allInvitations.count < Self.maximumInvitations,
			allInvitations.count(where: { $0.person === person }) < Self.maximumInvitationsOfUser,
			!allInvitations.contains(where: { $0.chatID == chatID }) else { return }

		allInvitations.append(Invitation(chatID: chatID, person: person, isSeen: shownPage != nil))
		report(.invitation, person.nick, .chat)
	}

	private func updateShownPage() {
		messages.isShown = shownPage == .messages
		news.isShown = shownPage == .news
		boards.isShown = shownPage == .boards
		pages.isShown = shownPage == .pages
		publicChat.isShown = shownPage == .chat

		for chat in privateChats {
			chat.isShown = shownPage == .privateChat(chat.id)
		}

		// They are above each page.
		if shownPage != nil {
			for index in allInvitations.indices where !allInvitations[index].isSeen {
				allInvitations[index].isSeen = true
			}
		}
	}
}

extension Session: RequestHandler {
	func receive(_ error: ServerError, about request: Request) {
		switch request.purpose {
		case .exchange(let exchange):
			exchange.receive(error)
		case .userInfo where error.code == .clientNotFound:
			// The user may have left just before the question about them.
			break
		case .command(.seen):
			// The next marker counts for this one, too.
			break
		case .join where error.code == .notFound, .command(.leave) where error.code == .notFound, .command(.decline) where error.code == .notFound:
			// The chat is over, which is shown if the user wanted to join it.
			break
		default:
			show(error)
		}
	}

	func finish(_ request: Request) {
		switch request.purpose {
		case .userInfo:
			isLoadingUserInfo = requests.unfinished.contains { if case .userInfo = $0.purpose { true } else { false } }

		case .join(let chat):
			if chat.isLoading {
				chat.end(in: self)
			}

		case .publicUsers:
			finishLoading(publicChat)

		case .news:
			if request.isAnswered {
				news.finishLoading()
			} else {
				news.stopLoading()
			}

			if loadsNewsAgain {
				loadNews()
			}

		case .exchange(let exchange):
			exchange.finish()

		case .measurement(let start, let chat):
			let milliseconds = (ContinuousClock.now - start) / .milliseconds(1)

			chat.note(String(localized: "Received ping reply after \(milliseconds.formatted(.number.precision(.fractionLength(2)))) ms"))

		case .createChat, .command:
			break
		}
	}

	func receiveStray(_ error: ServerError) {
		if error.code != .commandFailed || !transfers.receiveFailure() {
			show(error)
		}
	}

	func receiveDoubtfulFailure() {
		transfers.receiveDoubtfulFailure()
	}

	func receiveQueueFailure() {
		transfers.receiveQueueFailure()
	}
}

private extension ServerMessage {
	/// What a message about stored entries belongs to.
	var place: Place? {
		switch self {
		case .entryChanged(let entry): entry.place
		case .entryRemoved(let place, _, _), .readMarker(let place, _, _), .entriesOutdated(let place): place
		default: nil
		}
	}
}

extension Settings {
	func ignores(_ person: Person) -> Bool {
		ignoredUsers.contains { $0.fits(person) }
	}

	/// The same for the author of a stored entry, whose address nobody knows.
	func ignores(nick: String, login: String) -> Bool {
		ignoredUsers.contains { user in
			(!user.nick.isEmpty || !user.login.isEmpty) && [(user.nick, nick), (user.login, login)].allSatisfy { $0.isEmpty || $0 == $1 }
		}
	}

	func ignore(_ person: Person) {
		let user = IgnoredUser(nick: person.nick, login: person.login, address: person.address)

		if !user.isEmpty {
			ignoredUsers.append(user)
		}
	}

	func stopIgnoring(_ person: Person) {
		ignoredUsers.removeAll { $0.fits(person) }
	}
}

private extension IgnoredUser {
	@MainActor
	func fits(_ person: Person) -> Bool {
		!isEmpty && [(nick, person.nick), (login, person.login), (address, person.address)].allSatisfy { $0.isEmpty || $0 == $1 }
	}
}
