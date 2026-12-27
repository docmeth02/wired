import Foundation
import Observation

/// What the user has changed in a board and not saved, or a new board.
@MainActor @Observable
final class BoardEditor {
	static let maximumNameLength = 100
	static let maximumAboutLength = 1000

	/// The board that is changed, or `nil` for a new one.
	let contents: BoardContents?
	var name: String
	var about: String
	var isBulletin: Bool
	var isNews: Bool
	var isClosed: Bool
	private(set) var access: [AccountID: Board.Access]
	/// The accounts and groups in the list. Those for which nothing is set stay until the end.
	private(set) var accounts: [AccountID]
	private(set) var isLoading = false
	/// Whether the access is what the server says now. Otherwise the changes of others could be lost.
	private var isCurrent: Bool
	private(set) var isSaving = false
	private(set) var failure: String?

	/// Whose permissions are shown.
	var examined: String? {
		didSet { examine() }
	}

	/// The account of that user, with its group.
	private(set) var examinedAccount: AccountEditor?

	private var original: Board?
	@ObservationIgnored private let session: Session
	@ObservationIgnored private var examining: Task<Void, Never>?

	init(session: Session, contents: BoardContents?) {
		let board = contents?.board

		self.session = session
		self.contents = contents
		original = board
		isCurrent = contents == nil
		name = board?.name ?? ""
		about = board?.about ?? ""
		isBulletin = board?.isBulletin == true
		isNews = board?.isNews == true
		isClosed = board?.isClosed == true
		access = board?.access ?? [:]
		accounts = Self.sorted(board?.access ?? [:])
	}

	private static func sorted(_ access: [AccountID: Board.Access]) -> [AccountID] {
		access.keys.sorted { ($0.kind == .user ? 1 : 0, $0.name) < ($1.kind == .user ? 1 : 0, $1.name) }
	}

	/// Asks for the access as it is now. The server doesn't tell all of its changes.
	func load() async {
		guard let contents else { return }

		isLoading = true
		defer { isLoading = false }

		do {
			guard let board = try await session.boards.current().first(where: { $0.id == contents.id }) else {
				throw ServerError(code: .notFound, text: "")
			}

			original?.access = board.access
			access = board.access ?? [:]
			accounts = Self.sorted(access)
			isCurrent = true
		} catch {
			failure = error.fullDescription
		}
	}

	// MARK: - Access

	/// Lets the user set something for an account or group.
	func add(_ id: AccountID) {
		if !id.name.isEmpty, !accounts.contains(id) {
			accounts.append(id)
		}
	}

	func remove(_ id: AccountID) {
		accounts.removeAll { $0 == id }
		access[id] = nil
	}

	func value(_ value: KeyPath<Board.Access, Bool?>, of id: AccountID) -> RightSetting {
		RightSetting(access[id]?[keyPath: value])
	}

	func set(_ value: WritableKeyPath<Board.Access, Bool?>, of id: AccountID, to setting: RightSetting) {
		access[id, default: Board.Access()][keyPath: value] = setting.isGiven
	}

	/// Whether the user can see the accounts of the server.
	var canExamine: Bool {
		session.accounts.canList
	}

	private func examine() {
		examining?.cancel()
		examinedAccount = nil

		guard let examined else { return }

		examining = Task {
			do {
				let account = AccountEditor(try await session.accounts.account(AccountID(kind: .user, name: examined)))

				if account.hasGroup {
					account.setGroup(try await session.accounts.account(AccountID(kind: .group, name: account.group)))
				}

				if !Task.isCancelled {
					examinedAccount = account
				}
			} catch {
				if !Task.isCancelled {
					failure = error.fullDescription
				}
			}
		}
	}

	/// What the chosen user can do on the board with the changes.
	var permissions: BoardPermissions? {
		examinedAccount?.permissions(access: access, isClosed: isClosed, isNews: isNews, with: session.power)
	}

	// MARK: - Saving

	private var changes: BoardChanges {
		var changes = BoardChanges()

		func changed<Value: Equatable>(_ value: Value, _ old: Value?) -> Value? {
			value == old ? nil : value
		}

		changes.name = changed(name.plainLine, original?.name)
		changes.about = changed(about.plainLine, original?.about ?? "")
		changes.isBulletin = changed(isBulletin, original?.isBulletin ?? false)
		changes.isNews = changed(isNews, original?.isNews ?? false)
		changes.isClosed = changed(isClosed, original?.isClosed ?? false)

		for id in Set(access.keys).union(original?.access?.keys.map(\.self) ?? []) {
			let (new, old) = (access[id] ?? Board.Access(), original?.access?[id] ?? Board.Access())

			if new != old {
				changes.access[id] = new
			}
		}

		return changes
	}

	var hasChanges: Bool { !changes.isEmpty }

	/// Why the board can't be saved, if the text is the reason.
	var problem: String? {
		name.plainLine.utf8.count > Self.maximumNameLength || about.plainLine.utf8.count > Self.maximumAboutLength ?
			String(localized: "The text is too long.") : failure
	}

	var canSave: Bool {
		session.boards.canManage && isCurrent && !isLoading && !isSaving && hasChanges && !name.allSatisfy(\.isWhitespace)
			&& name.plainLine.utf8.count <= Self.maximumNameLength && about.plainLine.utf8.count <= Self.maximumAboutLength
	}

	/// Returns whether the server has taken it.
	func save() async -> Bool {
		guard canSave else { return false }

		isSaving = true
		failure = nil
		defer { isSaving = false }

		do {
			try await session.boards.save(changes, of: contents)

			return true
		} catch {
			failure = error.fullDescription

			return false
		}
	}
}
