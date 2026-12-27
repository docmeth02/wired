import CryptoKit
import Foundation

struct Privileges: Equatable, Sendable {
	var getUserInfo = false
	var broadcast = false
	var postNews = false
	var clearNews = false
	var download = false
	var upload = false
	var uploadAnywhere = false
	var createFolders = false
	var alterFiles = false
	var deleteFiles = false
	var viewDropBoxes = false
	var createAccounts = false
	var editAccounts = false
	var deleteAccounts = false
	var elevatePrivileges = false
	var kickUsers = false
	var banUsers = false
	var cannotBeKicked = false
	/// Bytes per second; 0 means unlimited, as for the other limits.
	var downloadSpeedLimit: UInt32 = 0
	var uploadSpeedLimit: UInt32 = 0
	var downloadLimit: UInt32 = 0
	var uploadLimit: UInt32 = 0
	var setTopic = false
}

extension Privileges {
	private typealias Flag = WritableKeyPath<Privileges, Bool> & Sendable
	private typealias Limit = WritableKeyPath<Privileges, UInt32> & Sendable

	// The protocol sends the flags, the limits and then the topic privilege, which was added last.
	private static let flags: [any Flag] = [
		\.getUserInfo, \.broadcast, \.postNews, \.clearNews, \.download, \.upload, \.uploadAnywhere, \.createFolders,
		\.alterFiles, \.deleteFiles, \.viewDropBoxes, \.createAccounts, \.editAccounts, \.deleteAccounts,
		\.elevatePrivileges, \.kickUsers, \.banUsers, \.cannotBeKicked,
	]
	private static let limits: [any Limit] = [\.downloadSpeedLimit, \.uploadSpeedLimit, \.downloadLimit, \.uploadLimit]

	static let fieldCount = flags.count + limits.count + 1

	init(_ fields: Fields, from start: Int = 0) throws {
		var index = start

		for flag in Self.flags {
			self[keyPath: flag] = fields.flag(index)
			index += 1
		}

		for limit in Self.limits {
			// A limit that can't be read must not turn into "unlimited".
			self[keyPath: limit] = fields[index].isEmpty ? 0 : try fields.number(index)
			index += 1
		}

		setTopic = fields.flag(index)
	}

	/// Whether something is allowed here that the others don't allow. The limits don't count.
	func exceed(_ others: Privileges) -> Bool {
		Self.flags.contains { self[keyPath: $0] && !others[keyPath: $0] } || setTopic && !others.setTopic
	}

	/// Whether a limit is higher than that of the others, or missing. 0 is no limit.
	func exceedLimits(of others: Privileges) -> Bool {
		Self.limits.contains { limit in
			others[keyPath: limit] > 0 && !(1...others[keyPath: limit]).contains(self[keyPath: limit])
		}
	}

	var arguments: [String] {
		Self.flags.map { self[keyPath: $0] ? "1" : "0" } + Self.limits.map { String(self[keyPath: $0]) } + [setTopic ? "1" : "0"]
	}
}

/// Passwords are only sent hashed. The server stores a salted hash of that.
struct PasswordHash: Equatable, Sendable {
	let string: String

	init(password: String) {
		if password.isEmpty {
			string = ""
		} else {
			string = Insecure.SHA1.hash(data: Data(password.utf8)).map { String(format: "%02x", $0) }.joined()
		}
	}

	/// What the server sent for an account. Sending it back keeps the password.
	init(received string: String) {
		self.string = string
	}
}

struct UserAccount: Equatable, Sendable {
	var name: String
	var password: PasswordHash
	/// The group whose privileges the user has, or an empty string.
	var group: String
	/// The privileges of the user without a group.
	var privileges: Privileges
	/// The rights of the user without a group, if the server tells them.
	var rights: AccountRights?
	/// The login of the user whose invitation code was used to create the account.
	var inviter: String?
}

struct GroupAccount: Equatable, Sendable {
	var name: String
	var privileges: Privileges
	var rights: AccountRights?
}
