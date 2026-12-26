import SwiftUI
import WiredServerModel
import XCTest

@testable import WiredServerKit

final class AccountsTests: ServerAppTestCase {
	private func select(_ name: String, in model: ServerModel, isGroup: Bool = false) {
		model.accounts.select(model.accounts.rows.first { $0.name == name && $0.isGroup == isGroup }?.id)
		XCTAssertEqual(model.accounts.draft.name, name)
	}

	func testNewRenamedAndDeletedAccounts() async throws {
		let model = try await openModel()
		let accounts = model.accounts

		XCTAssertEqual(accounts.draft.name, "admin")

		accounts.add()
		XCTAssertEqual(accounts.draft.name, "Untitled")
		accounts.add()
		XCTAssertEqual(accounts.draft.name, "Untitled 2")
		XCTAssertTrue(accounts.startsNaming)

		accounts.draft.name = "jörg"
		accounts.draft.password = "secret"
		accounts.draft.privileges = [.download, .upload]
		accounts.draft.downloadSpeed = "100"
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\njörg:$pbkdf2-sha256$i=600000$"))
		XCTAssertTrue(read("users").contains("# This file contains"), "comments are kept")
		XCTAssertEqual(accounts.draft.name, "jörg")
		XCTAssertEqual(accounts.draft.password, AccountsModel.hiddenPassword)
		XCTAssertEqual(accounts.draft.privileges, [.download, .upload])
		XCTAssertEqual(accounts.draft.downloadSpeed, "100")

		// Untouched, nothing is written.
		let users = read("users")

		XCTAssertTrue(model.save())
		XCTAssertEqual(read("users"), users)

		accounts.delete()
		XCTAssertEqual(accounts.draft.name, "jörg", "not without asking")
		XCTAssertEqual(prompter.questions.last, .deleteAccount(name: "jörg"))
		prompter.agreements = [.deleteAccount(name: "jörg")]
		accounts.delete()
		XCTAssertFalse(accounts.rows.contains { $0.name == "jörg" })
		XCTAssertTrue(model.save())
		XCTAssertFalse(read("users").contains("jörg"))
	}

	/// The name can be typed at once.
	func testNameOfNewAccount() async throws {
		try WCInstaller.installDefaults()

		let model = try await openModel()

		model.show(.accounts)

		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 600)

		for _ in 0..<2 {
			model.accounts.add()
			try await wait { !model.accounts.startsNaming && (window.firstResponder as? NSTextView)?.string == model.accounts.draft.name }
			window.makeFirstResponder(nil)
		}
	}

	func testGroups() async throws {
		let model = try await openModel()
		let accounts = model.accounts

		accounts.add()
		accounts.draft.name = "members"
		accounts.draft.privileges = [.broadcast]
		accounts.selectType(isGroup: true)
		XCTAssertTrue(accounts.draft.isGroup)
		XCTAssertEqual(accounts.draft.privileges, [.broadcast])
		accounts.add()
		accounts.draft.name = "mira"
		accounts.draft.privileges = [.download]
		accounts.selectGroup("members")
		XCTAssertEqual(accounts.draft.privileges, [.broadcast], "those of the group are shown")
		accounts.selectGroup("")
		XCTAssertEqual(accounts.draft.privileges, [.download], "its own were not lost")
		accounts.selectGroup("members")
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\nmira::members:"))

		// A renamed group is renamed for its members.
		select("members", in: model, isGroup: true)
		accounts.draft.name = "friends"
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\nmira::friends:"))
		XCTAssertTrue(read("groups").contains("\nfriends:"))

		// Deleting it leaves its members without a group.
		prompter.agreements = [.deleteAccount(name: "friends")]
		accounts.delete()
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\nmira::"))
		XCTAssertFalse(read("users").contains("friends"))

		// A group that is gone decides nothing, but is still named.
		try write(read("users") + "lost::gone\n", to: "users")
		model.reload()
		select("lost", in: model)
		XCTAssertEqual(accounts.draft.group, "gone")
	}

	func testNamesThatExist() async throws {
		let model = try await openModel()
		let accounts = model.accounts

		select("admin", in: model)
		accounts.draft.name = "guest"
		accounts.applyName()
		XCTAssertEqual(prompter.refusedNames, ["guest"])
		XCTAssertEqual(accounts.draft.name, "admin")
		accounts.draft.name = ""
		accounts.applyName()
		XCTAssertEqual(prompter.refusedNames, ["guest"], "an empty name needs no explanation")
		XCTAssertEqual(accounts.draft.name, "admin")

		// Somebody adds the same name in the meantime, and then holds the lock.
		accounts.add()
		try write(read("users") + "karin:::1\n", to: "users")
		accounts.draft.name = "karin"
		prompter.agreements = [.changedByOthers(file: "users")]
		XCTAssertFalse(model.save())
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertEqual(read("users").components(separatedBy: "\nkarin:").count, 2, "no second account with the name")
		XCTAssertEqual(accounts.draft.name, "karin", "the edits are kept")

		let lock = open(path(""), O_RDONLY | O_CLOEXEC)

		flock(lock, LOCK_EX)
		accounts.draft.name = "karla"
		XCTAssertFalse(model.save())
		XCTAssertEqual(prompter.errors.count, 2)
		XCTAssertFalse(read("users").contains("\nkarla:"))
		XCTAssertEqual(accounts.draft.name, "karla", "the edits are kept while the folder is locked")
		close(lock)
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\nkarla:"))
		XCTAssertTrue(read("users").contains("\nkarin:::1\n"))
	}

	func testChangesByOtherPrograms() async throws {
		let model = try await openModel()

		try write(read("users") + "mira:::1\n", to: "users")
		model.reload()
		XCTAssertTrue(model.accounts.rows.contains { $0.name == "mira" })

		// The changes of the user are kept, or discarded on request.
		model.accounts.add()
		model.accounts.draft.name = "noor"
		try write(read("users") + "tomas:::1\n", to: "users")
		XCTAssertTrue(model.save())
		XCTAssertEqual(prompter.questions.last, .changedByOthers(file: "users"))
		XCTAssertFalse(read("users").contains("\nnoor:"))
		XCTAssertTrue(read("users").contains("\ntomas:"))
	}

	/// The account that the user has changed is gone, and another one has its name.
	func testReplacedAccount() async throws {
		func line(_ identity: String) -> String {
			"mira" + String(repeating: ":", count: 27) + "id=" + String(repeating: identity, count: 32) + "\n"
		}

		let model = try await openModel()
		let others = read("users")

		try write(others + line("1"), to: "users")
		model.reload()
		select("mira", in: model)
		model.accounts.draft.privileges = [.banUsers]
		model.accounts.draft.password = "harbor"
		try write(others + line("2"), to: "users")
		prompter.agreements = [.changedByOthers(file: "users")]
		XCTAssertFalse(model.save())
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertEqual(read("users"), others + line("2"))
		XCTAssertEqual(model.accounts.draft.privileges, [.banUsers], "the edits are kept")

		// The way out that the message names.
		prompter.agreements = []
		XCTAssertTrue(model.save())
		XCTAssertEqual(model.accounts.draft.privileges, [])
		XCTAssertEqual(read("users"), others + line("2"))
	}

	/// Without a password the server does not start, however often the user cancels.
	func testAdministratorPassword() async throws {
		let model = try await openModel()

		XCTAssertEqual(prompter.passwordRequests, ["admin"], "asked at the start")
		XCTAssertEqual(model.status.text, "Wired needs an administrator password before it can start")
		model.startOrStop()
		XCTAssertEqual(prompter.passwordRequests.count, 2)
		XCTAssertNil(model.progress)
		XCTAssertFalse(WCServer.shared().isRunning())
		model.config.setStartsAtLogin(true)
		XCTAssertFalse(model.config.startsAtLogin, "nobody could enter a password then")

		try await start(model)
		XCTAssertTrue(read("users").contains("admin:$pbkdf2-sha256$i=600000$"))

		// Rights without a password are not saved while the server runs, and neither is an emptied password.
		let users = read("users")

		model.accounts.add()
		model.accounts.draft.privileges = [.kickUsers]
		XCTAssertFalse(model.save())
		XCTAssertEqual(read("users"), users, "no rights without a password")
		model.accounts.draft.privileges = []
		select("admin", in: model)
		model.accounts.draft.password = ""
		XCTAssertFalse(model.save())
		XCTAssertEqual(read("users"), users, "the password is not emptied")
		prompter.passwords = ["harbor"]
		XCTAssertTrue(model.save())
		XCTAssertNotEqual(read("users"), users)
		XCTAssertNil(WCServer.shared().administratorNameWithoutPassword())
	}
}
