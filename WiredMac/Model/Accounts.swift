import Foundation
import Observation

/// The accounts of a server and the one that is being edited.
@MainActor @Observable
final class Accounts {
	/// What the user wants to see instead of the account in the editor.
	enum Step: Equatable {
		case select(Set<AccountID>)
		case create
	}

	enum Question {
		/// Something was changed and not saved.
		case unsaved(next: Step)
		/// Someone else has changed the account since it was loaded.
		case conflict(Account)
		case delete([AccountID])
	}

	/// More names are not shown.
	private static let maximumNames = 20_000
	/// No account has a longer one, in bytes.
	private static let maximumNameLength = 1000

	/// Users and groups by name.
	private(set) var list: [AccountID] = []
	private(set) var isLoading = false
	private(set) var selection: Set<AccountID> = []
	private(set) var editor: AccountEditor?
	private(set) var isSaving = false
	var question: Question?

	@ObservationIgnored private weak var session: Session?
	private let alerts: AlertQueue
	@ObservationIgnored private var isLoaded = false
	@ObservationIgnored private var loading: Task<Void, Never>?
	/// Loads the selected account, or the group in the editor.
	@ObservationIgnored private var reading: Task<Void, Never>?

	init(session: Session, alerts: AlertQueue) {
		self.session = session
		self.alerts = alerts
	}

	var groups: [String] {
		list.filter { $0.kind == .group }.map(\.name)
	}

	/// Whether something was changed and not saved.
	var hasChanges: Bool {
		editor?.hasChanges == true
	}

	private var privileges: Privileges? {
		session.flatMap { $0.isConnected ? $0.privileges : nil }
	}

	var canList: Bool { privileges?.editAccounts == true }
	var canCreate: Bool { privileges?.createAccounts == true }
	var mayDelete: Bool { privileges?.deleteAccounts == true }
	var canDelete: Bool { mayDelete && !selection.isEmpty }

	/// Why the server would refuse the account in the editor. It doesn't compare the account if only its access to boards is changed.
	var obstacle: AccountEditor.Obstacle? {
		guard let session, let editor, editor.changesAccount || editor.boardChanges.isEmpty else { return nil }

		return editor.obstacle(with: session.power, hasMemberOnline: session.hasMemberOnline(as: editor.id))
	}

	var canSave: Bool {
		guard let editor, !isSaving, editor.isValid, editor.hasChanges, obstacle == nil else { return false }

		return editor.isNew ? canCreate : canList
	}

	// MARK: - List

	func connectionBegan() {
		isLoaded = false
	}

	func loadIfNeeded() {
		if !isLoaded {
			load()
		}
	}

	/// Loads the names. Another call begins anew.
	func load() {
		guard canList else { return }

		isLoaded = true
		isLoading = true
		readMissing()

		loading?.cancel()
		loading = Task {
			var names: Set<AccountID> = []

			@MainActor func add(_ id: AccountID) {
				if !id.name.isEmpty, id.name.utf8.count <= Self.maximumNameLength, names.count < Self.maximumNames {
					names.insert(id)
				}
			}

			do {
				try await session?.perform([.users, .groups]) { message in
					switch message {
					case .userAccountName(let name): add(AccountID(kind: .user, name: name))
					case .groupAccountName(let name): add(AccountID(kind: .group, name: name))
					default: break
					}
				}

				guard !Task.isCancelled else { return }

				list = names.sorted(using: [KeyPathComparator(\.name, comparator: .localizedStandard), KeyPathComparator(\.kind.rawValue)])
			} catch {
				guard !Task.isCancelled else { return }

				isLoaded = false
				show(error)
			}

			isLoading = false
		}
	}

	private func show(_ error: any Error) {
		// The page itself shows that the connection is lost.
		if !(error is LinkError) {
			alerts.show(error, of: session?.name)
		}
	}

	// MARK: - Editing

	/// Shows other accounts, if nothing gets lost.
	func go(to step: Step) {
		if case .select(let accounts) = step, accounts == selection, editor?.isNew != true { return }
		guard !isSaving else { return }

		if hasChanges {
			question = .unsaved(next: step)
		} else {
			discard(andGoTo: step)
		}
	}

	func discard(andGoTo step: Step) {
		reading?.cancel()
		editor = nil

		switch step {
		case .select(let accounts):
			selection = accounts

			if accounts.count == 1, let id = accounts.first {
				read(id)
			}

		case .create:
			selection = []
			editor = session.flatMap { $0.isConnected ? AccountEditor(createdWith: $0.power) : nil }
			readBoards()
		}
	}

	/// Forgets the changes.
	func revert() {
		discard(andGoTo: .select(selection))
	}

	/// Loads what the user has chosen while there was no connection.
	private func readMissing() {
		if let editor {
			readGroup()

			if editor.boards == nil {
				readBoards()
			}
		} else if selection.count == 1, let id = selection.first {
			reading?.cancel()
			read(id)
		}
	}

	private func read(_ id: AccountID) {
		guard canList else { return }

		reading = Task {
			do {
				let account = try await self.account(id)

				if !Task.isCancelled {
					edit(account)
				}
			} catch {
				if !Task.isCancelled {
					selection = []
					show(error)
				}
			}
		}
	}

	/// Begins to edit an account that has just been loaded.
	func edit(_ account: Account) {
		editor = AccountEditor(account)
		readGroup()
		readBoards()
	}

	/// Loads what the boards say about the account in the editor.
	private func readBoards() {
		guard let editor, let session, session.boards.canManage else { return }

		Task {
			if let boards = try? await session.boards.current() {
				editor.setBoards(boards)
			}
		}
	}

	/// Loads the privileges of the group in the editor.
	func readGroup() {
		guard let editor, editor.hasGroup, editor.groupPrivileges == nil else { return }

		let id = AccountID(kind: .group, name: editor.group)

		editor.isGroupUnavailable = false
		reading?.cancel()
		reading = Task {
			do {
				let group = try await self.account(id)

				if editor.group == id.name {
					editor.setGroup(group)
				}
			} catch {
				if !Task.isCancelled {
					editor.isGroupUnavailable = true
					show(error)
				}
			}
		}
	}

	func account(_ id: AccountID) async throws -> Account {
		var account: Account?

		try await session?.perform([id.kind == .user ? .readUser(id.name) : .readGroup(id.name)]) { message in
			switch message {
			case .userAccount(let user) where Account(user).id == id: account = Account(user)
			case .groupAccount(let group) where Account(group).id == id: account = Account(group)
			default: break
			}
		}

		guard let account else { throw ServerError(code: .accountNotFound, text: "") }

		return account
	}

	// MARK: - Changes

	/// Saves the account in the editor and then shows another one, or the account as the server has it. If someone else
	/// has changed it meanwhile, the user decides what happens.
	func save(overwriting: Bool = false, andGoTo step: Step? = nil) {
		guard canSave, let editor, let account = editor.result else { return }

		isSaving = true

		Task {
			defer { isSaving = false }

			do {
				if !editor.isNew, !overwriting {
					let current = try await self.account(account.id)

					guard editor.isOriginal(current) else { return question = .conflict(current) }
				}

				let boards = editor.boardChanges.map { Command.editBoard($0.key, BoardChanges(access: [account.id: $0.value])) }

				// They come first, so that the editor still has everything if one is refused.
				if !editor.isNew, !boards.isEmpty {
					do {
						try await session?.perform(boards)
					} catch {
						// Some of them may have been taken.
						readBoards()
						throw error
					}
				}

				if editor.isNew || editor.changesAccount {
					do {
						try await session?.perform([Self.command(for: account, rights: editor.rightChanges, isNew: editor.isNew)])
					} catch let error as ServerError where error.code == .commandFailed {
						// The server may have meant an upload in its queue.
						guard let current = try? await self.account(account.id), editor.isSaved(as: current) else { throw error }
					}
				}

				if account.id.kind == .user, let password = editor.newPassword {
					session?.didChangePassword(account.id.name, password)
				}

				if editor.isNew {
					do {
						try await session?.perform(boards)
					} catch {
						// The account itself exists.
						show(error)
					}
				}

				// The first servers with profiles ignore this right, and nothing else tells that they don't know it.
				if editor.rightChanges[.hideActivity] == .given, let saved = try? await self.account(account.id),
					saved.rights?.effective.contains(.hideActivity) == false {
					session?.removeKnownRight(.hideActivity)
					alerts.show(.failure(AlertQueue.Failure(title: String(localized: "This server can't hide accounts"),
						message: String(localized: "It doesn't know the right “\(Right.hideActivity.title)”. Everything else was saved."))))
				}

				discard(andGoTo: step ?? .select([account.id]))

				if editor.isNew {
					load()
				}
			} catch {
				show(error)
			}
		}
	}

	private static func command(for account: Account, rights: RightChanges, isNew: Bool) -> Command {
		switch (account.id.kind, isNew) {
		case (.user, true): .createUser(account.user, rights: rights)
		case (.user, false): .editUser(account.user, rights: rights)
		case (.group, true): .createGroup(account.asGroup, rights: rights)
		case (.group, false): .editGroup(account.asGroup, rights: rights)
		}
	}

	func canDeleteEntries(of accounts: [AccountID]) -> Bool {
		session?.canDeleteAuthors == true && accounts.contains { $0.kind == .user }
	}

	/// Deletes everything that the users have written as well, if wanted.
	func delete(_ accounts: [AccountID], withEntries: Bool = false) {
		guard mayDelete else { return }

		if !selection.isDisjoint(with: accounts) {
			discard(andGoTo: .select(selection.subtracting(accounts)))
		}

		Task {
			do {
				try await session?.perform(accounts.map { $0.kind == .user ? .deleteUser($0.name, withEntries: withEntries) : .deleteGroup($0.name) })
			} catch let error as ServerError where error.code == .commandFailed && withEntries {
				// It can't be repeated for an account that is gone.
				alerts.show(.failure(AlertQueue.Failure(title: error.fullDescription, message: String(
					localized: "If the account is gone nevertheless, the server deletes what it has written later by itself."))))
			} catch {
				show(error)
			}

			load()
		}
	}
}
