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
	/// Missing if the server doesn't tell them.
	var rights: AccountRights?
	/// Whose invitation code was used to create the account.
	var inviter: String?

	init(_ id: AccountID) {
		self.id = id
	}

	init(_ user: UserAccount) {
		id = AccountID(kind: .user, name: user.name)
		password = user.password
		group = user.group
		privileges = user.privileges
		rights = user.rights
		inviter = user.inviter
	}

	init(_ group: GroupAccount) {
		id = AccountID(kind: .group, name: group.name)
		privileges = group.privileges
		rights = group.rights
	}

	/// Whether the user of the account is a member, and no guest. For a group, only members count.
	var isMember: Bool {
		id.kind == .group || !password.string.isEmpty && id.name != Credentials.guest
	}

	var user: UserAccount {
		UserAccount(name: id.name, password: password, group: group, privileges: privileges)
	}

	var asGroup: GroupAccount {
		GroupAccount(name: id.name, privileges: privileges)
	}
}

/// What a user can give to others.
struct Power: Equatable, Sendable {
	var privileges: Privileges
	/// `nil` if the server doesn't know any.
	var rights: Set<Right>?
	/// All that the server knows.
	var knownRights = Right.allCases

	/// Nobody gains something by being hidden, so whoever can edit accounts can also give this without having it.
	func canGive(_ right: Right) -> Bool {
		right == .hideActivity || privileges.elevatePrivileges || rights?.contains(right) == true
	}
}

/// What the user has changed in an account and not saved.
@MainActor @Observable
final class AccountEditor {
	enum PasswordChange: Equatable {
		case unchanged, removed
		case new(String)
	}

	/// Why the server would refuse the account. It compares all that the account has afterwards, and not only what was changed.
	enum Obstacle: Equatable {
		/// The account has more than the user who edits it.
		case privileges
		case rights([Right])
		case limits
		/// Its group has more.
		case group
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
				groupRights = nil
				isGroupUnavailable = false
			}
		}
	}

	/// The privileges of the group, when they have come.
	var groupPrivileges: Privileges?
	private(set) var groupRights: AccountRights?
	/// Whether the privileges of the group could not be loaded.
	var isGroupUnavailable = false
	/// The privileges of the account itself. They count when it has no group.
	private(set) var ownPrivileges: Privileges
	/// What is changed in the rights of the account itself. They count when it has no group.
	private(set) var rightChanges: RightChanges = [:]
	/// The boards with their access, or `nil` as long as the user can't see it.
	private(set) var boards: [Board]?
	/// What is changed for the account on single boards.
	private(set) var boardChanges: [EntryID: Board.Access] = [:]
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
	init(createdWith power: Power) {
		let privileges = power.privileges
		var account = Account(AccountID(kind: .user, name: ""))

		account.rights = power.rights.map { _ in AccountRights(settings: [:], effective: []) }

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

	/// The password that the account gets, if it changes.
	var newPassword: String? {
		switch passwordChange {
		case .unchanged: nil
		case .removed: ""
		case .new(let password): password
		}
	}

	/// The account with the changes, or `nil` if a limit is no number.
	var result: Account? {
		guard let download = SpeedLimit.bytes(downloadLimit, original: initial.privileges.downloadSpeedLimit),
			let upload = SpeedLimit.bytes(uploadLimit, original: initial.privileges.uploadSpeedLimit) else { return nil }

		var account = Account(id)

		account.rights = initial.rights
		account.inviter = initial.inviter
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
		changesAccount || !boardChanges.isEmpty
	}

	/// Whether something was changed besides the access to boards.
	var changesAccount: Bool {
		result != initial || !rightChanges.isEmpty
	}

	/// Takes what counts for the account while it has this group.
	func setGroup(_ group: Account) {
		groupPrivileges = group.privileges
		groupRights = group.rights
	}

	/// Whether nobody else has changed what the user would overwrite. Rights are only sent if the user has changed them.
	func isOriginal(_ account: Account) -> Bool {
		guard var original else { return true }

		original.rights = account.rights

		return original == account && rightChanges.keys.allSatisfy { account.rights?.settings[$0] == self.original?.rights?.settings[$0] }
	}

	/// Whether the server has all of the changes. It only tells whether there is a password, not which one.
	func isSaved(as account: Account) -> Bool {
		guard let result, result.id == account.id, result.group == account.group, result.privileges == account.privileges,
			rightChanges.allSatisfy({ RightSetting(account.rights?.settings[$0]) == $1 }) else { return false }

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
	// MARK: - Rights

	/// Whether the server knows rights.
	var hasRights: Bool {
		initial.rights != nil
	}

	/// What the account itself says about a right.
	func setting(of right: Right) -> RightSetting {
		rightChanges[right] ?? originalSetting(of: right)
	}

	private func originalSetting(of right: Right) -> RightSetting {
		RightSetting(initial.rights?.settings[right])
	}

	func set(_ right: Right, to setting: RightSetting) {
		rightChanges[right] = setting == originalSetting(of: right) ? nil : setting
	}

	private func hadRight(_ right: Right) -> Bool {
		initial.rights?.effective.contains(right) == true
	}

	/// Whether the user of the account will be a member.
	private var isMember: Bool {
		(result ?? initial).isMember
	}

	/// What the privileges say about a right that is not set.
	private func derives(_ right: Right) -> Bool {
		let isDerived = right.isDerived(from: ownPrivileges, isMember: isMember)
		let isUnchanged = !isNew && originalSetting(of: right) == .derived && isDerived == right.isDerived(from: initial.privileges, isMember: initial.isMember)

		// The server knows best as long as nothing has changed.
		return isUnchanged ? hadRight(right) : isDerived
	}

	/// Whether the account itself will have a right.
	func gives(_ right: Right, with power: Power) -> Bool {
		setting(of: right).isGiven ?? derivedValue(of: right, with: power)
	}

	/// Whether the account itself has a right if it is not set. If the user can't give one that would be new, the server
	/// doesn't give it either.
	func derivedValue(of right: Right, with power: Power) -> Bool {
		derives(right) && (power.canGive(right) || hadRight(right))
	}

	/// Whether the user of the account will have a right, or `nil` until the group is known.
	func results(in right: Right, with power: Power) -> Bool? {
		hasGroup ? groupRights.map { groupGives(right, $0, toMember: isMember) } : gives(right, with: power)
	}

	private func groupGives(_ right: Right, _ rights: AccountRights, toMember isMember: Bool) -> Bool {
		// What the server says about a group is true for members.
		let needsMember = rights.settings[right] == nil && groupPrivileges.map {
			right.isDerived(from: $0, isMember: true) && !right.isDerived(from: $0, isMember: false)
		} == true

		return rights.effective.contains(right) && (!needsMember || isMember)
	}

	/// Whether the server would take this setting of a right from the user.
	func canChoose(_ setting: RightSetting, for right: Right, with power: Power) -> Bool {
		switch setting {
		case .denied: true
		case .given: power.canGive(right)
		case .derived: power.canGive(right) || !derives(right) || !hadRight(right)
		}
	}

	// MARK: - Boards

	/// Takes the boards as they are now, and forgets changes that are already there or whose board is gone.
	func setBoards(_ boards: [Board]) {
		self.boards = boards
		boardChanges = boardChanges.filter { id, access in boards.first { $0.id == id }.map { originalAccess(to: $0) != access } == true }
	}

	/// What a board says about the account.
	func access(to board: Board) -> Board.Access {
		boardChanges[board.id] ?? originalAccess(to: board)
	}

	private func originalAccess(to board: Board) -> Board.Access {
		original.flatMap { board.access?[$0.id] } ?? Board.Access()
	}

	func set(_ access: Board.Access, on board: Board) {
		boardChanges[board.id] = access == originalAccess(to: board) ? nil : access
	}

	/// What the user of the account can do on a board with the changes, or `nil` until the group is known.
	func permissions(on board: Board, with power: Power) -> BoardPermissions? {
		var values = board.access ?? [:]

		values[id] = access(to: board)

		return permissions(access: values, isClosed: board.isClosed, isNews: board.isNews, with: power)
	}

	func permissions(access: [AccountID: Board.Access], isClosed: Bool, isNews: Bool, with power: Power) -> BoardPermissions? {
		guard let privileges, !hasGroup || groupRights != nil else { return nil }

		return BoardPermissions(access: access, isClosed: isClosed, isNews: isNews, accounts: [id] + (hasGroup ? [AccountID(kind: .group, name: group)] : []),
			has: { results(in: $0, with: power) == true }, postsNews: privileges.postNews)
	}

	// MARK: - Obstacles

	/// Whether a member had a right that is not set, and still has it.
	private func keeps(_ right: Right) -> Bool {
		setting(of: right) == .derived && originalSetting(of: right) == .derived
			&& right.isDerived(from: initial.privileges, isMember: true) && right.isDerived(from: ownPrivileges, isMember: true)
	}

	/// Why the server would refuse the account from this user, if it knows rights. A member who is online stays one without
	/// a password.
	func obstacle(with power: Power, hasMemberOnline: Bool = false) -> Obstacle? {
		guard hasRights, !power.privileges.elevatePrivileges else { return nil }

		let countsAsMember = isMember || hasMemberOnline
		let rights = power.knownRights.filter { right in
			!power.canGive(right) && (gives(right, with: power) || hasMemberOnline && keeps(right))
		}

		return if ownPrivileges.exceed(power.privileges) {
			.privileges
		} else if !rights.isEmpty {
			.rights(rights)
		} else if !hasGroup, (result?.privileges ?? ownPrivileges).exceedLimits(of: power.privileges) {
			.limits
		} else if hasGroup, let groupPrivileges, let groupRights,
			groupPrivileges.exceed(power.privileges) || groupPrivileges.exceedLimits(of: power.privileges)
			|| power.knownRights.contains(where: { groupGives($0, groupRights, toMember: countsAsMember) && !power.canGive($0) }) {
			.group
		} else {
			nil
		}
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
