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
}

struct MissingPassword: LocalizedError {
	var bookmarkName: String

	var errorDescription: String? { String(localized: "Login Failed") }
	var failureReason: String? {
		String(localized: "The bookmark “\(bookmarkName)” has no password for this server and login.")
	}
}

/// A connection on which the server has accepted the login.
struct Login: Sendable {
	let link: Link
	let userID: UserID
	/// What the server knows about the user.
	let profile: Profile
	let serverInfo: ServerInfo
	/// What can be used beyond Wired 1.1, if the server knows more.
	let agreement: Agreement?
	/// What the server said right after it.
	let firstMessages: ArraySlice<ServerMessage>

	/// Connects and logs in. If the task is cancelled, the connection is closed.
	///
	/// The login ends with a ping. Its reply still comes, after the messages that follow the login.
	init(to address: ServerAddress, with credentials: Credentials, as profile: Profile,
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

		link.send(.hello)

		for try await messages in link.messages {
			for (index, message) in messages.enumerated() {
				switch message {
				case .serverInfo(let info):
					if serverInfo == nil {
						Self.send(credentials, profile, to: info, over: link)
					}

					serverInfo = info

				case .agreement(let answer):
					guard let answer else { throw LinkError.otherDraft }

					agreement = answer

				case .loggedIn(let userID):
					guard let serverInfo else { break }

					self.link = link
					self.userID = userID
					self.profile = profile
					self.serverInfo = serverInfo
					self.agreement = agreement
					firstMessages = messages[(index + 1)...]

					return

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
	}

	private static func send(_ credentials: Credentials, _ profile: Profile, to server: ServerInfo, over link: Link) {
		link.send(.nick(profile.nick))

		if server.protocolVersion >= 1.1 {
			if let image = profile.image {
				link.send(.icon(image))
			}

			link.send(.status(profile.status))
		}

		link.send(.client(version: clientVersion, offer: server.protocolVersion >= 1.1 ? Agreement.offer : nil))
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

		return "Wired Client/\(version) (macOS; \(system.majorVersion).\(system.minorVersion); \(architecture))"
	}
}
