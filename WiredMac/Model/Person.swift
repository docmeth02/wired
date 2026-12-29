import Foundation
import Observation

/// A user who is, or was, on the server.
@MainActor @Observable
final class Person: Identifiable {
	let id: UserID
	let login: String
	let address: String
	let host: String
	/// Whether the user has an account of their own. `nil` if the server doesn't tell.
	let isMember: Bool?
	/// Whether the client of the user uses more than Wired 1.1. `nil` if the server doesn't tell.
	let isExtended: Bool?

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
		isMember = user.isMember
		isExtended = user.isExtended
		nick = user.nick
		status = user.status
		isIdle = user.isIdle
		isAdmin = user.isAdmin
		icon = user.icon
	}

	/// The author of something that the server has stored. The user is not online, or can't be recognized.
	init(nick: String, login: String, isMember: Bool?) {
		id = 0
		self.login = login
		address = ""
		host = ""
		self.isMember = isMember
		isExtended = nil
		self.nick = nick
		status = ""
		isIdle = false
		isAdmin = false
	}

	func change(_ change: UserChange) {
		nick = change.nick
		status = change.status
		isIdle = change.isIdle
		isAdmin = change.isAdmin
	}

	func change(_ icon: Icon?) {
		self.icon = icon
	}

	/// Whether this seems to be the same user with another connection. Anybody can be a guest with the same nick, so
	/// guests need the same address, too, which some servers hide.
	func resembles(_ other: Person) -> Bool {
		(!address.isEmpty || isMember == true) && (nick, login, address) == (other.nick, other.login, other.address)
	}
}
