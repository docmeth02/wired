import Foundation
import Observation

/// The state of the application: the start screen and the connections.
@MainActor @Observable
final class AppModel {
	/// The input on the start screen.
	struct Form: Equatable {
		var address = ""
		var login = ""
		var password = ""
		var savesBookmark = false
	}

	struct Request {
		var address: ServerAddress
		/// `nil` for the login of the bookmark, with the password in the keychain.
		var credentials: Credentials?
		var bookmark: Bookmark?
		var savesBookmark = false
	}

	struct Connection: Identifiable {
		var session: Session
		var bookmarkID: Bookmark.ID?

		var id: ObjectIdentifier { session.id }
	}

	var form = Form()

	private(set) var connections: [Connection] = []

	let settings: Settings
	let alerts = AlertQueue()

	private let certificates: CertificateStore
	private let passwords: any PasswordStore
	private var attempt: Task<Void, Never>?
	/// The last change of a password. The next one waits for it.
	private var passwordChange: Task<Void, Never>?

	init(settings: Settings, certificates: CertificateStore, passwords: any PasswordStore) {
		self.settings = settings
		self.certificates = certificates
		self.passwords = passwords
	}

	var isConnecting: Bool {
		attempt != nil
	}

	/// The bookmarks of servers that are not connected.
	var availableBookmarks: [Bookmark] {
		settings.bookmarks.filter { bookmark in
			!connections.contains { $0.bookmarkID == bookmark.id }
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

		let login = form.login.trimmingCharacters(in: .whitespaces)

		start(Request(address: address,
			credentials: Credentials(login: login.isEmpty ? Credentials.guest : login, password: form.password),
			savesBookmark: form.savesBookmark))
	}

	func connect(to bookmark: Bookmark) {
		start(Request(address: bookmark.address, bookmark: bookmark))
	}

	func cancel() {
		attempt?.cancel()
		attempt = nil
	}

	private func start(_ request: Request, accepting change: CertificateChange? = nil) {
		guard !isConnecting else { return }

		attempt = Task { [self] in
			do {
				if let change {
					try await certificates.accept(change)
				}

				let credentials = try await credentials(for: request)
				let session = try await Session.logIn(to: request.address, with: credentials, as: settings.profile,
					certificates: certificates)

				try Task.checkCancellation()
				attempt = nil
				finish(request, with: session, credentials: credentials)
			} catch {
				// After `cancel()`, there may already be another attempt.
				guard !Task.isCancelled else { return }

				attempt = nil

				if case LinkError.certificateChanged(let change) = error {
					alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) { [weak self] in
						self?.start(request, accepting: change)
					}))
				} else {
					alerts.show(error)
				}
			}
		}
	}

	private func credentials(for request: Request) async throws -> Credentials {
		if let credentials = request.credentials { return credentials }
		guard let bookmark = request.bookmark else { return Credentials(login: Credentials.guest, password: "") }

		await passwordChange?.value

		return Credentials(login: bookmark.login, password: try await passwords.password(for: bookmark))
	}

	private func finish(_ request: Request, with session: Session, credentials: Credentials) {
		var bookmark = request.bookmark

		if bookmark == nil {
			form = Form()
		}

		if request.savesBookmark {
			let newBookmark = Bookmark(name: session.name, address: request.address, login: credentials.login)

			settings.bookmarks.append(newBookmark)
			save(credentials.password, for: newBookmark)
			bookmark = newBookmark
		}

		let connection = Connection(session: session, bookmarkID: bookmark?.id)

		connections.append(connection)

		Task {
			do {
				try await session.run()
			} catch {
				alerts.show(error, of: session.name)
			}

			connections.removeAll { $0.id == connection.id }
		}
	}

	// MARK: - Bookmarks

	func remove(_ bookmark: Bookmark) {
		settings.bookmarks.removeAll { $0.id == bookmark.id }
		save("", for: bookmark)
	}

	private func save(_ password: String, for bookmark: Bookmark) {
		passwordChange = Task { [passwordChange] in
			await passwordChange?.value

			do {
				try await passwords.setPassword(password, for: bookmark)
			} catch {
				alerts.show(error)
			}
		}
	}
}
