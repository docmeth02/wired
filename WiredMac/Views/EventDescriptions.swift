import SwiftUI

extension ServerEvent.Group {
	var title: String {
		switch self {
		case .logins: String(localized: "Logins")
		case .moderation: String(localized: "Moderation")
		case .accounts: String(localized: "Accounts")
		case .boards: String(localized: "Boards")
		case .files: String(localized: "Files")
		case .settings: String(localized: "Settings")
		}
	}

	var image: String {
		switch self {
		case .logins: "key"
		case .moderation: "hand.raised"
		case .accounts: "person.2"
		case .boards: "text.bubble"
		case .files: "doc"
		case .settings: "gearshape"
		}
	}
}

extension ServerEvent.Kind {
	var group: ServerEvent.Group {
		switch self {
		case .loginFailed: .logins
		case .userKicked, .userBanned, .banLifted, .entryDeleted, .newsCleared: .moderation
		case .userCreated, .userChanged, .userDeleted, .userRegistered, .groupCreated, .groupChanged, .groupDeleted, .applicationApproved,
			.applicationRefused, .codeCreated, .codeDeleted: .accounts
		case .boardCreated, .boardChanged, .boardDeleted: .boards
		case .folderCreated, .fileChanged, .fileMoved, .fileDeleted, .fileUploaded: .files
		case .settingChanged: .settings
		}
	}
}

extension ServerEvent {
	/// What has happened, without any names, or the name of the kind if this version doesn't know it.
	var title: String {
		switch kind {
		case .loginFailed:
			if let count = number(.count), count > 1 {
				String(localized: "\(Int(clamping: count)) failed logins")
			} else {
				String(localized: "Failed login")
			}
		case .userKicked: String(localized: "User kicked")
		case .userBanned: String(localized: "User banned")
		case .banLifted: String(localized: "Ban lifted")
		case .entryDeleted: String(localized: "Entry deleted")
		case .newsCleared: String(localized: "News cleared")
		case .userCreated: String(localized: "Account created")
		case .userChanged: String(localized: "Account changed")
		case .userDeleted: String(localized: "Account deleted")
		case .userRegistered: String(localized: "Account registered")
		case .groupCreated: String(localized: "Group created")
		case .groupChanged: String(localized: "Group changed")
		case .groupDeleted: String(localized: "Group deleted")
		case .applicationApproved: String(localized: "Application approved")
		case .applicationRefused: String(localized: "Application refused")
		case .codeCreated: String(localized: "Invitation code created")
		case .codeDeleted: String(localized: "Invitation code deleted")
		case .boardCreated: String(localized: "Board created")
		case .boardChanged: String(localized: "Board changed")
		case .boardDeleted: String(localized: "Board deleted")
		case .folderCreated: String(localized: "Folder created")
		case .fileChanged: String(localized: "Comment or type of a file changed")
		case .fileMoved: String(localized: "File moved")
		case .fileDeleted: String(localized: "File deleted")
		case .fileUploaded: flag(.complete) == false ? String(localized: "File partly uploaded") : String(localized: "File uploaded")
		case .settingChanged: String(localized: "Setting changed")
		case nil: name
		}
	}

	/// The login of who did it. A setting can also be changed in the file of the server, by somebody whom it doesn't know.
	var actor: String? {
		self[.login] ?? (isFromFile ? "wired.conf" : nil)
	}

	var isFromFile: Bool {
		kind == .settingChanged && self[.login] == nil
	}

	/// The most important thing that it was done to.
	var concerns: String? {
		let fields: [Field] = switch kind?.group {
		case .logins, .moderation: [.user, .userNick, .ip]
		case .accounts: [.user, .group, .code]
		case .boards: [.name, .board]
		case .files: [.path]
		case .settings: [.setting]
		case nil: [.user, .group, .name, .path, .setting]
		}

		return fields.lazy.compactMap { field in self[field].map { _ in description(of: field) } }.first
	}

	/// All that is known about it.
	var details: [(field: Field, text: String)] {
		// A setting can have had no value.
		Field.allCases.filter { self[$0] != nil || [.old, .new].contains($0) && value($0) != nil }.map { ($0, description(of: $0)) }
	}

	/// Which setting of the server was changed, and what it was before, if it can be changed back.
	var replacedSetting: (key: ServerSetting.Key, value: String)? {
		guard let key = value(.setting).flatMap(ServerSetting.Key.init), key.format != nil, key != .banner,
			let old = value(.old), !isShortened(.old) else { return nil }

		return (key, old)
	}

	private func description(of field: Field) -> String {
		isShortened(field) ? completeDescription(of: field) + "…" : completeDescription(of: field)
	}

	private func completeDescription(of field: Field) -> String {
		let text = self[field] ?? ""

		return switch field {
		case .member: flag(field).map(Person.description) ?? text
		case .complete, .entries: flag(field).map { $0 ? String(localized: "right.yes") : String(localized: "right.no") } ?? text
		case .until, .last: date(field)?.fullDescription ?? text
		case .size: number(field)?.byteDescription ?? text
		case .reason: value(field)?.printableText ?? text
		case .changes: changes.map(Self.description(ofChange:)).joinedPhrases
		case .setting: value(field).flatMap(ServerSetting.Key.init)?.title ?? text
		case .old, .new: value(.setting).flatMap(ServerSetting.Key.init)?.description(of: value(field) ?? "") ?? text
		case .code, .board: "#\(text)"
		default: text
		}
	}

	private static func description(ofChange change: String) -> String {
		switch change {
		case "password": String(localized: "Password")
		case "group": String(localized: "Group")
		case "privileges": String(localized: "Privileges")
		case "rights": String(localized: "Rights")
		case "limits": String(localized: "Limits")
		case "folder": String(localized: "Folder")
		default: change
		}
	}
}

extension ServerEvent.Field {
	var title: LocalizedStringKey {
		switch self {
		case .login: "Login"
		case .nick: "Nick"
		case .member: "Account"
		case .user: "Concerned login"
		case .userNick: "Concerned nick"
		case .ip: "Address"
		case .group: "Group"
		case .changes: "Changed"
		case .code: "Invitation code"
		case .board: "Number of the board"
		case .name: "Board"
		case .path: "Path"
		case .to: "New path"
		case .size: "Size"
		case .complete: "Complete"
		case .setting: "Setting"
		case .old: "Old value"
		case .new: "New value"
		case .reason: "Reason"
		case .until: "Banned until"
		case .count: "Attempts"
		case .last: "Last attempt"
		case .entries: "Entries deleted as well"
		}
	}
}
