import Foundation
import Observation

struct AccountID: Hashable, Sendable {
	enum Kind: Int {
		case user, group
	}

	var kind: Kind
	var name: String
}

/// The account of a user or group, as far as it can be edited.
struct Account: Equatable, Sendable {
	var id: AccountID
	var password = PasswordHash(password: "")
	var group = ""
	var privileges = Privileges()

	init(_ id: AccountID) {
		self.id = id
	}

	init(_ user: UserAccount) {
		id = AccountID(kind: .user, name: user.name)
		password = user.password
		group = user.group
		privileges = user.privileges
	}

	init(_ group: GroupAccount) {
		id = AccountID(kind: .group, name: group.name)
		privileges = group.privileges
	}

	var user: UserAccount {
		UserAccount(name: id.name, password: password, group: group, privileges: privileges)
	}

	var asGroup: GroupAccount {
		GroupAccount(name: id.name, privileges: privileges)
	}
}

/// What the user has changed in an account and not saved.
@MainActor @Observable
final class AccountEditor {
	enum PasswordChange: Equatable {
		case unchanged, removed
		case new(String)
	}

	/// The account as it was loaded, or `nil` for a new one.
	let original: Account?

	var id: AccountID
	var passwordChange = PasswordChange.unchanged
	/// The group of a user, or an empty string.
	var group: String {
		didSet {
			if group != oldValue {
				groupPrivileges = nil
				isGroupUnavailable = false
			}
		}
	}

	/// The privileges of the group, when they have come.
	var groupPrivileges: Privileges?
	/// Whether the privileges of the group could not be loaded.
	var isGroupUnavailable = false
	/// The privileges of the account itself. They count when it has no group.
	private(set) var ownPrivileges: Privileges
	/// Speed limits in KB per second, as they are typed.
	var downloadLimit: String
	var uploadLimit: String

	private let initial: Account

	init(_ account: Account) {
		original = account
		initial = account
		id = account.id
		group = account.group
		ownPrivileges = account.privileges
		downloadLimit = SpeedLimit.text(account.privileges.downloadSpeedLimit)
		uploadLimit = SpeedLimit.text(account.privileges.uploadSpeedLimit)
	}

	/// Begins a new account. The server refuses one with higher limits than those of the user who creates it.
	init(createdWith privileges: Privileges) {
		var account = Account(AccountID(kind: .user, name: ""))

		if !privileges.elevatePrivileges {
			account.privileges.downloadSpeedLimit = privileges.downloadSpeedLimit
			account.privileges.uploadSpeedLimit = privileges.uploadSpeedLimit
			account.privileges.downloadLimit = privileges.downloadLimit
			account.privileges.uploadLimit = privileges.uploadLimit
		}

		original = nil
		initial = account
		id = account.id
		group = ""
		ownPrivileges = account.privileges
		downloadLimit = SpeedLimit.text(account.privileges.downloadSpeedLimit)
		uploadLimit = SpeedLimit.text(account.privileges.uploadSpeedLimit)
	}

	var isNew: Bool {
		original == nil
	}

	/// Whether the privileges are those of a group.
	var hasGroup: Bool {
		id.kind == .user && !group.isEmpty
	}

	var hadPassword: Bool {
		!initial.password.string.isEmpty
	}

	/// The privileges that count, or `nil` until those of the group have come.
	var privileges: Privileges? {
		hasGroup ? groupPrivileges : ownPrivileges
	}

	/// The account with the changes, or `nil` if a limit is no number.
	var result: Account? {
		guard let download = SpeedLimit.bytes(downloadLimit, original: initial.privileges.downloadSpeedLimit),
			let upload = SpeedLimit.bytes(uploadLimit, original: initial.privileges.uploadSpeedLimit) else { return nil }

		var account = Account(id)

		account.privileges = ownPrivileges
		account.privileges.downloadSpeedLimit = download
		account.privileges.uploadSpeedLimit = upload

		if id.kind == .user {
			account.group = group
			account.password = switch passwordChange {
			case .unchanged: initial.password
			case .removed: PasswordHash(password: "")
			case .new(let password): PasswordHash(password: password)
			}
		}

		return account
	}

	var hasChanges: Bool {
		result != initial
	}

	/// Whether the server has all of the changes. It only tells whether there is a password, not which one.
	func isSaved(as account: Account) -> Bool {
		guard let result, result.id == account.id, result.group == account.group, result.privileges == account.privileges else { return false }

		return switch passwordChange {
		case .unchanged: account.password == initial.password
		case .removed: account.password.string.isEmpty
		case .new: !hadPassword && !account.password.string.isEmpty
		}
	}

	var isValid: Bool {
		!id.name.isEmpty && !id.name.hasPrefix("#") && !id.name.contains { $0 == ":" || $0.isNewline } && result != nil
	}

	/// Whether a user with these privileges may change one of the account.
	func canChange(_ privilege: KeyPath<Privileges, Bool>, with own: Privileges) -> Bool {
		!hasGroup && (own.elevatePrivileges || own[keyPath: privilege])
	}

	func canChangeLimits(with own: Privileges) -> Bool {
		!hasGroup && own.elevatePrivileges
	}

	func set(_ privilege: WritableKeyPath<Privileges, Bool>, to value: Bool) {
		ownPrivileges[keyPath: privilege] = value
	}
}

/// Limits are bytes per second, but they are shown and typed in KB. 0 means that there is none.
enum SpeedLimit {
	static func text(_ bytes: UInt32) -> String {
		bytes == 0 ? "" : String(max(bytes / 1024, 1))
	}

	/// Keeps a limit that was not edited as it is, also if it is not a multiple of 1 KB.
	static func bytes(_ text: String, original: UInt32) -> UInt32? {
		let text = text.trimmingCharacters(in: .whitespaces)

		guard text != Self.text(original) else { return original }
		guard !text.isEmpty else { return 0 }
		guard let value = UInt32(text) else { return nil }

		let (bytes, isTooLarge) = value.multipliedReportingOverflow(by: 1024)

		return isTooLarge ? nil : bytes
	}
}
