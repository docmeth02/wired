import Foundation
import Observation
import WiredServerModel

/// A permission of an account, as the model reads and writes it.
struct Privilege: Identifiable, Sendable {
	enum ID: CaseIterable, Sendable {
		case getUserInfo, broadcast, setTopic, postNews, clearNews
		case download, upload, uploadAnywhere, viewDropBoxes, createFolders, moveFiles, deleteFiles
		case createAccounts, editAccounts, deleteAccounts, elevatePrivileges, kickUsers, banUsers, cannotBeKicked
	}

	let id: ID
	let title: LocalizedStringResource
	let get: @Sendable (WCAccount) -> Bool
	let set: @Sendable (WCAccount, Bool) -> Void

	static let basic = [
		Privilege(id: .getUserInfo, title: "Get User Info", get: { $0.getUserInfo() }, set: { $0.setGetUserInfo($1) }),
		Privilege(id: .broadcast, title: "Broadcast", get: { $0.broadcast() }, set: { $0.setBroadcast($1) }),
		Privilege(id: .setTopic, title: "Set Topic", get: { $0.setTopic() }, set: { $0.setSetTopic($1) }),
		Privilege(id: .postNews, title: "Post News", get: { $0.postNews() }, set: { $0.setPostNews($1) }),
		Privilege(id: .clearNews, title: "Clear News", get: { $0.clearNews() }, set: { $0.setClearNews($1) }),
	]

	static let files = [
		Privilege(id: .download, title: "privilege.download", get: { $0.download() }, set: { $0.setDownload($1) }),
		Privilege(id: .upload, title: "privilege.upload", get: { $0.upload() }, set: { $0.setUpload($1) }),
		Privilege(id: .uploadAnywhere, title: "Upload Anywhere", get: { $0.uploadAnywhere() }, set: { $0.setUploadAnywhere($1) }),
		Privilege(id: .viewDropBoxes, title: "View Drop Boxes", get: { $0.viewDropBoxes() }, set: { $0.setViewDropBoxes($1) }),
		Privilege(id: .createFolders, title: "Create Folders", get: { $0.createFolders() }, set: { $0.setCreateFolders($1) }),
		Privilege(id: .moveFiles, title: "Move & Change", get: { $0.moveFiles() }, set: { $0.setMoveFiles($1) }),
		Privilege(id: .deleteFiles, title: "privilege.delete", get: { $0.deleteFiles() }, set: { $0.setDeleteFiles($1) }),
	]

	static let users = [
		Privilege(id: .createAccounts, title: "Create Accounts", get: { $0.createAccounts() }, set: { $0.setCreateAccounts($1) }),
		Privilege(id: .editAccounts, title: "Edit Accounts", get: { $0.editAccounts() }, set: { $0.setEditAccounts($1) }),
		Privilege(id: .deleteAccounts, title: "Delete Accounts", get: { $0.deleteAccounts() }, set: { $0.setDeleteAccounts($1) }),
		Privilege(id: .elevatePrivileges, title: "Elevate Privileges", get: { $0.elevatePrivileges() }, set: { $0.setElevatePrivileges($1) }),
		Privilege(id: .kickUsers, title: "Kick Users", get: { $0.kickUsers() }, set: { $0.setKickUsers($1) }),
		Privilege(id: .banUsers, title: "Ban Users", get: { $0.banUsers() }, set: { $0.setBanUsers($1) }),
		Privilege(id: .cannotBeKicked, title: "Cannot Be Kicked", get: { $0.cannotBeKicked() }, set: { $0.setCannotBeKicked($1) }),
	]

	static let all = basic + files + users
}

/// Something that a user may do beyond the privileges, by its name in the file.
struct Right: Identifiable, Sendable {
	let id: String
	let title: LocalizedStringResource
	/// What the title can't say.
	var note: LocalizedStringResource?

	static let chat = [
		Right(id: "read-history", title: "Read the Whole Stored Chat"),
		Right(id: "read-latest", title: "Read the Latest Stored Chat"),
		Right(id: "style-text", title: "Use Formatted Text"),
		Right(id: "react", title: "Add Reactions"),
		Right(id: "send-pictures", title: "Send Pictures"),
		Right(id: "moderate", title: "Delete Entries of Others"),
	]

	static let boards = [
		Right(id: "read-boards", title: "Read Boards"),
		Right(id: "start-topics", title: "Start Topics"),
		Right(id: "write-replies", title: "Write Replies"),
		Right(id: "manage-boards", title: "Manage Boards"),
	]

	static let accounts = [
		Right(id: "change-password", title: "Change Own Password"),
		Right(id: "invite", title: "Create Invitation Codes"),
		Right(id: "approve-accounts", title: "Approve Accounts and See All Codes"),
		Right(id: "edit-profile", title: "Edit Own Profile"),
		Right(id: "read-connects", title: "See Who Has Logged In"),
		Right(id: "hide-activity", title: "Hidden from Activities",
			note: "Not listed in Last Connects, and the profile doesn't say when the account was here last."),
		Right(id: "page-sysop", title: "Page the Sysop"),
		Right(id: "answer-pages", title: "Receive Pages"),
		Right(id: "change-settings", title: "Change Server Settings"),
		Right(id: "read-events", title: "Read the Event Log"),
	]

	static let all = chat + boards + accounts
}

/// The accounts in the users and groups files, and the one that is being edited.
@MainActor @Observable
final class AccountsModel {
	struct Row: Identifiable, Equatable {
		let id: ObjectIdentifier
		var name: String
		var isGroup: Bool
	}

	/// What the fields show of the selected account.
	struct Draft {
		var isGroup = false
		var name = ""
		/// A placeholder stands for a password, of which only the hash is known.
		var password = ""
		/// Empty without a group, which the file may name although there is none.
		var group = ""
		/// Those of the group, if there is one.
		var privileges: Set<Privilege.ID> = []
		/// What is set, also of the group. The others follow from the privileges.
		var rights: [Right.ID: WCRightSetting] = [:]
		var downloadSpeed = ""
		var uploadSpeed = ""
	}

	/// The group for new accounts on a new server.
	static let membersGroup = "Members"

	/// Cannot be typed.
	static let hiddenPassword = String(repeating: "\u{F8F0}", count: 8)

	private(set) var rows: [Row] = []
	private(set) var groupNames: [String] = []
	var draft = Draft()
	/// Whether the account is new, so that its name is to be typed.
	var startsNaming = false
	private var shown: WCAccount?

	@ObservationIgnored weak var model: ServerModel!
	@ObservationIgnored private var users: WCAccounts?
	@ObservationIgnored private var groups: WCAccounts?
	@ObservationIgnored private var accounts: [WCAccount] = []
	/// Whether a group is new, got another name or is gone, which users and the configuration refer to, or an account moves to
	/// the other file. This is saved as a whole or not at all, or members would lose their group.
	@ObservationIgnored private(set) var changesOtherFiles = false

	var selection: ObjectIdentifier? {
		shown.map(ObjectIdentifier.init)
	}

	func load() {
		read()

		if shown == nil, let first = accounts.first {
			select(first)
		}
	}

	func select(_ id: ObjectIdentifier?) {
		let account = accounts.first { ObjectIdentifier($0) == id }

		guard account !== shown else { return }

		applyShownAccount()
		show(account)
	}

	private func select(_ account: WCAccount?) {
		show(account.flatMap { account in accounts.contains { $0 === account } ? account : nil })
	}

	private func show(_ account: WCAccount?) {
		shown = account
		groupNames = list(groups).map { $0.name() }

		guard var account else {
			draft = Draft()

			return
		}

		var new = Draft(isGroup: account.type() == WCAccountGroup, name: account.name(),
			password: (account.password() ?? "").isEmpty ? "" : Self.hiddenPassword)

		new.group = account.group() ?? ""

		// The server ignores a group that does not exist.
		account = groups?.account(withName: new.group) ?? account

		new.privileges = Set(Privilege.all.filter { $0.get(account) }.map(\.id))
		new.rights = Dictionary(uniqueKeysWithValues: Right.all.map { ($0.id, account.setting(ofRight: $0.id)) })
		new.downloadSpeed = Self.speed(account.downloadSpeed())
		new.uploadSpeed = Self.speed(account.uploadSpeed())
		draft = new
	}

	private func list(_ accounts: WCAccounts?) -> [WCAccount] {
		accounts?.accounts() as? [WCAccount] ?? []
	}

	private static func speed(_ speed: Int32) -> String {
		speed > 0 ? String(max(speed / 1024, 1)) : ""
	}

	private static func bytes(_ kilobytes: String) -> Int32 {
		min(max((kilobytes as NSString).intValue, 0), .max / 1024) * 1024
	}

	private func applyShownAccount() {
		guard let account = shown else { return }

		applyName()
		applyPassword()

		// The fields show the privileges of the group.
		guard (account.group() ?? "").isEmpty else { return }

		applyPrivileges(to: account)

		for right in Right.all {
			account.setSetting(setting(of: right), ofRight: right.id)
		}

		// The fields show rounded values.
		if draft.downloadSpeed != Self.speed(account.downloadSpeed()) {
			account.setDownloadSpeed(Self.bytes(draft.downloadSpeed))
		}

		if draft.uploadSpeed != Self.speed(account.uploadSpeed()) {
			account.setUploadSpeed(Self.bytes(draft.uploadSpeed))
		}
	}

	private func applyPrivileges(to account: WCAccount) {
		for privilege in Privilege.all {
			privilege.set(account, draft.privileges.contains(privilege.id))
		}
	}

	func setting(of right: Right) -> WCRightSetting {
		draft.rights[right.id] ?? WCRightDerived
	}

	/// Whether the account that is being edited has the right as long as it is not set.
	func derives(_ right: Right) -> Bool {
		let account = WCAccount(name: "", type: WCAccountGroup)!

		applyPrivileges(to: account)

		return account.derivesRight(right.id, isMember: isMember)
	}

	/// What results for a user. A group shows it for its members with a password.
	func hasRight(_ right: Right) -> Bool {
		setting(of: right) == WCRightDerived ? derives(right) : setting(of: right) == WCRightGiven
	}

	private var isMember: Bool {
		draft.isGroup || WCAccount.isMember(withName: draft.name,
			hasPassword: draft.password == Self.hiddenPassword ? shown?.hasPassword() == true : !draft.password.isEmpty)
	}

	/// Also when the user has finished typing the name.
	func applyName() {
		guard let account = shown, draft.name != account.name() else { return }

		let oldName: String = account.name()
		let isGroup = account.type() == WCAccountGroup

		if (isGroup ? groups : users)?.renameAccount(account, toName: draft.name) == true {
			if isGroup {
				users?.replaceGroup(oldName, withGroup: account.name())
				model.config.replaceGroup(oldName, with: account.name())
				changesOtherFiles = true
			}

			draft.name = account.name()
			updateRows()
		} else {
			let name = draft.name

			draft.name = oldName

			if !name.isEmpty {
				model.prompter.refuse(name: name)
			}
		}
	}

	private func applyPassword() {
		guard let account = shown, account.type() == WCAccountUser else { return }

		let password = draft.password.filter { !Self.hiddenPassword.contains($0) }

		// An empty field removes the password, an untouched one keeps it.
		if !password.isEmpty {
			account.setPassword(password)
			draft.password = Self.hiddenPassword
		} else if draft.password.isEmpty {
			account.setPassword("")
		}
	}

	private func read(_ name: String, type: WCAccountType) -> WCAccounts? {
		var accounts: WCAccounts?

		model.attempt {
			accounts = try WCAccounts(contentsOfFile: WCServer.shared().path(forSetting: name, defaultPath: name), type: type)
		}

		return accounts
	}

	private func read() {
		let (name, type) = (shown?.name(), shown?.type())

		// Forget the shown account first, or its fields would be applied to the next one.
		show(nil)
		users = read("users", type: WCAccountUser)
		groups = read("groups", type: WCAccountGroup)
		changesOtherFiles = false
		updateRows()
		select(name.flatMap { (type == WCAccountGroup ? groups : users)?.account(withName: $0) })
	}

	private func updateRows() {
		accounts = (list(users) + list(groups)).sorted { $0.compareName($1) == .orderedAscending }
		rows = accounts.map { Row(id: ObjectIdentifier($0), name: $0.name(), isGroup: $0.type() == WCAccountGroup) }
		groupNames = list(groups).map { $0.name() }
	}

	// MARK: - Actions

	func add() {
		applyShownAccount()

		let untitled = String(localized: "Untitled")
		var name = untitled
		var number = 2

		while users?.account(withName: name) != nil {
			name = "\(untitled) \(number)"
			number += 1
		}

		let account = WCAccount(name: name, type: WCAccountUser)!

		users?.addAccount(account)
		updateRows()
		startsNaming = true
		select(account)
	}

	func delete() {
		guard let account = shown, model.prompter.confirms(.deleteAccount(name: account.name())) else { return }

		if account.type() == WCAccountGroup {
			users?.replaceGroup(account.name(), withGroup: "")
			model.config.replaceGroup(account.name(), with: "")
			changesOtherFiles = true
		}

		let row = max((accounts.firstIndex { $0 === account } ?? 0) - 1, 0)

		users?.deleteAccount(account)
		groups?.deleteAccount(account)
		show(nil)
		updateRows()
		select(accounts.indices.contains(row) ? accounts[row] : nil)
	}

	func selectType(isGroup: Bool) {
		guard let account = shown, isGroup != (account.type() == WCAccountGroup) else { return }

		applyShownAccount()

		if (isGroup ? groups : users)?.account(withName: account.name()) != nil {
			draft.isGroup = !isGroup
			model.prompter.refuse(name: account.name())

			return
		}

		if account.type() == WCAccountGroup {
			users?.replaceGroup(account.name(), withGroup: "")
			model.config.replaceGroup(account.name(), with: "")
		}

		changesOtherFiles = true
		users?.deleteAccount(account)
		groups?.deleteAccount(account)
		account.setType(isGroup ? WCAccountGroup : WCAccountUser)

		if isGroup {
			account.setPassword("")
			account.setGroup("")
			groups?.addAccount(account)
		} else {
			users?.addAccount(account)
		}

		updateRows()
		select(account)
	}

	/// Lets users create accounts with what members of a new server may do. If there is already a group with this name, it
	/// stays as it is.
	func useMembersGroup() {
		applyShownAccount()

		// The user is told if the file can't be read.
		guard let groups = groups ?? read("groups", type: WCAccountGroup) else { return }

		self.groups = groups
		updateRows()

		if groups.account(withName: Self.membersGroup) == nil {
			var defaults: WCAccounts?

			guard model.attempt({ defaults = try WCInstaller.defaultGroups() }),
				let record = defaults?.account(withName: Self.membersGroup)?.record() else { return }

			groups.addAccount(WCAccount(record: record, type: WCAccountGroup))
			updateRows()
			changesOtherFiles = true
		}

		model.config.newAccountsGroup = Self.membersGroup
		model.save()
	}

	func selectGroup(_ group: String) {
		applyShownAccount()
		shown?.setGroup(group)
		show(shown)
	}

	// MARK: - Saving

	private var changedFiles: [WCAccounts] {
		[users, groups].compactMap { $0 }.filter { $0.isChanged() }
	}

	private var administratorWithoutPassword: WCAccount? {
		groups.flatMap { users?.administratorWithoutPassword(inGroups: $0) }
	}

	/// Keeps the changes of the user, which are merged with those of others when they are saved.
	func reload() {
		guard users?.isChangedOnDisk() == true || groups?.isChangedOnDisk() == true else { return }

		let password = draft.password

		applyShownAccount()

		if changedFiles.isEmpty {
			read()
		} else {
			// The user may only have typed a part of it, and goes on.
			draft.password = password
		}
	}

	func save() -> Bool {
		applyShownAccount()

		if changedFiles.isEmpty, !changesOtherFiles { return true }

		// A running server uses the file at once, so the password has to be there before it is saved.
		if administratorWithoutPassword != nil, WCServer.shared().administratorNameWithoutPassword() == nil, !askForPasswords() {
			return false
		}

		return write()
	}

	private func write() -> Bool {
		applyShownAccount()

		let files = changedFiles

		if files.isEmpty, !changesOtherFiles { return true }

		if changesOtherFiles {
			guard model.config.save(with: files) else { return false }

			read()
		} else {
			guard model.save(files) else { return false }

			read()
			model.didSaveFiles()
		}

		return true
	}

	private func askForPasswords() -> Bool {
		while let account = administratorWithoutPassword {
			guard let password = model.prompter.password(forAdministrator: account.name()) else { return false }

			account.setPassword(password)

			if account === shown {
				draft.password = Self.hiddenPassword
			}
		}

		return true
	}

	/// Whether every administrator has a password, asking for those that are missing.
	func ensureAdministratorPassword() -> Bool {
		reload()
		applyShownAccount()

		return askForPasswords() && write() && WCServer.shared().administratorNameWithoutPassword() == nil
	}
}
