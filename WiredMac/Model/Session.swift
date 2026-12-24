import Foundation
import Observation

struct Credentials: Equatable, Sendable {
	static let guest = "guest"

	var login: String
	var password: String
}

/// A login on a server.
@MainActor @Observable
final class Session: Identifiable {
	let address: ServerAddress
	let userID: UserID
	private(set) var serverInfo: ServerInfo

	private let link: Link

	var name: String {
		serverInfo.name.isEmpty ? address.displayName : serverInfo.name
	}

	/// Connects and logs in. If the task is cancelled, the connection is closed.
	static func logIn(to address: ServerAddress, with credentials: Credentials, as profile: Profile,
		certificates: CertificateStore) async throws -> Session {
		let link = try await Link.open(address, certificates: certificates)
		var serverInfo: ServerInfo?

		link.send(.hello)

		for try await message in link.messages {
			switch message {
			case .serverInfo(let info):
				if serverInfo == nil {
					sendLogin(with: credentials, as: profile, to: info, over: link)
				}

				serverInfo = info

			case .loggedIn(let userID):
				guard let serverInfo else { break }

				return Session(address: address, userID: userID, serverInfo: serverInfo, link: link)

			case .error(let error) where error.code == .loginFailed || error.code == .banned:
				throw error

			default:
				break
			}
		}

		throw CancellationError()
	}

	private static func sendLogin(with credentials: Credentials, as profile: Profile, to server: ServerInfo, over link: Link) {
		link.send(.nick(profile.nick))

		if server.protocolVersion >= 1.1 {
			link.send(.status(profile.status))
		}

		link.send(.client(version: clientVersion))
		link.send(.user(credentials.login))
		link.send(.pass(PasswordHash(password: credentials.password)))
	}

	private static var clientVersion: String {
		let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
		let system = ProcessInfo.processInfo.operatingSystemVersion

		return "Wired Mac/\(version) (macOS; \(system.majorVersion).\(system.minorVersion); arm64)"
	}

	private init(address: ServerAddress, userID: UserID, serverInfo: ServerInfo, link: Link) {
		self.address = address
		self.userID = userID
		self.serverInfo = serverInfo
		self.link = link
	}

	/// Follows what the server says. Returns after `disconnect()`, and throws if the connection ends in another way.
	func run() async throws {
		for try await message in link.messages {
			if case .serverInfo(let info) = message {
				serverInfo = info
			}
		}
	}

	func disconnect() {
		link.close()
	}
}
