import Foundation

/// A server to connect to again. Its password is in the keychain.
struct Bookmark: Identifiable, Hashable, Sendable {
	var id = UUID()
	var name: String
	var address: ServerAddress
	var login: String
	/// Whether to connect again when the connection is lost.
	var reconnectsAutomatically = false
	/// Whether to connect when the application starts.
	var connectsAtStart = false
	/// What the profile says otherwise, if these are not empty.
	var nick = ""
	var status = ""

	/// The login for the server. Guests need not type theirs.
	var loginOrGuest: String {
		Credentials.name(for: login)
	}

	/// The server and login that a password is for. It must not be sent to another server.
	var passwordOwner: String {
		"\(address.key) \(loginOrGuest)"
	}

	/// Whether the user can't tell them apart. What they do when the application starts or the connection is lost doesn't count.
	func looksLike(_ other: Self) -> Bool {
		(name, address, login, nick, status) == (other.name, other.address, other.login, other.nick, other.status)
	}
}

/// A tracker, which lists servers.
struct TrackerBookmark: Identifiable, Codable, Hashable, Sendable {
	var id = UUID()
	var name: String
	var address: ServerAddress
}

extension Bookmark: Codable {
	init(from decoder: any Decoder) throws {
		let values = try decoder.container(keyedBy: CodingKeys.self)

		id = try values.decode(UUID.self, forKey: .id)
		name = try values.decode(String.self, forKey: .name)
		address = try values.decode(ServerAddress.self, forKey: .address)
		login = try values.decode(String.self, forKey: .login)
		reconnectsAutomatically = try values.decodeIfPresent(Bool.self, forKey: .reconnectsAutomatically) ?? false
		connectsAtStart = try values.decodeIfPresent(Bool.self, forKey: .connectsAtStart) ?? false
		nick = try values.decodeIfPresent(String.self, forKey: .nick) ?? ""
		status = try values.decodeIfPresent(String.self, forKey: .status) ?? ""
	}
}
