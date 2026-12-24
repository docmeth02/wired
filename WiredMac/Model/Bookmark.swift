import Foundation

/// A server to connect to again. Its password is in the keychain.
struct Bookmark: Identifiable, Codable, Equatable, Sendable {
	var id = UUID()
	var name: String
	var address: ServerAddress
	var login: String
}
