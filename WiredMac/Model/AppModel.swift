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

	struct Failure: Equatable {
		var title: String
		var message: String
	}

	struct Request {
		var address: ServerAddress
		var credentials: Credentials
		var bookmark: Bookmark?
		var savesBookmark = false
	}

	/// Whether to accept the new certificate of a server. The connection is already closed.
	struct CertificateQuestion {
		var change: CertificateChange
		var request: Request
	}

	struct Connection: Identifiable {
		var session: Session
		var bookmarkID: Bookmark.ID?

		var id: ObjectIdentifier { session.id }
	}

	var form = Form()
	var failure: Failure?
	var certificateQuestion: CertificateQuestion?

	private(set) var connections: [Connection] = []

	let settings: Settings

	private let certificates: CertificateStore
	private let passwords: any PasswordStore
	private var attempt: Task<Void, Never>?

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
			failure = Failure(title: String(localized: "Invalid Address"),
				message: String(localized: "Enter the name or address of a server, with a port if it is not \(String(ServerAddress.defaultPort))."))

			return
		}

		let login = form.login.trimmingCharacters(in: .whitespaces)

		start(Request(address: address,
			credentials: Credentials(login: login.isEmpty ? Credentials.guest : login, password: form.password),
			savesBookmark: form.savesBookmark))
	}

	func connect(to bookmark: Bookmark) {
		do {
			let password = try passwords.password(for: bookmark)

			start(Request(address: bookmark.address, credentials: Credentials(login: bookmark.login, password: password),
				bookmark: bookmark))
		} catch {
			show(error)
		}
	}

	func cancel() {
		attempt?.cancel()
		attempt = nil
	}

	/// Trusts the new certificate and connects again.
	func accept(_ question: CertificateQuestion) {
		start(question.request, accepting: question.change)
	}

	private func start(_ request: Request, accepting change: CertificateChange? = nil) {
		guard !isConnecting else { return }

		attempt = Task {
			do {
				if let change {
					try await certificates.accept(change)
				}

				let session = try await Session.logIn(to: request.address, with: request.credentials, as: settings.profile,
					certificates: certificates)

				try Task.checkCancellation()
				attempt = nil
				finish(request, with: session)
			} catch {
				// After `cancel()`, there may already be another attempt.
				guard !Task.isCancelled else { return }

				attempt = nil

				if case LinkError.certificateChanged(let change) = error {
					certificateQuestion = CertificateQuestion(change: change, request: request)
				} else {
					show(error)
				}
			}
		}
	}

	private func finish(_ request: Request, with session: Session) {
		var bookmark = request.bookmark

		if request.savesBookmark {
			bookmark = save(request, named: session.name)
		}

		form = Form()

		let connection = Connection(session: session, bookmarkID: bookmark?.id)

		connections.append(connection)

		Task {
			do {
				try await session.run()
			} catch {
				show(error, of: session)
			}

			connections.removeAll { $0.id == connection.id }
		}
	}

	// MARK: - Bookmarks

	func remove(_ bookmark: Bookmark) {
		do {
			try passwords.setPassword("", for: bookmark)
			settings.bookmarks.removeAll { $0.id == bookmark.id }
		} catch {
			show(error)
		}
	}

	private func save(_ request: Request, named name: String) -> Bookmark? {
		let bookmark = Bookmark(name: name, address: request.address, login: request.credentials.login)

		do {
			try passwords.setPassword(request.credentials.password, for: bookmark)
			settings.bookmarks.append(bookmark)

			return bookmark
		} catch {
			show(error)

			return nil
		}
	}

	// MARK: - Errors

	private func show(_ error: any Error, of session: Session? = nil) {
		let localized = error as? any LocalizedError
		let title = localized?.errorDescription ?? error.localizedDescription

		failure = Failure(title: session.map { "\($0.name): \(title)" } ?? title, message: localized?.failureReason ?? "")
	}
}
