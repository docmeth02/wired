/// Something that a user may do beyond the privileges of Wired 1.1, by its name in the protocol.
enum Right: String, CaseIterable, Sendable {
	/// Creating invitation codes, and seeing the own ones.
	case invite
	/// Seeing and deleting the codes of everybody.
	case approveAccounts = "approve-accounts"
	/// Changing the own password. Only members can.
	case changePassword = "change-password"
	case pageSysop = "page-sysop"
	/// Getting pages, reading and deleting the stored ones.
	case answerPages = "answer-pages"
	/// Reading all of the stored public chat.
	case readHistory = "read-history"
	/// Reading the latest entries of it.
	case readLatest = "read-latest"
	/// Sending text with formatting.
	case styleText = "style-text"
	case sendPictures = "send-pictures"
	/// Seeing and changing the settings of the server. Only members can.
	case changeSettings = "change-settings"
	/// Seeing the event log. Only members can.
	case readEvents = "read-events"
	/// Changing the own profile. Only members have one.
	case editProfile = "edit-profile"
	/// Seeing who has logged in lately.
	case readConnects = "read-connects"
	/// Being in no list of who has logged in lately. This is no power, but says how the server treats the account.
	case hideActivity = "hide-activity"
	/// Adding emoji to entries. Only members can.
	case react
	/// Deleting the entries of others.
	case moderate
	case readBoards = "read-boards"
	case startTopics = "start-topics"
	case writeReplies = "write-replies"
	/// Creating, changing and deleting boards.
	case manageBoards = "manage-boards"

	/// Whether a server with this agreement knows the right.
	func isKnown(to agreement: Agreement) -> Bool {
		switch self {
		case .react: agreement.has(.change, version: 2)
		case .editProfile, .readConnects, .hideActivity: agreement.has(.profile)
		case .sendPictures: agreement.has(.pictures)
		case .changeSettings: agreement.has(.settings)
		case .readEvents: agreement.has(.events)
		default: true
		}
	}

	/// Whether an account has this as long as it was not set, with these privileges.
	func isDerived(from privileges: Privileges, isMember: Bool) -> Bool {
		switch self {
		case .invite, .approveAccounts: privileges.createAccounts
		case .answerPages: privileges.kickUsers || privileges.banUsers
		case .manageBoards: privileges.editAccounts
		case .moderate: privileges.clearNews
		case .changePassword, .pageSysop, .readLatest, .styleText, .editProfile, .react, .readBoards: true
		case .readHistory, .readConnects, .startTopics, .writeReplies, .sendPictures: isMember
		case .changeSettings, .readEvents: isMember && privileges.editAccounts && privileges.elevatePrivileges
		case .hideActivity: false
		}
	}
}

extension Set<Right> {
	/// Reads the rights that result from the settings of an account. Returns `nil` if the server doesn't tell them.
	init?(_ attributes: Attributes) {
		guard let names = attributes["effective"] else { return nil }

		self.init(names.split(separator: " ").compactMap { Right(rawValue: String($0)) })
	}
}

/// What was set for the rights of an account. The server derives the others from the privileges.
struct AccountRights: Equatable, Sendable {
	var settings: [Right: Bool]
	/// What results from the settings and the privileges. In a group, this counts for members, and guests can have less.
	var effective: Set<Right>
}

extension AccountRights {
	/// Returns `nil` if the server doesn't tell them.
	init?(_ attributes: Attributes) {
		guard let settings = attributes["rights"], let effective = Set<Right>(attributes) else { return nil }

		let values = Attributes(settings.split(separator: " ").map(String.init))

		self.init(settings: Right.allCases.reduce(into: [:]) { $0[$1] = values.flag($1.rawValue) }, effective: effective)
	}
}

/// What an account says about a right.
enum RightSetting: Hashable, CaseIterable, Sendable {
	/// It follows the privileges.
	case derived
	case given
	case denied

	init(_ setting: Bool?) {
		self = setting.map { $0 ? .given : .denied } ?? .derived
	}

	var isGiven: Bool? {
		switch self {
		case .derived: nil
		case .given: true
		case .denied: false
		}
	}
}

/// The settings that a command changes. The server keeps all others.
typealias RightChanges = [Right: RightSetting]

extension RightChanges {
	/// The attribute of a command, or `nil` if there is nothing to change. A server that doesn't know the rights must never get one.
	var attribute: String? {
		isEmpty ? nil : "rights=" + Right.allCases.compactMap { right in
			self[right].map { "\(right.rawValue)=\($0.isGiven.map { $0 ? "1" : "0" } ?? "")" }
		}.joined(separator: " ")
	}
}
