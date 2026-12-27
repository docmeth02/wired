import XCTest

@testable import WiredMacKit

class AccountTests: ServerTestCase {
	private func user(_ name: String) -> AccountID {
		AccountID(kind: .user, name: name)
	}

	/// Selects an account and waits until it can be edited.
	private func edit(_ id: AccountID, in accounts: Accounts) async throws -> AccountEditor {
		accounts.go(to: .select([id]))
		try await wait { accounts.editor?.id == id && (accounts.editor?.privileges != nil) }

		return try XCTUnwrap(accounts.editor)
	}

	private func save(_ accounts: Accounts) async throws {
		XCTAssertTrue(accounts.canSave)
		accounts.save()
		try await wait { !accounts.isSaving }
	}

	private func create(_ id: AccountID, in accounts: Accounts, change: (AccountEditor) -> Void = { _ in }) async throws {
		accounts.go(to: .create)

		let editor = try XCTUnwrap(accounts.editor)

		XCTAssertFalse(accounts.canSave)
		editor.id = id
		change(editor)
		try await save(accounts)
		try await wait { accounts.editor?.isNew == false && accounts.list.contains(id) }
	}

	func testAccounts() async throws {
		let server = try await startServer(.wired)
		let admin = try await logIn("Alex", to: server, login: "admin")
		let accounts = admin.accounts

		try await wait { admin.canManageAccounts }
		accounts.loadIfNeeded()
		try await wait { accounts.list == [self.user("admin"), self.user("guest")] }

		try await create(AccountID(kind: .group, name: "members"), in: accounts) {
			$0.set(\.getUserInfo, to: true)
			$0.set(\.kickUsers, to: true)
			$0.downloadLimit = "200"
		}
		try await create(user("mira"), in: accounts) {
			$0.passwordChange = .new("lighthouse")
			$0.set(\.setTopic, to: true)
			$0.uploadLimit = "50"
		}
		XCTAssertEqual(accounts.selection, [user("mira")])
		XCTAssertEqual(accounts.groups, ["members"])

		// The group decides, but the user keeps what they had without it, and the password.
		var editor = try await edit(user("mira"), in: accounts)

		XCTAssertTrue(editor.hadPassword)
		XCTAssertFalse(editor.hasChanges)
		XCTAssertFalse(accounts.canSave)
		editor.group = "members"
		XCTAssertNil(editor.privileges)
		accounts.readGroup()
		try await wait { editor.privileges != nil }
		XCTAssertEqual(editor.privileges?.kickUsers, true)
		XCTAssertEqual(editor.privileges?.setTopic, false)
		XCTAssertEqual(editor.privileges?.downloadSpeedLimit, 200 * 1024)
		XCTAssertFalse(editor.canChange(\.kickUsers, with: admin.privileges))
		try await save(accounts)

		editor = try await edit(user("mira"), in: accounts)
		XCTAssertEqual(editor.group, "members")
		XCTAssertEqual(editor.uploadLimit, "50")

		let mira = Credentials(login: "mira", password: "lighthouse")
		let login = try await Login(to: server.address, with: mira, as: Profile(nick: "Mira", status: ""), certificates: certificates)

		login.link.close()
		editor.group = ""
		XCTAssertEqual(editor.privileges?.setTopic, true)
		editor.passwordChange = .removed
		try await save(accounts)
		try await wait { accounts.editor?.hadPassword == false }

		// Nothing gets lost without a question.
		editor = try XCTUnwrap(accounts.editor)
		editor.set(\.broadcast, to: true)
		accounts.go(to: .create)

		guard case .unsaved(let next) = accounts.question else { return XCTFail("no question") }

		accounts.question = nil
		XCTAssertTrue(accounts.editor === editor)
		accounts.save(andGoTo: next)
		try await wait { accounts.editor?.isNew == true }
		editor = try await edit(user("mira"), in: accounts)
		XCTAssertEqual(editor.privileges?.broadcast, true)

		// Someone else changes or deletes it meanwhile.
		let other = try await logIn("Sam", to: server, login: "admin")

		try await wait { other.privileges.editAccounts }

		let otherEditor = try await edit(user("mira"), in: other.accounts)

		otherEditor.set(\.postNews, to: true)
		try await save(other.accounts)
		editor.set(\.download, to: true)
		try await save(accounts)

		guard case .conflict(let current) = accounts.question else { return XCTFail("no question") }

		XCTAssertTrue(current.privileges.postNews)
		XCTAssertTrue(accounts.editor === editor)
		accounts.save(overwriting: true)
		try await wait { accounts.editor?.hasChanges == false }
		editor = try XCTUnwrap(accounts.editor)
		XCTAssertEqual(editor.privileges?.download, true)
		XCTAssertEqual(editor.privileges?.postNews, false)

		other.accounts.delete([user("mira"), user("nobody")])
		try await wait { self.alerts.failure?.title == "Test Server: Account Not Found" }
		alerts.dismiss()
		try await wait { !other.accounts.isLoading && !other.accounts.list.contains(self.user("mira")) }
		editor.set(\.upload, to: true)
		try await save(accounts)
		XCTAssertEqual(alerts.failure?.title, "Test Server: Account Not Found")
		XCTAssertTrue(accounts.editor === editor)
	}

	/// Who may not elevate privileges can only give others what they have themselves.
	func testLimitedAdministrator() async throws {
		let server = try await startServer(.wired)
		let admin = try await logIn("Alex", to: server, login: "admin")

		try await wait { admin.canManageAccounts }
		try await create(user("helper"), in: admin.accounts) {
			$0.set(\.createAccounts, to: true)
			$0.set(\.editAccounts, to: true)
			$0.set(\.download, to: true)
			$0.downloadLimit = "100"
			$0.passwordChange = .new("secret")
		}

		let helper = try await logIn("Helper", to: server, login: "helper")
		let accounts = helper.accounts

		try await wait { helper.canManageAccounts }
		accounts.loadIfNeeded()
		try await create(user("noor"), in: accounts) { editor in
			XCTAssertTrue(editor.canChange(\.download, with: helper.privileges))
			XCTAssertFalse(editor.canChange(\.upload, with: helper.privileges))
			XCTAssertFalse(editor.canChangeLimits(with: helper.privileges))
			XCTAssertEqual(editor.downloadLimit, "100")
			editor.set(\.download, to: true)
		}
		XCTAssertFalse(accounts.canDelete)
		accounts.go(to: .create)
		accounts.editor?.id.name = "noor"
		try await save(accounts)
		XCTAssertEqual(alerts.failure?.title, "Test Server: Account Exists")
		XCTAssertEqual(accounts.editor?.isNew, true)

		// Without the privileges, nothing is offered.
		let guest = try await logIn("Guest", to: server)

		XCTAssertFalse(guest.canManageAccounts)
		XCTAssertFalse(guest.accounts.canList)
		XCTAssertFalse(guest.accounts.canCreate)
	}

	/// The privileges of a group that is gone are not shown as if there were none.
	func testMissingGroup() async throws {
		let server = try await startServer(.wired)
		let admin = try await logIn("Alex", to: server, login: "admin")
		let accounts = admin.accounts

		try await wait { admin.canManageAccounts }

		let editor = try await edit(user("guest"), in: accounts)

		editor.group = "gone"
		accounts.readGroup()
		try await wait { editor.isGroupUnavailable }
		XCTAssertNil(editor.privileges)
		XCTAssertEqual(alerts.failure?.title, "Test Server: Account Not Found")
		alerts.dismiss()
		accounts.readGroup()
		XCTAssertFalse(editor.isGroupUnavailable)
		try await wait { editor.isGroupUnavailable }
		editor.group = ""
		XCTAssertFalse(editor.isGroupUnavailable)
		XCTAssertNotNil(editor.privileges)
	}

	func testLimits() {
		var account = Account(user("mira"))

		account.privileges.downloadSpeedLimit = 1500
		account.privileges.uploadSpeedLimit = 10
		account.privileges.downloadLimit = 3

		let editor = AccountEditor(account)

		XCTAssertEqual(editor.downloadLimit, "1")
		XCTAssertEqual(editor.uploadLimit, "1")
		XCTAssertEqual(editor.result, account)
		editor.downloadLimit = " 2 "
		XCTAssertEqual(editor.result?.privileges.downloadSpeedLimit, 2048)
		XCTAssertEqual(editor.result?.privileges.uploadSpeedLimit, 10)
		XCTAssertEqual(editor.result?.privileges.downloadLimit, 3)

		for text in ["", "0"] {
			editor.downloadLimit = text
			XCTAssertEqual(editor.result?.privileges.downloadSpeedLimit, 0)
		}

		for text in ["fast", "-1", "1.5", "4194304", "99999999999"] {
			editor.downloadLimit = text
			XCTAssertNil(editor.result, text)
			XCTAssertFalse(editor.isValid)
			XCTAssertTrue(editor.hasChanges)
		}

		editor.downloadLimit = "1"
		XCTAssertFalse(editor.hasChanges)
		editor.passwordChange = .new("*")
		XCTAssertEqual(editor.result?.password, PasswordHash(password: "*"))
	}

	/// Replies about other accounts, or after another one was chosen, don't reach the editor.
	func testMisleadingReplies() async throws {
		let server = try await startServer(.scripted)
		let flags = Array(repeating: "1", count: 18).joined(separator: "|")

		// Answers everything up to a command, with a reply to every ping.
		func answer(upTo last: String, with replies: [String]) async throws {
			while let command = await server.nextCommand() {
				if command.hasPrefix(last) {
					return try replies.forEach(server.send)
				} else if command == "PING" {
					try server.send("202 Pong")
				}
			}
		}

		async let result = logIn("Alex", to: server)

		try await answer(upTo: "HELLO", with: ["200 Wired/1.4|1.1|Harbor||"])
		try await answer(upTo: "PASS", with: ["201 9"])
		try await answer(upTo: "PRIVILEGES", with: ["602 \(flags)|0|0|0|0|1"])
		try await answer(upTo: "WHO 1", with: ["310 1|9|0|1|0|Alex|alex|127.0.0.1|||", "311 1"])

		let session = try await result
		let accounts = session.accounts

		// These belong to nothing that was asked for.
		try server.send("610 stray")
		try server.send("600 stray|x||\(flags)|0|0|0|0|1")
		try await wait { session.privileges.editAccounts }
		accounts.load()
		try await answer(upTo: "GROUPS", with: ["610 mira", "610 noor", "610 mira", "610 ", "610 " + String(repeating: "long", count: 1000),
			"611 Done", "620 mira", "621 Done"])
		try await answer(upTo: "PING", with: ["202 Pong"])
		try await wait { !accounts.isLoading }
		XCTAssertEqual(accounts.list, [user("mira"), AccountID(kind: .group, name: "mira"), user("noor")])

		accounts.go(to: .select([user("mira")]))
		try await answer(upTo: "READUSER mira", with: [])
		accounts.go(to: .select([user("noor")]))
		try server.send("600 mira|x||\(flags)|0|0|0|0|1")
		try await answer(upTo: "READUSER noor", with: ["600 mira|x||\(flags)|0|0|0|0|1", "601 noor|\(flags)|0|0|0|0|1"])
		try await answer(upTo: "PING", with: ["202 Pong"])
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.title, "Harbor: Account Not Found")
		XCTAssertNil(accounts.editor)
		XCTAssertEqual(accounts.selection, [])
	}

	/// Other accounts can be deleted while one is edited, and what was selected without a connection is loaded later.
	func testDeleteAndReconnect() async throws {
		let server = try await startServer(.proxied)

		_ = await server.nextLine()

		let admin = try await logIn("Alex", to: server, login: "admin")
		let accounts = admin.accounts

		try await wait { admin.canManageAccounts }
		accounts.loadIfNeeded()
		try await create(user("mira"), in: accounts)
		try await create(user("noor"), in: accounts)

		let editor = try await edit(user("mira"), in: accounts)

		editor.set(\.broadcast, to: true)
		accounts.delete([user("noor")])
		try await wait { !accounts.isLoading && !accounts.list.contains(self.user("noor")) }
		XCTAssertTrue(accounts.editor === editor)
		XCTAssertTrue(accounts.hasChanges)
		accounts.delete([user("mira")])
		XCTAssertNil(accounts.editor)
		XCTAssertEqual(accounts.selection, [])
		try await wait { !accounts.isLoading && accounts.list == [self.user("admin"), self.user("guest")] }

		try await server.order("drop")
		try await wait { !admin.isConnected }
		accounts.go(to: .select([user("guest")]))
		XCTAssertNil(accounts.editor)
		admin.reconnect()
		try await wait { admin.isConnected && accounts.canList }
		accounts.loadIfNeeded()
		try await wait { accounts.editor?.id == self.user("guest") }
	}

	/// The error of an upload comes while an account is saved.
	func testSaveWithForeignFailure() async throws {
		let server = try await startServer(.scripted)
		var isSaving = false, isSaved = false
		var broadcast = "1"

		let answers = server.answer { command in
			if command.hasPrefix("EDITUSER") {
				broadcast = isSaved ? "0" : "1"
				isSaving = true

				return ["500 Command Failed"]
			}

			let flags = (["1", broadcast] + Array(repeating: "1", count: 16)).joined(separator: "|")

			return command.hasPrefix("READUSER") ? ["600 mira|x||\(flags)|0|0|0|0|1"] : []
		}

		defer { answers.cancel() }

		let session = try await logIn("Alex", to: server)
		let accounts = session.accounts

		try await wait { accounts.canList }

		for succeeds in [false, true] {
			let editor = try await edit(user("mira"), in: accounts)

			(isSaving, isSaved) = (false, succeeds)
			editor.set(\.broadcast, to: false)
			try await save(accounts)
			XCTAssertTrue(isSaving)
			XCTAssertEqual(alerts.failure == nil, succeeds)
			alerts.dismiss()

			if succeeds {
				try await wait { accounts.editor?.privileges?.broadcast == false }
				XCTAssertFalse(accounts.hasChanges)
			} else {
				XCTAssertTrue(accounts.hasChanges)
				accounts.revert()
			}
		}
	}

	func testKickAndBan() async throws {
		let server = try await startServer(.wired)
		let admin = try await logIn("Alex", to: server, login: "admin")
		let guest = try await logIn("Mira", to: server)

		try await wait { admin.privileges.kickUsers && admin.publicChat.people.count == 2 }

		let mira = try XCTUnwrap(admin.publicChat.people.first { $0.nick == "Mira" })
		let own = try XCTUnwrap(admin.publicChat.people.first { $0.nick == "Alex" })

		XCTAssertTrue(admin.canKick(mira))
		XCTAssertFalse(admin.canKick(own))
		XCTAssertFalse(guest.canKick(try XCTUnwrap(guest.publicChat.people.first)))
		XCTAssertFalse(guest.canBan(try XCTUnwrap(guest.publicChat.people.first)))
		admin.kick(mira, reason: "Too loud")
		try await wait { !guest.isConnected && admin.publicChat.people.count == 1 }
		XCTAssertEqual(admin.publicChat.transcript.entries.last?.plainText, "Mira was kicked by Alex (Too loud)")

		// The user has left meanwhile.
		admin.ban(mira, reason: "")
		XCTAssertEqual(alerts.failure?.title, "Test Server: Client Not Found")
		alerts.dismiss()

		let protected = try await logIn("Sam", to: server, login: "admin")

		try await wait { admin.publicChat.people.count == 2 }
		admin.kick(admin.publicChat.people[1], reason: "")
		try await wait { self.alerts.failure?.title == "Test Server: Cannot Be Disconnected" }
		XCTAssertTrue(protected.isConnected)
	}
}
