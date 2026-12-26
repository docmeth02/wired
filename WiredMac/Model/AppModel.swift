import Foundation
import Observation

/// What is shown in the window.
enum Page: Hashable {
	case start
	case bookmark(Bookmark.ID)
	case session(Session.ID, SessionPage)
	case tracker(TrackerBookmark.ID)
	case localServers
}

/// The state of the application: the start screen, the servers and what is shown.
@MainActor @Observable
final class AppModel {
	/// The input on the start screen.
	struct Form: Equatable {
		var address = ""
		var login = ""
		var password = ""
		var savesBookmark = false

		init(address: String = "", login: String = "", password: String = "", savesBookmark: Bool = false) {
			self.address = address
			self.login = login
			self.password = password
			self.savesBookmark = savesBookmark
		}

		/// The server of a link, which may have a login, too.
		init(_ link: URL) {
			let components = URLComponents(url: link, resolvingAgainstBaseURL: false)

			self.init(address: link.address(of: .server), login: components?.user ?? "", password: components?.password ?? "")
		}
	}

	/// What is shown over the window.
	enum Sheet: Identifiable {
		case serverInfo(Session)
		case topic(Session, Chat)
		case newsPost(Session)
		case broadcast(Session)
		case newFolder(Session, folder: String)
		case kick(Person, Session)
		case ban(Person, Session)
		case newTracker(address: String)
		case importSettings(OldSettings)

		var id: String {
			switch self {
			case .serverInfo(let session): "info \(session.id)"
			case .topic(let session, let chat): "topic \(session.id) \(chat.chatID)"
			case .newsPost(let session): "news \(session.id)"
			case .broadcast(let session): "broadcast \(session.id)"
			case .newFolder(let session, _): "folder \(session.id)"
			case .kick(let person, let session): "kick \(session.id) \(person.id)"
			case .ban(let person, let session): "ban \(session.id) \(person.id)"
			case .newTracker: "tracker"
			case .importSettings: "import"
			}
		}
	}

	private static let profileDelay = Duration.seconds(1)

	enum Question {
		case disconnect(Session)
		case clearMessages(Session)
		case clearNews(Session)
		case delete([RemoteFile], Session)
		case saveDetails(FileDetails.Unsaved, Session)
		case removeTransfer(Transfer, Session)
	}

	struct Request {
		var address: ServerAddress
		/// `nil` for the login of the bookmark, with the password in the keychain.
		var credentials: Credentials?
		var bookmark: Bookmark?
		var savesBookmark = false

		var login: String {
			credentials?.login ?? bookmark?.loginOrGuest ?? Credentials.guest
		}
	}

	var form = Form()

	/// The servers, in the order in which the user connected to them.
	private(set) var sessions: [Session] = []

	/// The servers in the order of the sidebar, where those without a connection come last.
	private var orderedSessions: [Session] {
		sessions.filter(\.isConnected) + sessions.filter { !$0.isConnected }
	}

	/// What the user has selected in the sidebar.
	var page = Page.start {
		didSet { updateShownPages() }
	}

	/// Whether the user is looking at the window.
	var isWindowActive = false {
		didSet { updateShownPages() }
	}

	var sheet: Sheet? {
		didSet {
			if sheet != nil {
				openWindow()
			} else if link != nil {
				Task { openLink() }
			}
		}
	}

	/// What the user has to confirm before it happens.
	var question: Question? {
		didSet {
			if question != nil {
				openWindow()
			}
		}
	}

	let localServers: LocalServers
	let settings: Settings
	let alerts = AlertQueue()
	private let events: EventCenter
	private let oldClient: (any OldClient)?
	/// Shows the window, which the user may have closed.
	@ObservationIgnored var openWindow: () -> Void = {}

	private let certificates: CertificateStore
	private let passwords: any PasswordStore
	private let reservedPaths = ReservedPaths()
	let previews = Previews()
	private var attempt: Task<Void, Never>?
	/// The last link that was opened, until it is shown.
	@ObservationIgnored private var link: URL?
	/// From the beginning, because a link that starts the application comes first.
	@ObservationIgnored private var isConnectingAtStart: Bool
	/// The sessions that get a bookmark when they are connected again.
	private var sessionsToSave: Set<Session.ID> = []
	/// Tells the servers about a new profile when the user has finished typing.
	@ObservationIgnored private var profileUpdate: Task<Void, Never>?
	/// What the trackers have told since the start.
	@ObservationIgnored private var trackers: [TrackerBookmark.ID: Tracker] = [:]
	/// The last change of a password. The next one waits for it.
	private var passwordChange: Task<Void, Never>?
	private var unsavedPasswordCount = 0
	/// Whether the application waits for the passwords before it ends.
	private var isFinishing = false
	/// Why a password was not saved while the application waited.
	private var finishingError: (any Error)?
	let unfinishedEdits = UnfinishedEdits()

	/// `connectsAtStart` says that `connectAtStart()` follows.
	init(settings: Settings, certificates: CertificateStore, passwords: any PasswordStore,
		serviceBrowser: any ServiceBrowser = BonjourBrowser(), eventPresenter: (any EventPresenter)? = nil,
		oldClient: (any OldClient)? = nil, connectsAtStart: Bool = false) {
		isConnectingAtStart = connectsAtStart
		self.settings = settings
		self.certificates = certificates
		self.passwords = passwords
		localServers = LocalServers(browser: serviceBrowser)
		self.oldClient = oldClient
		events = EventCenter(settings: settings, presenter: eventPresenter)
		alerts.didFail = { [weak self] failure in
			if let self {
				events.post(.error, title: failure.title, text: failure.message, page: nil, isSeen: isWindowActive)
			}
		}

		observeChanges { [weak self] in self?.unreadCount } change: { [weak self] in self?.events.setBadge($0) }
		observeChanges { [weak self] in self?.profiles } change: { [weak self] _ in self?.scheduleProfileUpdate() }
	}

	var isConnecting: Bool {
		attempt != nil
	}

	/// The bookmarks of servers that are not in the list of servers.
	var availableBookmarks: [Bookmark] {
		settings.bookmarks.filter { bookmark in
			!sessions.contains { $0.bookmarkID == bookmark.id }
		}
	}

	/// The server and its page that are shown.
	var shownSession: (session: Session, page: SessionPage)? {
		guard case .session(let id, let page) = page, let session = sessions.first(where: { $0.id == id }) else { return nil }

		return (session, page)
	}

	/// The chat that is shown.
	var shownChat: Chat? {
		guard let (session, page) = shownSession else { return nil }

		return switch page {
		case .chat: session.publicChat
		case .privateChat(let id): session.privateChats.first { $0.id == id }
		case .messages, .news, .files, .search, .transfers, .accounts: nil
		}
	}

	/// The messages and news that the user has not seen.
	private var unreadCount: Int {
		sessions.reduce(0) { $0 + $1.messages.unreadCount + $1.news.unreadCount }
	}

	private var profiles: [Profile] {
		sessions.map { settings.profile(for: $0.bookmarkID) }
	}

	private func scheduleProfileUpdate() {
		profileUpdate?.cancel()
		profileUpdate = Task { [weak self] in
			if (try? await Task.sleep(for: Self.profileDelay)) != nil {
				self?.sessions.forEach { $0.sendProfile() }
			}
		}
	}

	/// Shows what a notice was about.
	func open(_ page: Page?) {
		if let page, !isGone(page) {
			self.page = page
		}

		openWindow()
	}

	private func isGone(_ page: Page) -> Bool {
		guard case .session(let id, let page) = page else { return false }
		guard let session = sessions.first(where: { $0.id == id }) else { return true }
		guard case .privateChat(let chatID) = page else { return false }

		return !session.privateChats.contains { $0.id == chatID }
	}

	private func updateShownPages() {
		for session in sessions {
			let shownPage = isWindowActive && shownSession?.session === session ? shownSession?.page : nil

			if session.shownPage != shownPage {
				session.shownPage = shownPage
			}
		}
	}

	/// Shows what the user has asked for, also if the window is closed.
	func show(_ page: Page) {
		self.page = page
		openWindow()
	}

	func show(_ page: SessionPage, of session: Session) {
		show(.session(session.id, page))
	}

	/// Shows the same page of the next server, or of the one before.
	func showOtherSession(forward: Bool) {
		let sessions = orderedSessions

		guard let (session, page) = shownSession, let index = sessions.firstIndex(where: { $0 === session }) else {
			if let session = sessions.first { show(.chat, of: session) }

			return
		}

		let next = sessions[(index + (forward ? 1 : sessions.count - 1)) % sessions.count]

		if next !== session {
			show(next.has(page) ? page : .chat, of: next)
		}
	}

	func showTrackers() {
		show(settings.trackers.first.map { .tracker($0.id) } ?? .localServers)
	}

	/// The tracker that is shown.
	var shownTracker: Tracker? {
		guard case .tracker(let id) = page else { return nil }

		return settings.trackers.first { $0.id == id }.map(tracker)
	}

	var canReload: Bool {
		if let shownTracker { return !shownTracker.isLoading }

		guard let (session, page) = shownSession, session.isConnected else { return false }

		return page == .files || page == .news || page == .accounts && session.accounts.canList
	}

	/// Loads what is shown again.
	func reload() {
		guard canReload else { return }

		if let shownTracker {
			shownTracker.load()
		} else if let (session, page) = shownSession {
			switch page {
			case .files: session.files.reload()
			case .news: session.loadNews()
			case .accounts: session.accounts.load()
			case .chat, .privateChat, .messages, .search, .transfers: break
			}
		}
	}

	// MARK: - Connecting

	/// Connects to the server in the form.
	func connect() {
		guard let address = ServerAddress(form.address) else {
			alerts.show(.failure(AlertQueue.Failure(
				title: String(localized: "Invalid Address"),
				message: String(localized: "Enter the name or address of a server, with a port if it is not \(String(ServerAddress.defaultPort))."))))

			return
		}

		start(Request(address: address,
			credentials: Credentials(login: Credentials.name(for: form.login), password: form.password),
			savesBookmark: form.savesBookmark))
	}

	func connect(to bookmark: Bookmark) {
		start(Request(address: bookmark.address, bookmark: bookmark))
	}

	/// Fills in a form with the server or tracker of a link. The user decides whether to connect.
	func open(_ url: URL) {
		link = url
		openLink()
	}

	/// Shows the last link, as soon as nothing else needs its place: a sheet, in which the user may have typed something,
	/// or an attempt, which needs the form and shows another server when it has succeeded.
	private func openLink() {
		guard let link, !isConnectingAtStart else { return }

		if link.scheme?.lowercased() == ServerAddress.Service.tracker.rawValue {
			guard sheet == nil else { return }

			self.link = nil
			sheet = .newTracker(address: link.address(of: .tracker))
		} else if let attempt {
			Task {
				await attempt.value
				openLink()
			}
		} else {
			self.link = nil
			form = Form(link)
			show(.start)
		}
	}

	/// Connects to the bookmarks that the user wants at the start, one after the other, until the user cancels that.
	func connectAtStart() async {
		await connectToBookmarks()
		await attempt?.value
		isConnectingAtStart = false
		openLink()
	}

	private func connectToBookmarks() async {
		for bookmark in settings.bookmarks where bookmark.connectsAtStart {
			while let attempt {
				await attempt.value

				if attempt.isCancelled { return }
			}

			connect(to: bookmark)
		}
	}

	func cancel() {
		attempt?.cancel()
		attempt = nil
	}

	private func start(_ request: Request, accepting change: CertificateChange? = nil) {
		guard !isConnecting else { return }

		if let session = sessions.first(where: { $0.address == request.address && $0.credentials.login == request.login }) {
			show(.chat, of: session)

			if request.bookmark == nil {
				form = Form()
			}

			if session.isConnected {
				if request.savesBookmark {
					saveBookmark(for: session)
				}
			} else {
				if request.savesBookmark {
					sessionsToSave.insert(session.id)
				}

				if let bookmark = request.bookmark {
					session.bookmarkID = bookmark.id
				}

				session.reconnect(with: request.credentials)
			}

			return
		}

		attempt = Task { [self] in
			var credentials = Credentials(login: request.login, password: "")

			do {
				if let change {
					try await certificates.accept(change)
				}

				credentials = try await self.credentials(for: request)

				let login = try await Login(to: request.address, with: credentials, as: settings.profile(for: request.bookmark?.id), certificates: certificates)

				try Task.checkCancellation()
				attempt = nil
				finish(request, with: login, acceptsCertificate: change != nil, credentials: credentials)
			} catch {
				// After `cancel()`, there may already be another attempt.
				guard !Task.isCancelled else { return }

				attempt = nil

				if case LinkError.certificateChanged(let change) = error {
					alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) { [weak self] in
						self?.start(request, accepting: change)
					}))
				} else {
					alerts.show(credentials.explain(error, for: request.bookmark))
				}
			}
		}
	}

	private func credentials(for request: Request) async throws -> Credentials {
		if let credentials = request.credentials { return credentials }
		guard let bookmark = request.bookmark else { return Credentials(login: Credentials.guest, password: "") }

		return try await credentials(of: bookmark)
	}

	private func credentials(of bookmark: Bookmark) async throws -> Credentials {
		await passwordChange?.value

		return Credentials(login: bookmark.loginOrGuest, password: try await passwords.password(for: bookmark))
	}

	/// What the bookmark of a session has now, unless it is for another server by now.
	private func savedCredentials(for session: Session) async throws -> Credentials? {
		guard let bookmark = settings.bookmarks.first(where: { $0.id == session.bookmarkID }), bookmark.address.key == session.address.key else {
			return nil
		}

		return try await credentials(of: bookmark)
	}

	private func finish(_ request: Request, with login: Login, acceptsCertificate: Bool, credentials: Credentials) {
		let session = Session(login, acceptsCertificate: acceptsCertificate, address: request.address, credentials: credentials, settings: settings,
			certificates: certificates, alerts: alerts, reservedPaths: reservedPaths)

		session.bookmarkID = request.bookmark?.id
		session.show = { [weak self, weak session] page, isWanted in
			guard let self, let session else { return }

			if isWanted {
				show(page, of: session)
			} else {
				self.page = .session(session.id, page)
			}
		}

		session.report = { [weak self, weak session] kind, text, page in
			if let self, let session {
				report(kind, text, page, of: session)
			}
		}

		session.askToSave = { [weak self, weak session] unsaved in
			if let self, let session {
				question = .saveDetails(unsaved, session)
			}
		}

		session.transfers.showPreview = { [previews, id = session.id] in previews.show($0, as: $1, of: id) }

		if request.bookmark == nil {
			form = Form()
		}

		session.savedCredentials = { [weak self, weak session] in
			guard let self, let session else { return nil }

			return try await savedCredentials(for: session)
		}

		session.didReconnect = { [weak self, weak session] in
			if let self, let session, sessionsToSave.remove(session.id) != nil {
				saveBookmark(for: session)
			}
		}

		if request.savesBookmark {
			saveBookmark(for: session)
		}

		sessions.append(session)
		page = .session(session.id, .chat)
		report(.connected, String(localized: "Connected to \(session.name)"), .chat, of: session)
	}

	private func report(_ kind: EventKind, _ text: String, _ page: SessionPage, of session: Session) {
		let page = Page.session(session.id, page)

		events.post(kind, text: text, page: page, isSeen: isWindowActive && page == self.page)
	}

	// MARK: - Disconnecting

	/// Asks before a connection is closed, if the user wants that or would lose what was changed.
	func disconnect(from session: Session) {
		if session.isConnected && settings.confirmsDisconnect || session.hasUnsavedChanges {
			question = .disconnect(session)
		} else {
			close(session)
		}
	}

	func close(_ session: Session) {
		session.close()
		previews.close(of: session.id)
		sessions.removeAll { $0 === session }

		if case .session(session.id, _) = page {
			page = .start
		}
	}

	/// Leaves no files behind when the application ends.
	func removePreviews() {
		previews.closeAll()
		sessions.forEach { $0.transfers.removePreviews() }
	}

	/// Asks before a transfer is stopped.
	func remove(_ transfer: Transfer, of session: Session) {
		if transfer.isActive {
			question = .removeTransfer(transfer, session)
		} else {
			session.transfers.remove(transfer)
		}
	}

	func leave(_ chat: Chat, of session: Session) {
		session.leave(chat)

		if page == .session(session.id, .privateChat(chat.id)) {
			page = .session(session.id, .chat)
		}
	}

	// MARK: - Bookmarks

	private func saveBookmark(for session: Session) {
		guard !settings.bookmarks.contains(where: { $0.id == session.bookmarkID }) else { return }

		let bookmark = Bookmark(name: session.name, address: session.address, login: session.credentials.login)

		settings.bookmarks.append(bookmark)
		save(session.credentials.password, for: bookmark)
		session.bookmarkID = bookmark.id
	}

	/// Whether there is a password, also if the keychain doesn't give it out now.
	func hasPassword(for bookmark: Bookmark) async -> Bool {
		await passwordChange?.value

		do {
			return try await !passwords.password(for: bookmark).isEmpty
		} catch {
			return true
		}
	}

	func remove(_ bookmark: Bookmark) {
		settings.bookmarks.removeAll { $0.id == bookmark.id }
		save("", for: bookmark)

		if page == .bookmark(bookmark.id) {
			page = .start
		}
	}

	/// Remembers a server without connecting to it.
	func addBookmark(name: String, address: ServerAddress) {
		if bookmark(of: address) == nil {
			settings.bookmarks.append(Bookmark(name: name, address: address, login: Credentials.guest))
		}
	}

	func canAddBookmark(for server: ListedServer?) -> Bool {
		server?.address.map { bookmark(of: $0) == nil } ?? false
	}

	func addBookmark(for server: ListedServer?) {
		if let server, let address = server.address {
			addBookmark(name: server.name, address: address)
		}
	}

	private func bookmark(of address: ServerAddress) -> Bookmark? {
		settings.bookmarks.first { $0.address == address }
	}

	// MARK: - Trackers

	func tracker(for bookmark: TrackerBookmark) -> Tracker {
		if let tracker = trackers[bookmark.id], tracker.address == bookmark.address { return tracker }

		trackers[bookmark.id]?.cancel()

		let tracker = Tracker(address: bookmark.address, certificates: certificates, alerts: alerts)

		trackers[bookmark.id] = tracker

		return tracker
	}

	func addTracker(name: String, address: ServerAddress) {
		let tracker = settings.trackers.first { $0.address == address } ??
			TrackerBookmark(name: name.isEmpty ? address.displayName(of: .tracker) : name, address: address)

		if !settings.trackers.contains(tracker) {
			settings.trackers.append(tracker)
		}

		page = .tracker(tracker.id)
	}

	func remove(_ tracker: TrackerBookmark) {
		settings.trackers.removeAll { $0.id == tracker.id }
		trackers.removeValue(forKey: tracker.id)?.cancel()

		if page == .tracker(tracker.id) {
			page = .start
		}
	}

	/// Connects to a server that the user has found, with its bookmark if there is one. The user fills in the form if
	/// the server has no guests.
	func connect(to address: ServerAddress, allowsGuests: Bool) {
		if let bookmark = bookmark(of: address) {
			connect(to: bookmark)
		} else if allowsGuests {
			start(Request(address: address, credentials: Credentials(login: Credentials.guest, password: "")))
		} else if !isConnecting {
			form = Form(address: address.displayName)
			page = .start
		}
	}

	/// Connects to a server of the local network.
	func connect(to server: LocalServer) {
		guard !isConnecting else { return }

		attempt = Task {
			do {
				let address = try await localServers.address(of: server)

				guard !Task.isCancelled else { return }

				attempt = nil
				connect(to: address, allowsGuests: true)
			} catch {
				guard !Task.isCancelled else { return }

				attempt = nil
				alerts.show(error, of: server.name.printableLine)
			}
		}
	}

	// MARK: - Import

	/// Asks once about the settings of Wired Classic, if there are any.
	func offerImport() {
		guard !settings.offeredImport else { return }

		settings.offeredImport = true

		if let old = OldSettings(oldClient?.preferences()) {
			sheet = .importSettings(old)
		}
	}

	func askForImport() {
		if let old = OldSettings(oldClient?.preferences()) {
			sheet = .importSettings(old)
		} else {
			alerts.show(.failure(AlertQueue.Failure(title: String(localized: "Nothing to Import"),
				message: String(localized: "There are no settings of Wired Classic on this Mac."))))
		}
	}

	/// Takes over what the user has chosen. Passwords come last, because the user may refuse them.
	func importSettings(_ old: OldSettings, parts: Set<OldSettings.Part>) async {
		if parts.contains(.settings) {
			old.apply(to: settings)
		}

		if parts.contains(.trackers) {
			settings.trackers += old.trackers.filter { tracker in !settings.trackers.contains { $0.address == tracker.address } }
		}

		if parts.contains(.certificates) {
			do {
				try await certificates.add(old.certificates)
			} catch {
				alerts.show(error)
			}
		}

		guard parts.contains(.bookmarks) else { return }

		let bookmarks = matchBookmarks(old.bookmarks)

		settings.bookmarks += bookmarks.map(\.bookmark).filter { bookmark in !settings.bookmarks.contains { $0.id == bookmark.id } }

		if parts.contains(.passwords) {
			await importPasswords(of: bookmarks)
		}
	}

	/// Uses the bookmarks that are already there, for example from an earlier import, for those that look the same.
	private func matchBookmarks(_ bookmarks: [OldBookmark]) -> [OldBookmark] {
		var existing = settings.bookmarks

		return bookmarks.map { old in
			guard let index = existing.firstIndex(where: { $0.looksLike(old.bookmark) }) else { return old }

			var old = old

			old.bookmark = existing.remove(at: index)

			return old
		}
	}

	/// Also looks for the passwords of bookmarks from an earlier import, at which the user may have refused.
	private func importPasswords(of bookmarks: [OldBookmark]) async {
		do {
			for old in bookmarks {
				if await !hasPassword(for: old.bookmark), let password = try await oldClient?.password(for: old), !password.isEmpty {
					save(password, for: old.bookmark)
				}
			}
		} catch {
			// Asking again for each of the others would only annoy a user who has refused.
			alerts.show(.failure(AlertQueue.Failure(title: String(localized: "Not All Passwords Were Imported"),
				message: String(localized: "Everything else was. You can enter the missing passwords in the settings of the bookmarks."))))
		}
	}

	/// An empty password removes the old one. A bookmark that was removed gets none any more.
	func save(_ password: String, for bookmark: Bookmark) {
		guard password.isEmpty || settings.bookmarks.contains(where: { $0.id == bookmark.id }) else { return }

		unsavedPasswordCount += 1
		passwordChange = Task { [passwordChange] in
			await passwordChange?.value

			do {
				try await passwords.setPassword(password, for: bookmark)
			} catch {
				if isFinishing {
					finishingError = error
				} else {
					alerts.show(error, of: bookmark.name)
				}
			}

			unsavedPasswordCount -= 1
		}
	}

	var isSavingPasswords: Bool {
		unsavedPasswordCount > 0
	}

	/// Waits until the passwords are saved, before the application ends. Returns why one was not saved. The keychain may
	/// be asking the user, who doesn't have to answer. Errors belong to the result as soon as this returns.
	func finishSavingPasswords(within limit: Duration) -> Task<(any Error)?, Never> {
		isFinishing = true
		finishingError = nil

		return Task { await waitForPasswords(within: limit) }
	}

	private func waitForPasswords(within limit: Duration) async -> (any Error)? {
		let (ends, end) = AsyncStream<(any Error)?>.makeStream()

		Task {
			// Another one may be added in the meantime.
			while isSavingPasswords {
				await passwordChange?.value
			}

			end.yield(finishingError)
		}

		let timer = Task {
			try await Task.sleep(for: limit)
			end.yield(KeychainTimeout())
		}

		defer {
			timer.cancel()
			isFinishing = false
		}

		for await error in ends {
			return error
		}

		return nil
	}
}

private extension URL {
	/// The address in a link as people write it, or the link itself if it has none. A login never becomes part of it.
	func address(of service: ServerAddress.Service) -> String {
		guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return "" }

		components.user = nil
		components.password = nil

		let link = components.string ?? ""

		return ServerAddress(link, of: service)?.displayName(of: service) ?? link
	}
}
