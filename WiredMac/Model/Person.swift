import Foundation
import Observation

/// A user who is, or was, on the server.
@MainActor @Observable
final class Person: Identifiable {
	let id: UserID
	let login: String
	let address: String
	let host: String

	private(set) var nick: String
	private(set) var status: String
	private(set) var isIdle: Bool
	private(set) var isAdmin: Bool
	private(set) var icon: Icon?

	init(_ user: User) {
		id = user.id
		login = user.login
		address = user.address
		host = user.host
		nick = user.nick
		status = user.status
		isIdle = user.isIdle
		isAdmin = user.isAdmin
		icon = user.image.flatMap(Icon.init)
	}

	func change(_ change: UserChange) {
		nick = change.nick
		status = change.status
		isIdle = change.isIdle
		isAdmin = change.isAdmin
	}

	func changeImage(_ image: Data?) {
		icon = image.flatMap(Icon.init)
	}

	/// Whether this seems to be the same user with another connection.
	func resembles(_ other: Person) -> Bool {
		(nick, login, address) == (other.nick, other.login, other.address)
	}
}
