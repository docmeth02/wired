import Foundation
import Observation

/// Why there is no session with a new account.
enum RegistrationFailure: Error, Equatable {
	/// The server has created none.
	case refused(ServerError)
	/// The server has kept the application until somebody decides.
	case waiting
	/// The connection was lost before the server has answered.
	case unclear
	/// The account exists, but the login has failed.
	case notLoggedIn(reason: String)
}

extension RegistrationFailure: LocalizedError {
	var errorDescription: String? { String(localized: "Account Not Created") }

	var failureReason: String? {
		switch self {
		case .refused(let error):
			switch error.code {
			case .accountExists: String(localized: "This login is already taken or reserved. Please choose another one.")
			case .contentRefused: String(localized: "The server does not accept this login or password.")
			default: error.reasonOrTitle
			}
		case .waiting: ServerError(code: .waitingForApproval, text: "").failureReason
		case .unclear:
			String(localized: "The connection was lost before the server answered. If the account was created, you can already log in with it.")
		case .notLoggedIn(let reason):
			String(localized: "The account was created, but you are not logged in: \(reason)")
		}
	}
}

/// What a server says about new accounts to somebody who has not logged in.
struct RegistrationOffer: Equatable, Sendable {
	var serverName: String
	var mode: RegistrationMode

	/// Asks the server and disconnects, because it doesn't wait until somebody has filled in a form.
	static func request(from address: ServerAddress, certificates: CertificateStore, timeLimit: Duration = .seconds(30)) async throws -> RegistrationOffer {
		let link = try await Link.open(address, certificates: certificates)
		let timer = Task {
			try await Task.sleep(for: timeLimit)
			link.close()
		}

		defer {
			timer.cancel()
			link.close()
		}

		var offer = RegistrationOffer(serverName: "", mode: .off)

		link.send(.hello)

		for try await messages in link.messages {
			for message in messages {
				switch message {
				case .serverInfo(let info):
					offer.serverName = info.name
					link.send(.client(version: Login.clientVersion, offer: info.offer))
					link.send(.ping)

				case .agreement(let agreement):
					guard let agreement else { throw LinkError.otherDraft }

					offer.mode = agreement.registration

				case .error(let error):
					throw error

				case .pong:
					return offer

				default:
					break
				}
			}
		}

		try Task.checkCancellation()

		throw LinkError.closedByServer
	}
}

extension Agreement {
	/// How somebody can get an account on the server.
	var registration: RegistrationMode {
		capabilities.contains(.account) ? parameters.registration : .off
	}
}

/// What is wrong with a new password. The server can't tell, since it never gets the password itself.
enum PasswordProblem: Equatable {
	case tooShort, sameAsLogin, sameAsBefore, notRepeated

	static let minimumLength = 8

	init?(of password: String, repeated: String, login: String, old: String? = nil) {
		if password.count < Self.minimumLength {
			self = .tooShort
		} else if password.lowercased() == login.lowercased() {
			self = .sameAsLogin
		} else if password == old {
			self = .sameAsBefore
		} else if password != repeated {
			self = .notRepeated
		} else {
			return nil
		}
	}

	var description: String {
		switch self {
		case .tooShort: String(localized: "The password needs at least \(Self.minimumLength) characters.")
		case .sameAsLogin: String(localized: "The password must not be the login.")
		case .sameAsBefore: String(localized: "The new password is the same as the old one.")
		case .notRepeated: String(localized: "The passwords are not the same.")
		}
	}

	/// Why the server has not changed a password.
	static func explain(_ error: any Error) -> String {
		switch error {
		case let error as ServerError where error.code == .loginFailed: String(localized: "The old password is wrong.")
		case let error as ServerError where error.code == .contentRefused: String(localized: "The server does not accept the new password.")
		case is LinkError: String(localized: "The connection was lost before the server answered. If it refuses the old password the next time, try the new one.")
		default: error.reasonOrTitle
		}
	}
}

/// A new account on a server, as far as the user has filled in the form.
@MainActor @Observable
final class Registration: Identifiable {
	/// What the user can fill in wrongly.
	enum Problem: Equatable {
		case login, code, text
		case password(PasswordProblem)

		var description: String {
			switch self {
			case .login: String(localized: "A login has up to 32 letters without accents, digits, dots, hyphens and underscores.")
			case .code: String(localized: "An invitation code has 16 letters and digits.")
			case .text: String(localized: "The text is too long.")
			case .password(let problem): problem.description
			}
		}
	}

	private static let maximumLoginLength = 32
	/// In bytes.
	private static let maximumTextLength = 1000
	private static let reservedLogins = [Credentials.guest, "admin"]

	let address: ServerAddress
	let serverName: String
	/// The guest who wants an account.
	let guest: Session?
	private var offeredMode: RegistrationMode

	var login = ""
	var password = ""
	var repeatedPassword = ""
	var code = ""
	/// Introduces the user to those who approve accounts.
	var text = ""
	/// Whether the new login is saved in a bookmark, which is that of the guest if there is one.
	var savesBookmark = true

	private(set) var isRunning = false
	/// Whether the link of an invitation had something else in the place of the code.
	private var hasUnusableLink = false
	/// Why the last attempt has failed.
	private(set) var failure: String?

	@ObservationIgnored private var attempt: Task<Void, Never>?

	init(address: ServerAddress, offer: RegistrationOffer, login: String = "", code: String = "", savesBookmark: Bool = true) {
		self.address = address
		serverName = offer.serverName.isEmpty ? address.displayName : offer.serverName
		offeredMode = offer.mode
		guest = nil
		self.login = login
		self.savesBookmark = savesBookmark
		use(code)
	}

	init(guest: Session, code: String = "") {
		address = guest.address
		serverName = guest.name
		offeredMode = guest.agreement?.registration ?? .off
		self.guest = guest
		use(code)
	}

	/// Fills in a code from a link as people read it. Anybody can write a link, so nothing else gets into the field.
	private func use(_ code: String) {
		self.code = InvitationCode.normalized(code).map(InvitationCode.grouped) ?? ""
		hasUnusableLink = self.code.isEmpty && !code.isEmpty
	}

	/// Why there is no code in the field.
	var linkProblem: String? {
		hasUnusableLink && mode != .open && code.isEmpty ? String(localized: "The link has no valid invitation code.") : nil
	}

	/// This can change while a guest is connected.
	var mode: RegistrationMode {
		guest.flatMap { $0.isConnected ? $0.agreement?.registration : nil } ?? offeredMode
	}

	var needsCode: Bool {
		mode == .invite
	}

	/// Whether somebody has to approve the account. Those who have a code don't have to wait.
	var needsApproval: Bool {
		mode == .approval && code.allSatisfy(\.isWhitespace)
	}

	/// What is wrong with the fields that are not empty.
	var problem: Problem? {
		if !login.isEmpty, !isLoginValid {
			.login
		} else if !password.isEmpty, let problem = PasswordProblem(of: password, repeated: repeatedPassword, login: login),
			problem != .notRepeated || !repeatedPassword.isEmpty {
			.password(problem)
		} else if needsApproval, text.utf8.count > Self.maximumTextLength {
			.text
		} else if mode != .open, !code.allSatisfy(\.isWhitespace), InvitationCode.normalized(code) == nil {
			.code
		} else {
			nil
		}
	}

	private var isLoginValid: Bool {
		login.utf8.count <= Self.maximumLoginLength && login.unicodeScalars.allSatisfy { scalar in
			scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil || "._-".unicodeScalars.contains(scalar))
		}
	}

	/// The server refuses these, whether they exist or not.
	private var isLoginReserved: Bool {
		Self.reservedLogins.contains(login.lowercased())
	}

	var canRegister: Bool {
		!isRunning && mode != .off && !login.isEmpty && !password.isEmpty && !repeatedPassword.isEmpty && (!needsCode || !code.isEmpty) && problem == nil
	}

	/// Creates the account and logs in with it. Calls `finish` with the login, or with the error if the account exists without one.
	func start(as profile: Profile, certificates: CertificateStore, finish: @escaping @MainActor (Result<Login, any Error>) -> Void) {
		guard canRegister else { return }
		guard !isLoginReserved else { return failure = RegistrationFailure.refused(ServerError(code: .accountExists, text: "")).failureReason }

		// The mode can change until the server answers.
		let sentCode = mode != .open ? InvitationCode.normalized(code) : nil
		let sentText = needsApproval ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""

		isRunning = true
		failure = nil
		attempt = Task {
			defer { isRunning = false }

			do {
				let login = try await Login(to: address, with: credentials, as: profile, account: .new(code: sentCode, text: sentText.isEmpty ? nil : sentText),
					certificates: certificates)

				guard !Task.isCancelled else { return login.link.close() }

				finish(.success(login))
			} catch {
				guard !Task.isCancelled else { return }

				switch error {
				case RegistrationFailure.notLoggedIn, RegistrationFailure.waiting:
					finish(.failure(error))
				case RegistrationFailure.refused(let error) where error.code == .invalidInvitation && sentCode == nil:
					offeredMode = .invite
					failure = String(localized: "The server needs an invitation code now.")
				default:
					failure = error.reasonOrTitle
				}
			}
		}
	}

	var credentials: Credentials {
		Credentials(login: login, password: password)
	}

	/// Gives up an attempt. The server may already have created the account.
	func cancel() {
		attempt?.cancel()
	}
}
