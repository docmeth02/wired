import Foundation

struct Credentials: Equatable, Sendable {
	static let guest = "guest"

	var login: String
	var password: String

	/// Whether the server takes the user for a guest. It does so with every account without a password.
	var isGuest: Bool {
		login == Self.guest || password.isEmpty
	}

	/// The login that somebody means who has typed this.
	static func name(for text: String) -> String {
		let login = text.trimmingCharacters(in: .whitespaces)

		return login.isEmpty ? guest : login
	}

	/// Tells what is missing, if the server has refused a login for which the bookmark has no password.
	func explain(_ error: any Error, for bookmark: Bookmark?) -> any Error {
		guard let bookmark, password.isEmpty, error.isRefusedLogin else { return error }

		return MissingPassword(bookmarkName: bookmark.label)
	}
}

extension Error {
	/// Whether the server doesn't know the login or its password.
	var isRefusedLogin: Bool {
		(self as? ServerError)?.code == .loginFailed
	}

	/// Whether somebody has to approve the account first.
	var isWaitingForApproval: Bool {
		(self as? ServerError)?.code == .waitingForApproval
	}
}

struct MissingPassword: LocalizedError {
	var bookmarkName: String

	var errorDescription: String? { String(localized: "Login Failed") }
	var failureReason: String? {
		String(localized: "The bookmark “\(bookmarkName)” has no password for this server and login.")
	}
}

/// A login that the server doesn't know, although the user has applied for it.
struct DeclinedApplication: LocalizedError {
	var errorDescription: String? { String(localized: "Login Failed") }
	var failureReason: String? {
		String(localized: "If the password is right, your application was declined, or nobody has decided in time. You can apply for an account again.")
	}
}

/// A connection on which the server has accepted the login.
struct Login: Sendable {
	let link: Link
	let userID: UserID
	/// When the last visit began, if the server knows it.
	let lastVisit: Date?
	/// What the server knows about the user.
	let profile: Profile
	let serverInfo: ServerInfo
	/// What can be used beyond Wired 1.1, if the server knows more.
	let agreement: Agreement?
	/// What the server said right after it.
	let firstMessages: ArraySlice<ServerMessage>

	/// How to get the account for a login.
	enum Account: Equatable {
		case existing
		/// It is created first, with an invitation code if the server needs one.
		/// With a text for those who approve accounts, if they have to.
		case new(code: String?, text: String? = nil)
	}

	/// Connects and logs in. If the task is cancelled, the connection is closed.
	///
	/// The login ends with a ping. Its reply still comes, after the messages that follow the login. For a new account, there
	/// is another ping before it, whose reply tells that the server doesn't know Wired 1.2 if nothing else has come.
	init(to address: ServerAddress, with credentials: Credentials, as profile: Profile, account: Account = .existing,
		certificates: CertificateStore, timeLimit: Duration = .seconds(30)) async throws {
		let link = try await Link.open(address, certificates: certificates)
		let timer = Task {
			try await Task.sleep(for: timeLimit)
			link.close()
		}

		defer {
			timer.cancel()
		}

		var serverInfo: ServerInfo?
		var agreement: Agreement?
		var lastError: ServerError?
		var registration = account == .existing ? RegistrationStep.none : .offered

		link.send(.hello)

		do {
			for try await messages in link.messages {
				for (index, message) in messages.enumerated() {
					switch message {
					case .serverInfo(let info):
						if serverInfo == nil {
							Self.send(profile, to: info, over: link)

							if registration == .none {
								Self.send(credentials, over: link)
							} else {
								link.send(.ping)
							}
						}

						serverInfo = info

					case .agreement(let answer):
						guard let answer else { throw LinkError.otherDraft }

						agreement = answer

					case .loggedIn(let userID, let lastVisit):
						guard let serverInfo else { break }

						self.link = link
						self.userID = userID
						self.lastVisit = lastVisit
						self.profile = profile
						self.serverInfo = serverInfo
						self.agreement = agreement
						firstMessages = messages[(index + 1)...]

						return

					case .pong where registration == .offered:
						guard case .new(let code, let text) = account, let agreement, agreement.capabilities.contains(.account) else {
							throw RegistrationFailure.refused(ServerError(code: .registrationClosed, text: ""))
						}

						registration = .requested
						link.send(.register(credentials.login, PasswordHash(password: credentials.password), code: code, text: text), tag: Self.registrationTag)

					case .commandEnded(Self.registrationTag, let error, _, _, _, let isWaiting, _) where registration == .requested:
						if let error { throw RegistrationFailure.refused(error) }
						if isWaiting { throw RegistrationFailure.waiting }

						registration = .done
						Self.send(credentials, over: link)

					case .error(let error):
						// Without the server's greeting or with a rejected password there is no login. Another error may only
						// be about the picture or the status.
						guard serverInfo != nil, error.code != .loginFailed, error.code != .banned else { throw error }

						lastError = error

					case .pong:
						throw lastError ?? LinkError.loginNotAnswered

					default:
						break
					}
				}
			}

			try Task.checkCancellation()

			throw LinkError.loginNotAnswered
		} catch {
			throw registration.explain(error)
		}
	}

	/// How far the server is with a new account.
	private enum RegistrationStep {
		case none, offered, requested, done

		/// Says what has become of the account, if the server may have created it.
		func explain(_ error: any Error) -> any Error {
			switch self {
			case .none, .offered: error
			case .requested: error is RegistrationFailure || error is CancellationError ? error : RegistrationFailure.unclear
			case .done: RegistrationFailure.notLoggedIn(reason: error.reasonOrTitle)
			}
		}
	}

	private static let registrationTag: Tag = 1

	/// Tells who the user is and what the client can do.
	private static func send(_ profile: Profile, to server: ServerInfo, over link: Link) {
		link.send(.nick(profile.nick))

		if server.protocolVersion >= 1.1 {
			if let image = profile.image {
				link.send(.icon(image))
			}

			link.send(.status(profile.status))
		}

		link.send(.client(version: clientVersion, offer: server.offer))
	}

	private static func send(_ credentials: Credentials, over link: Link) {
		link.send(.user(credentials.login))
		link.send(.pass(PasswordHash(password: credentials.password)))
		link.send(.ping)
	}

	/// How this application introduces itself.
	static var clientVersion: String {
		let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
		let system = ProcessInfo.processInfo.operatingSystemVersion

		#if arch(arm64)
		let architecture = "arm64"
		#else
		let architecture = "x86_64"
		#endif

		#if os(Windows)
		let name = "Windows"
		#elseif os(Linux)
		let name = "Linux"
		#else
		let name = "macOS"
		#endif

		return "Wired Classic/\(version) (\(name); \(system.majorVersion).\(system.minorVersion); \(architecture))"
	}
}

extension ServerInfo {
	/// What the client can do beyond Wired 1.1, unless the server is older than that.
	var offer: String? {
		protocolVersion >= 1.1 ? Agreement.offer : nil
	}
}
