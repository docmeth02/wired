import Foundation

/// A server to connect to again. Its password is in the keychain.
struct Bookmark: Identifiable, Equatable, Sendable {
	var id = UUID()
	var name: String
	var address: ServerAddress
	var login: String
	/// Whether to connect again when the connection is lost.
	var reconnectsAutomatically = false
}

/// A tracker, which lists servers.
struct TrackerBookmark: Identifiable, Codable, Equatable, Sendable {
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
	}
}
