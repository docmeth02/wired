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
		case newTopic(Session, BoardContents)
		case editedEntry(Session, StoredEntry)
		/// A board to change, or a new one.
		case board(Session, BoardContents?)
		case broadcast(Session)
		case newFolder(Session, folder: String)
		case kick(Person, Session)
		case ban(Person, Session)
		case registration(Registration)
		case password(Session)
		/// Somebody has to approve the account that the user wants.
		case waiting(Applicant)
		/// The profile of the member with a login.
		case profile(Session, login: String, nick: String)
		case page(Session)
		case newCodes(Session)
		case newTracker(address: String)
		case importSettings(OldSettings)

		var id: String {
			switch self {
			case .serverInfo(let session): "info \(session.id)"
			case .topic(let session, let chat): "topic \(session.id) \(chat.chatID)"
			case .newsPost(let session): "news \(session.id)"
			case .newTopic(let session, let board): "new topic \(session.id) \(board.id)"
			case .editedEntry(let session, let entry): "entry \(session.id) \(entry.id)"
			case .board(let session, let board): "board \(session.id) \(board?.id ?? 0)"
			case .broadcast(let session): "broadcast \(session.id)"
			case .newFolder(let session, _): "folder \(session.id)"
			case .kick(let person, let session): "kick \(session.id) \(person.id)"
			case .ban(let person, let session): "ban \(session.id) \(person.id)"
			case .registration: "registration"
			case .profile(let session, let login, _): "profile \(session.id) \(login)"
			case .waiting: "waiting"
			case .password(let session): "password \(session.id)"
			case .page(let session): "page \(session.id)"
			case .newCodes(let session): "codes \(session.id)"
			case .newTracker: "tracker"
			case .importSettings: "import"
			}
		}
	}

	/// What the user has to confirm before a bookmark or tracker is removed.
	struct Removal {
		let title: String
		let message: String
		let perform: @MainActor () -> Void
	}

	/// Why a server has refused the login of a bookmark. It counts until the bookmark has another one.
	private struct RefusedLogin {
		let owner: String
		let reason: String
	}

	enum Question {
		case remove(Removal)
		case disconnect(Session)
		case clearMessages(Session)
		case clearNews(Session)
		/// An entry of a board, or a whole topic if all replies are deleted as well.
		case deleteEntry(StoredEntry, replyCount: Int?, Session)
		case deleteBoard(BoardContents, Session)
		case delete([RemoteFile], Session)
		case deleteLine(Transcript.Entry, Session)
		case saveDetails(FileDetails.Unsaved, Session)
		case removeTransfer(Transfer, Session)
	}

	/// Who waits until somebody approves the account.
	struct Applicant {
		var address: ServerAddress
		var login: String
		/// Whether the application was sent just now.
		var isNew = false
		/// Whether the user is a guest on the server meanwhile.
		var isGuest = false

		fileprivate var key: String { Self.key(login: login, address: address) }

		fileprivate static func key(login: String, address: ServerAddress) -> String {
			"\(login)@\(address.key)"
		}
	}

	struct Request {
		var address: ServerAddress
		/// `nil` for the login of the bookmark, with the password in the keychain.
		var credentials: Credentials?
		var bookmark: Bookmark?
		var savesBookmark = false
		/// Whether the user comes as a guest because the account is not approved yet.
		var isInsteadOfWaiting = false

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
		didSet {
			if let session = shownSession?.session, session.display.isCollapsed {
				session.display.isCollapsed = false
			}

			updateShownPages()
		}
	}

	/// What the window with the settings shows.
	var settingsPage = SettingsView.Page.general
	var settingsBookmark: Bookmark.ID?
	@ObservationIgnored var language = AppLanguage()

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

	/// The field whose text the menu can format.
	let formatting = FormattingFocus()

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
	private let pictureCache: PictureCache?
	private let memberIconCache: MemberIconCache?
	let previews = Previews()
	private var attempt: Task<Void, Never>? {
		didSet {
			if attempt == nil {
				connectingBookmark = nil
			}
		}
	}
	/// The bookmark that the user is connecting to.
	private(set) var connectingBookmark: Bookmark.ID?
	private var refusedLogins: [Bookmark.ID: RefusedLogin] = [:]
	/// The last link that was opened, until it is shown.
	@ObservationIgnored private var link: URL?
	/// From the beginning, because a link that starts the application comes first.
	@ObservationIgnored private var isConnectingAtStart: Bool
	/// The sessions that get a bookmark, or a new password in the one that they have, when they are connected again.
	private var sessionsToSave: Set<Session.ID> = []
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
		pictureCache: PictureCache? = nil, memberIconCache: MemberIconCache? = nil, serviceBrowser: any ServiceBrowser = BonjourBrowser(), eventPresenter: (any EventPresenter)? = nil,
		oldClient: (any OldClient)? = nil, connectsAtStart: Bool = false) {
		isConnectingAtStart = connectsAtStart
		self.settings = settings
		self.certificates = certificates
		self.passwords = passwords
		self.pictureCache = pictureCache
		self.memberIconCache = memberIconCache
		localServers = LocalServers(browser: serviceBrowser)
		self.oldClient = oldClient
		events = EventCenter(settings: settings, presenter: eventPresenter)
		alerts.didFail = { [weak self] failure in
			if let self {
				events.post(.error, title: failure.title, text: failure.message, page: nil, isSeen: isWindowActive)
			}
		}

		observeChanges { [weak self] in self?.unreadCount } change: { [weak self] in self?.events.setBadge($0) }
		observeChanges { [weak self] in self?.profiles } change: { [weak self] _ in self?.sendProfiles() }
	}

	var isConnecting: Bool {
		attempt != nil
	}

	/// The bookmarks of servers that are not in the list of servers.
	var availableBookmarks: [Bookmark] {
		settings.bookmarks.filter { session(of: $0) == nil }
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
		case .messages, .news, .boards, .files, .search, .transfers, .accounts, .codes, .applications, .pages, .connects, .newFiles, .serverSettings, .monitor, .eventLog: nil
		}
	}

	/// What the user has not seen.
	private var unreadCount: Int {
		sessions.reduce(0) { $0 + $1.unreadCount }
	}

	var runningTransferCount: Int {
		sessions.reduce(0) { $0 + $1.runningTransferCount }
	}

	private var profiles: [Profile] {
		sessions.map { settings.profile(for: $0.bookmarkID) }
	}

	private func sendProfiles() {
		sessions.forEach { $0.sendProfile() }
	}

	/// Saves what the user is still typing in the settings, and tells the servers while there is time.
	func finishEditing() {
		unfinishedEdits.save()
		sendProfiles()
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
			let page = shownSession?.session === session ? shownSession?.page : nil
			let shownPage = isWindowActive ? page : nil

			session.boards.isInWindow = page == .boards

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
			show(next.has(page) ? page : [.news, .boards].contains(page) ? next.newsPage : .chat, of: next)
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

		return switch page {
		case .files, .news, .boards: true
		case .accounts: session.accounts.canList
		case .codes: session.codes.canList
		case .pages: session.pages.canList
		case .applications: session.applications.canList
		case .connects: session.connects.canList
		case .newFiles: session.newFiles.canList
		case .serverSettings: session.configuration.canLoad
		case .monitor: session.monitor.canLoad
		case .eventLog: session.eventLog.canLoad
		case .chat, .privateChat, .messages, .search, .transfers: false
		}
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
			case .boards: session.boards.reload()
			case .accounts: session.accounts.load()
			case .codes: session.codes.load()
			case .pages: session.pages.load()
			case .applications: session.applications.load()
			case .connects: session.connects.load()
			case .newFiles: session.newFiles.load()
			case .serverSettings: session.configuration.load()
			case .monitor: session.monitor.load()
			case .eventLog: session.eventLog.load()
			case .chat, .privateChat, .messages, .search, .transfers: break
			}
		}
	}

	// MARK: - Connecting

	/// Connects to the server in the form, or shows how to get an account if it has an invitation and no login.
	func connect() {
		if form.login.isEmpty, let invitation = Invitation(form.address) { return open(invitation) }

		guard let address = checkedAddress() else { return }

		start(Request(address: address,
			credentials: Credentials(login: Credentials.name(for: form.login), password: form.password),
			savesBookmark: form.savesBookmark))
	}

	/// The address in the form. If it is none, the user is told.
	private func checkedAddress() -> ServerAddress? {
		let address = ServerAddress(form.address)

		if address == nil {
			alerts.show(.failure(AlertQueue.Failure(
				title: String(localized: "Invalid Address"),
				message: String(localized: "Enter the name or address of a server, with a port if it is not \(String(ServerAddress.defaultPort))."))))
		}

		return address
	}

	/// Asks the server in the form whether users can create accounts, and shows what is needed for one.
	func askForRegistration() {
		if let invitation = Invitation(form.address) {
			open(invitation)
		} else if let address = checkedAddress() {
			askForRegistration(at: address)
		}
	}

	/// Shows the form for the account that somebody is invited to. Whoever already has one is asked first, but not who still waits for it.
	private func open(_ invitation: Invitation) {
		let key = invitation.address.key
		let owner: (login: String, name: String)?

		if let session = sessions.first(where: { $0.address.key == key && $0.login.lowercased() != Credentials.guest }) {
			owner = (session.login, session.name)
			show(.chat, of: session)
		} else if let bookmark = settings.bookmarks.first(where: {
			$0.address.key == key && $0.loginOrGuest.lowercased() != Credentials.guest && settings.applications[Applicant.key(login: $0.login, address: $0.address)] == nil
		}) {
			owner = (bookmark.loginOrGuest, bookmark.label)
			show(.bookmark(bookmark.id))
		} else {
			owner = nil
		}

		if let owner {
			removeCode(for: invitation.address)
			alerts.show(.account(AlertQueue.AccountQuestion(login: owner.login, serverName: owner.name, address: invitation.address) { [weak self] in self?.askForRegistration(with: invitation) }))
		} else {
			askForRegistration(with: invitation)
		}
	}

	private func askForRegistration(with invitation: Invitation) {
		if let guest = sessions.first(where: { $0.address.key == invitation.address.key && $0.canRegister }) {
			removeCode(for: invitation.address)
			show(.chat, of: guest)
			sheet = .registration(Registration(guest: guest, code: invitation.code))
		} else {
			askForRegistration(at: invitation.address, code: invitation.code)
		}
	}

	/// An invitation only stays in the form until the server has said who can create accounts, so that the user can try it again before that.
	private func removeCode(for address: ServerAddress) {
		if Invitation(form.address)?.address.key == address.key {
			form.address = address.encoded.displayName
		}
	}

	private func askForRegistration(at address: ServerAddress, code: String = "", accepting change: CertificateChange? = nil) {
		guard !isConnecting else { return }

		attempt = Task { [self] in
			do {
				if let change {
					try await certificates.accept(change)
				}

				let offer = try await RegistrationOffer.request(from: address, certificates: certificates)

				guard !Task.isCancelled else { return }

				attempt = nil
				removeCode(for: address)

				guard offer.mode != .off else {
					return alerts.show(.failure(AlertQueue.Failure(title: String(localized: "No New Accounts"),
						message: String(localized: "This server doesn't let users create accounts themselves. Please ask its administrator for one."))))
				}

				sheet = .registration(Registration(address: address, offer: offer, login: form.login, code: code, savesBookmark: form.savesBookmark))
			} catch {
				guard !Task.isCancelled else { return }

				attempt = nil

				if case LinkError.certificateChanged(let change) = error {
					alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) { [weak self] in
						self?.askForRegistration(at: address, code: code, accepting: change)
					}))
				} else {
					alerts.show(error)
				}
			}
		}
	}

	/// Creates the account and logs in with it.
	func register(_ registration: Registration) {
		registration.start(as: settings.profile(for: registration.guest?.bookmarkID), certificates: certificates) { [weak self] result in
			self?.finish(registration, with: result)
		}
	}

	func finish(_ registration: Registration, with result: Result<Login, any Error>) {
		sheet = nil

		switch result {
		case .failure(RegistrationFailure.waiting):
			let applicant = Applicant(address: registration.address, login: registration.login, isNew: true, isGuest: registration.guest?.isConnected == true)

			// A guest keeps the bookmark, which still works.
			if registration.savesBookmark {
				saveBookmark(for: applicant, serverName: registration.serverName, password: registration.password)
			}

			settings.applications[applicant.key] = .now
			sheet = .waiting(applicant)

		case .success(let login):
			if ServerAddress(form.address)?.key == registration.address.key {
				form = Form()
			}

			var bookmark = registration.savesBookmark ? registration.guest?.bookmark : nil

			// The bookmark of the guest is for the new login from now on. It may be for another server by now.
			if bookmark?.address.key == registration.address.key {
				bookmark?.login = registration.login
				bookmark.map { settings.bookmarks[like: $0] = $0 }
			} else {
				bookmark = nil
			}

			if let guest = registration.guest {
				// The guest stays beside the new login until everything is saved, sent or given up.
				if guest.hasUnsavedChanges || guest.hasDrafts || guest.runningTransferCount > 0 {
					if bookmark != nil {
						guest.bookmarkID = nil
					}
				} else {
					close(guest)
				}
			}

			finish(Request(address: registration.address, credentials: registration.credentials, bookmark: bookmark,
				savesBookmark: registration.savesBookmark && bookmark == nil), with: login, acceptsCertificate: false, credentials: registration.credentials)

		case .failure(let error):
			// The account exists, so that connecting is all that is left to do.
			form = Form(address: registration.address.encoded.displayName, login: registration.login, password: registration.password,
				savesBookmark: registration.savesBookmark)
			show(.start)
			alerts.show(error)
		}
	}

	/// The password is right, although it can't be used yet. After an earlier application there can already be a bookmark.
	private func saveBookmark(for applicant: Applicant, serverName: String = "", password: String) {
		let bookmark = settings.bookmarks.first { $0.address.key == applicant.address.key && $0.login == applicant.login } ??
			Bookmark(name: "", address: applicant.address, login: applicant.login, serverName: serverName)

		if !settings.bookmarks.contains(where: { $0.id == bookmark.id }) {
			settings.bookmarks.append(bookmark)
		}

		save(password, for: bookmark)
	}

	/// Comes in without the account that nobody has approved yet.
	func connectAsGuest(insteadOf applicant: Applicant) {
		sheet = nil
		start(Request(address: applicant.address, credentials: Credentials(login: Credentials.guest, password: ""), isInsteadOfWaiting: true))
	}

	/// `password` is what the user has typed instead of the saved one. It is saved if it is right.
	func connect(to bookmark: Bookmark, password: String? = nil) {
		unfinishedEdits.save()

		// The user may have been changing it.
		let bookmark = settings.bookmarks[like: bookmark]

		start(Request(address: bookmark.address, credentials: password.map { Credentials(login: bookmark.loginOrGuest, password: $0) },
			bookmark: bookmark))
	}

	private func session(of bookmark: Bookmark) -> Session? {
		sessions.first { $0.bookmarkID == bookmark.id }
	}

	func canOpen(_ bookmark: Bookmark) -> Bool {
		session(of: bookmark) != nil || !isConnecting
	}

	/// Shows the server of a bookmark, and connects to it if necessary.
	func open(_ bookmark: Bookmark) {
		if let session = session(of: bookmark) {
			if shownSession?.session === session {
				openWindow()
			} else {
				show(.chat, of: session)
			}

			if !session.isConnected {
				session.reconnect()
			}
		} else if !isConnecting {
			show(.bookmark(bookmark.id))
			connect(to: bookmark)
		}
	}

	/// Connects again with another password, which the bookmark gets if it is right.
	func reconnect(_ session: Session, password: String) {
		if session.bookmark != nil {
			sessionsToSave.insert(session.id)
		}

		session.reconnect(with: Credentials(login: session.credentials.login, password: password))
	}

	/// Why the server has refused what the bookmark has.
	func refusal(of bookmark: Bookmark) -> String? {
		refusedLogins[bookmark.id].flatMap { $0.owner == bookmark.passwordOwner ? $0.reason : nil }
	}

	/// Fills in a form with the server or tracker of a link. The user decides whether to connect, or to create the account of an invitation.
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
		} else if let invitation = Invitation(link.absoluteString) {
			guard sheet == nil else { return }

			self.link = nil
			form = Form(address: invitation.link)
			show(.start)
			open(invitation)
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

		unfinishedEdits.save()

		if let session = sessions.first(where: { $0.address == request.address && $0.credentials.login == request.login }) {
			show(.chat, of: session)

			if request.bookmark == nil {
				form = Form()
			}

			if let bookmark = request.bookmark, session.bookmark == nil || !session.isConnected {
				session.bookmarkID = bookmark.id
			}

			if session.isConnected {
				if request.savesBookmark {
					saveBookmark(for: session)
				}
			} else {
				if request.savesBookmark {
					sessionsToSave.insert(session.id)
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

				let applicant = Applicant(address: request.address, login: request.login)
				let isDeclined = error.isRefusedLogin && !credentials.password.isEmpty && settings.applications[applicant.key] != nil

				if case LinkError.certificateChanged(let change) = error {
					alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) { [weak self] in
						self?.start(request, accepting: change)
					}))
				} else if error.isWaitingForApproval {
					if let bookmark = request.bookmark, request.credentials != nil {
						save(credentials.password, for: bookmark)
					} else if request.savesBookmark {
						saveBookmark(for: applicant, password: credentials.password)
					}

					settings.applications[applicant.key] = .now
					sheet = .waiting(applicant)
				} else if error.isRefusedLogin, let bookmark = request.bookmark {
					refuse(bookmark, because: isDeclined ? DeclinedApplication() : credentials.explain(error, for: bookmark))
				} else if isDeclined {
					alerts.show(DeclinedApplication())
				} else if error.isRefusedLogin, request.isInsteadOfWaiting {
					alerts.show(.failure(AlertQueue.Failure(title: String(localized: "No Guests"),
						message: String(localized: "This server doesn't let guests in. You can log in as soon as your account is approved."))))
				} else {
					alerts.show(error)
				}
			}
		}

		connectingBookmark = request.bookmark?.id
	}

	/// Shows the bookmark, where the user can enter another password.
	private func refuse(_ bookmark: Bookmark, because error: any Error) {
		refusedLogins[bookmark.id] = RefusedLogin(owner: bookmark.passwordOwner, reason: error.reasonOrTitle)
		events.post(.error, server: bookmark.label, text: error.fullDescription, page: .bookmark(bookmark.id), isSeen: isWindowActive)
		show(.bookmark(bookmark.id))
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
			certificates: certificates, alerts: alerts, reservedPaths: reservedPaths, pictureCache: pictureCache, memberIconCache: memberIconCache)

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
		session.pictures.show = { [previews, settings, id = session.id] in previews.show($0, $1, isPrivate: $2, settings: settings, of: id) }

		if request.bookmark == nil {
			form = Form()
		}

		session.finishEdits = { [unfinishedEdits] in unfinishedEdits.save() }
		session.savedCredentials = { [weak self, weak session] in
			guard let self, let session else { return nil }

			return try await savedCredentials(for: session)
		}

		session.didReconnect = { [weak self, weak session] in
			guard let self, let session, sessionsToSave.remove(session.id) != nil else { return }

			if session.bookmark == nil {
				saveBookmark(for: session)
			} else {
				savePassword(of: session)
			}
		}

		session.didChangePassword = { [weak self, address = session.address] in self?.passwordChanged(of: $0, to: $1, at: address) }

		let key = Applicant.key(login: request.login, address: request.address)

		if settings.applications[key] != nil {
			settings.applications[key] = nil
		}

		if request.savesBookmark {
			saveBookmark(for: session)
		}

		if let bookmark = request.bookmark {
			refusedLogins[bookmark.id] = nil

			if request.credentials != nil {
				savePassword(of: session)
			}
		}

		sessions.append(session)
		page = .session(session.id, .chat)
		report(.connected, String(localized: "Connected to \(session.name)"), .chat, of: session)
	}

	private func report(_ kind: EventKind, _ text: String, _ page: SessionPage, of session: Session) {
		let page = Page.session(session.id, page)
		let namesServer = kind == .connected || kind == .disconnected
		// Invitations are above each page of the server.
		let isShown = kind == .invitation ? shownSession?.session === session : page == self.page

		events.post(kind, server: namesServer ? "" : session.name, text: text, page: page, isSeen: isWindowActive && isShown)
	}

	// MARK: - Disconnecting

	/// Whether to ask before the connections end: if the user wants that, or if it would stop transfers, or lose what was changed or
	/// pictures that were chosen.
	func mustConfirmEnd(of sessions: [Session]) -> Bool {
		sessions.contains { $0.isConnected && settings.confirmsDisconnect || $0.hasUnsavedChanges || $0.hasUnsentPictures || $0.runningTransferCount > 0 }
	}

	func disconnect(from session: Session) {
		if mustConfirmEnd(of: [session]) {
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
		guard session.bookmark == nil else { return }

		let bookmark = Bookmark(name: "", address: session.address, login: session.credentials.login, display: session.display)

		settings.bookmarks.append(bookmark)
		save(session.credentials.password, for: bookmark)
		session.bookmarkID = bookmark.id
	}

	/// All bookmarks for the login that have a password get the new one, and the other sessions use it when they connect again.
	private func passwordChanged(of login: String, to password: String, at address: ServerAddress) {
		let affected = sessions.filter { $0.address.key == address.key && $0.credentials.login == login }

		guard !affected.isEmpty else { return }

		affected.forEach { $0.adoptPassword(password) }

		for bookmark in settings.bookmarks where bookmark.address.key == address.key && bookmark.loginOrGuest == login {
			save(password, for: bookmark, onlyReplacing: true)
		}
	}

	/// The user may have changed the bookmark meanwhile, so that it is for another server.
	private func savePassword(of session: Session) {
		if let bookmark = session.bookmark, bookmark.address.key == session.address.key, bookmark.loginOrGuest == session.credentials.login {
			save(session.credentials.password, for: bookmark)
		}
	}

	func canAddBookmark(for session: Session) -> Bool {
		session.isConnected && session.bookmark == nil
	}

	func addBookmark(for session: Session) {
		if canAddBookmark(for: session) {
			saveBookmark(for: session)
		}
	}

	/// Adds what the user is looking at: the connected server or the one that is selected in a tracker.
	func addShownBookmark() {
		if let session = shownSession?.session {
			addBookmark(for: session)
		} else {
			addBookmark(for: shownTracker?.selectedServer)
		}
	}

	var canAddShownBookmark: Bool {
		shownSession.map { canAddBookmark(for: $0.session) } ?? canAddBookmark(for: shownTracker?.selectedServer)
	}

	/// Gives a server another name, which needs a bookmark. Without a name, it has its own again.
	func rename(_ session: Session, to name: String) {
		if session.bookmark == nil {
			guard !name.isEmpty else { return session.display.name = nil }

			saveBookmark(for: session)
		}

		if let bookmark = session.bookmark {
			rename(bookmark, to: name)
		}
	}

	func rename(_ bookmark: Bookmark, to name: String) {
		settings.bookmarks[like: bookmark].name = name
		settings.bookmarks[like: bookmark].display.name = nil
	}

	/// What tells a server from others in the sidebar that have the same name: the address or, if that is the same, too, the login.
	func distinction(of session: Session) -> String? {
		distinction(of: session.names, login: session.credentials.login)
	}

	func distinction(of bookmark: Bookmark) -> String? {
		distinction(of: bookmark.names, login: bookmark.loginOrGuest)
	}

	private func distinction(of names: ServerNames, login: String) -> String? {
		let same = (sessions.map(\.names) + availableBookmarks.map(\.names)).filter { $0.label == names.label }

		guard same.count > 1 else { return nil }

		return same.count { $0.address == names.address } > 1 ? login : names.address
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

	func removal(of bookmark: Bookmark) -> Removal {
		Removal(title: String(localized: "Are you sure you want to remove the bookmark “\(bookmark.label)”?"),
			message: String(localized: "Its saved password will be removed, too.")) { self.remove(bookmark) }
	}

	func removal(of tracker: TrackerBookmark) -> Removal {
		Removal(title: String(localized: "Are you sure you want to remove the tracker “\(tracker.name)”?"),
			message: String(localized: "This cannot be undone.")) { self.remove(tracker) }
	}

	func remove(_ bookmark: Bookmark) {
		settings.bookmarks.removeAll { $0.id == bookmark.id }
		save("", for: bookmark)
		refusedLogins[bookmark.id] = nil

		if page == .bookmark(bookmark.id) {
			page = .start
		}
	}

	/// Remembers a server without connecting to it.
	func addBookmark(serverName: String, address: ServerAddress) {
		if bookmark(of: address) == nil {
			settings.bookmarks.append(Bookmark(name: "", address: address, login: Credentials.guest, serverName: serverName))
		}
	}

	func canAddBookmark(for server: ListedServer?) -> Bool {
		server?.address.map { bookmark(of: $0) == nil } ?? false
	}

	func addBookmark(for server: ListedServer?) {
		if let server, let address = server.address {
			addBookmark(serverName: server.name, address: address)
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
			form = Form(address: address.encoded.displayName)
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

	/// Asks once about the settings of the original Wired Classic, if there are any.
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
				message: String(localized: "There are no settings of the original Wired Classic (up to 1.4.x) on this Mac."))))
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

	/// An empty password removes the old one. A bookmark that was removed gets none any more, and with `onlyReplacing` neither
	/// does one without a password.
	func save(_ password: String, for bookmark: Bookmark, onlyReplacing: Bool = false) {
		guard password.isEmpty || settings.bookmarks.contains(where: { $0.id == bookmark.id }) else { return }

		refusedLogins[bookmark.id] = nil
		unsavedPasswordCount += 1
		passwordChange = Task { [passwordChange] in
			await passwordChange?.value

			do {
				let isWanted = if onlyReplacing { try await !passwords.password(for: bookmark).isEmpty } else { true }

				if isWanted {
					try await passwords.setPassword(password, for: bookmark)
				}
			} catch {
				if isFinishing {
					finishingError = error
				} else {
					alerts.show(error, of: bookmark.label)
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
	/// The address in a link, or the link itself if it has none. A login never becomes part of it, and no letters that can look like others.
	func address(of service: ServerAddress.Service) -> String {
		guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return "" }

		components.user = nil
		components.password = nil

		let link = components.string ?? ""

		return ServerAddress(link, of: service)?.encoded.displayName(of: service) ?? link
	}
}
