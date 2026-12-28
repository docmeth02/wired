import CommonCrypto
import CryptoKit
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

		// The highest one, instead of one that is negative.
		accounts.draft.uploadSpeed = "3000000"
		XCTAssertTrue(model.save())
		XCTAssertEqual(accounts.draft.uploadSpeed, "2097151")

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

	/// The user types a part of a password, and goes on after another program has changed the file.
	func testPasswordInTwoParts() async throws {
		try WCInstaller.installDefaults()
		try write(read("users") + "mira:::1\n", to: "users")

		let model = try await openModel()

		select("mira", in: model)
		model.accounts.draft.password = "har"
		try write(read("users") + "noor:::1\n", to: "users")
		model.reload()
		model.accounts.draft.password += "bor"
		prompter.agreements = [.changedByOthers(file: "users")]
		XCTAssertTrue(model.save())

		let record = try XCTUnwrap(read("users").split(separator: "\n").first { $0.hasPrefix("mira:") })
		let parts = record.split(separator: ":")[1].split(separator: "$")
		let salt = try XCTUnwrap(Data(base64Encoded: String(parts[2])))
		let token = Insecure.SHA1.hash(data: Data("harbor".utf8)).map { String(format: "%02x", $0) }.joined()
		var hash = Data(count: 32)

		let result = hash.withUnsafeMutableBytes { hash in
			salt.withUnsafeBytes { salt in
				CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), token, token.utf8.count, salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
					CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, hash.bindMemory(to: UInt8.self).baseAddress, hash.count)
			}
		}

		XCTAssertEqual(result, Int32(kCCSuccess))
		XCTAssertEqual(String(parts[3]), hash.base64EncodedString())
		XCTAssertEqual(model.accounts.draft.password, AccountsModel.hiddenPassword)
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

	/// Members must not lose their group because only a part of a change was saved.
	func testChangedGroupIsSavedAsAWhole() async throws {
		try WCInstaller.installDefaults()
		// A folder of its own, which can be made read-only.
		try write(read("etc/wired.conf") + "groups = etc/groups\n", to: "etc/wired.conf")
		try write(read("groups") + "crew:1\n", to: "etc/groups")
		try write(read("users") + "mira::crew:1\n", to: "users")

		let model = try await openModel()
		let accounts = model.accounts
		let files = ["users", "etc/groups"]
		let original = files.map(read)

		func change(_ file: String, _ action: () throws -> Void) throws {
			select("crew", in: model, isGroup: true)
			try action()

			let contents = read(file)

			try write(contents + "theirs:::1\n", to: file)

			let changed = files.map(read)

			XCTAssertTrue(model.save(), "discarded")
			XCTAssertEqual(prompter.questions.last, .changedByOthers(file: URL(filePath: file).lastPathComponent))
			XCTAssertEqual(files.map(read), changed)
			try write(contents, to: file)
			model.reload()
		}

		prompter.agreements = [.deleteAccount(name: "crew")]

		for file in files {
			try change(file) { accounts.draft.name = "friends" }
			try change(file) { accounts.delete() }
			try change(file) { accounts.selectType(isGroup: false) }
		}

		// Nor if one of them can't be written.
		select("crew", in: model, isGroup: true)
		accounts.draft.name = "friends"
		chmod(path("etc"), 0o500)
		XCTAssertFalse(model.save())
		XCTAssertEqual(files.map(read), original)
		XCTAssertEqual(prompter.errors.count, 1)
		chmod(path("etc"), 0o700)
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\nmira::friends:"))
		XCTAssertTrue(read("etc/groups").contains("\nfriends:"))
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

	/// Without a password the server does not start, however often the user cancels.
	func testAdministratorPassword() async throws {
		let model = try await openModel()

		XCTAssertEqual(prompter.passwordRequests, ["admin"], "asked at the start")
		XCTAssertEqual(model.status.text, "Wired Classic needs an administrator password before it can start")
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
