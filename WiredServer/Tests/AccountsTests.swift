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

	/// Rights of the user, of the group, and those that follow from the privileges.
	func testRights() async throws {
		let model = try await openModel()
		let accounts = model.accounts

		func right(_ id: String) throws -> Right { try XCTUnwrap(Right.all.first { $0.id == id }) }

		func results() -> Set<String> { Set(Right.all.filter(accounts.hasRight).map(\.id)) }

		XCTAssertEqual(Right.all.map(\.id).sorted(), (WCAccount.rights() as? [String])?.sorted(), "all that the server knows")

		// Guests have less than members, and privileges give more.
		let guest: Set = ["change-password", "page-sysop", "read-latest", "style-text", "read-boards", "react", "edit-profile"]
		let member = guest.union(["read-history", "start-topics", "write-replies", "read-connects", "send-pictures"])

		accounts.add()
		accounts.draft.name = "mira"
		accounts.draft.privileges = []
		XCTAssertEqual(results(), guest)
		accounts.draft.password = "secret"
		XCTAssertEqual(results(), member)
		accounts.draft.name = "guest"
		XCTAssertEqual(results(), guest)
		accounts.draft.name = "mira"
		accounts.draft.privileges = [.clearNews]
		XCTAssertEqual(results(), member.union(["moderate"]))
		accounts.draft.privileges = [.createAccounts]
		XCTAssertEqual(results(), member.union(["invite", "approve-accounts"]))
		accounts.draft.privileges = [.editAccounts]
		XCTAssertEqual(results(), member.union(["manage-boards"]))
		accounts.draft.privileges = [.editAccounts, .elevatePrivileges]
		XCTAssertEqual(results(), member.union(["manage-boards", "change-settings", "read-events"]))
		accounts.draft.privileges = [.banUsers]
		XCTAssertEqual(results(), member.union(["answer-pages"]))
		accounts.draft.privileges = []

		// Only what is set is written, in the way of the server.
		XCTAssertTrue(model.save())
		XCTAssertFalse(read("users").contains("rights="))
		XCTAssertEqual(results(), member, "with the password that is saved")
		accounts.draft.rights["invite"] = WCRightGiven
		accounts.draft.rights["page-sysop"] = WCRightDenied
		XCTAssertTrue(accounts.hasRight(try right("invite")))
		XCTAssertFalse(accounts.derives(try right("invite")))
		XCTAssertTrue(model.save())

		let line = try XCTUnwrap(read("users").split(separator: "\n").first { $0.hasPrefix("mira:") })

		XCTAssertTrue(line.hasSuffix("::rights=invite=1 page-sysop=0"), "\(line)")
		XCTAssertEqual(results(), member.subtracting(["page-sysop"]).union(["invite"]))

		// The server and somebody else add to it in the meantime, and nothing of theirs is lost.
		accounts.draft.rights["invite"] = WCRightDerived
		accounts.draft.rights["moderate"] = WCRightGiven
		try write(read("users").replacingOccurrences(of: "rights=invite=1 page-sysop=0",
			with: "id=0123456789abcdef0123456789abcdef:rights=invite=1 new-right=1 page-sysop=0 read-boards=0:other=x"), to: "users")
		prompter.agreements = [.changedByOthers(file: "users")]
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains(":id=0123456789abcdef0123456789abcdef:rights=new-right=1 page-sysop=0 read-boards=0 moderate=1:other=x"))
		select("mira", in: model)
		XCTAssertEqual(accounts.setting(of: try right("read-boards")), WCRightDenied)

		// Those of a group count for its members, and for guests what is left of them.
		accounts.add()
		accounts.draft.name = "crew"
		accounts.selectType(isGroup: true)
		accounts.draft.privileges = [.kickUsers]
		accounts.draft.rights["style-text"] = WCRightDenied
		XCTAssertTrue(results().contains("read-history"))
		accounts.add()
		accounts.draft.name = "visitor"
		accounts.draft.rights["moderate"] = WCRightGiven
		accounts.selectGroup("crew")
		XCTAssertEqual(results(), guest.subtracting(["style-text"]).union(["answer-pages"]))
		accounts.selectGroup("")
		XCTAssertEqual(accounts.setting(of: try right("moderate")), WCRightGiven, "its own were not lost")
		XCTAssertTrue(accounts.hasRight(try right("style-text")))
		accounts.delete()
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("groups").contains("\ncrew:"))
		XCTAssertTrue(read("groups").contains(":rights=style-text=0\n"))
	}

	/// Users who create an account themselves still get the group after it was renamed, and none if it is gone.
	func testGroupForNewAccounts() async throws {
		let model = try await openModel()
		let accounts = model.accounts

		func setting() -> String? {
			read("etc/wired.conf").split(separator: "\n").first { $0.hasPrefix("new accounts group = ") }.map(String.init)
		}

		accounts.add()
		accounts.draft.name = "members"
		accounts.selectType(isGroup: true)
		model.config.newAccountsGroup = "members"
		XCTAssertTrue(model.save())
		XCTAssertEqual(setting(), "new accounts group = members")

		// Without leaving the field.
		accounts.draft.name = "friends"
		XCTAssertTrue(model.save())
		XCTAssertEqual(setting(), "new accounts group = friends")
		XCTAssertTrue(read("groups").contains("\nfriends:"))

		prompter.agreements = [.deleteAccount(name: "friends")]
		accounts.delete()
		XCTAssertTrue(model.save())
		XCTAssertNil(setting())
	}

	/// What the button on the page creates is what a new server has.
	func testMembersGroup() async throws {
		let model = try await openModel()
		let (accounts, config) = (model.accounts, model.config)

		func lines(_ name: String) -> [String] {
			read("groups").split(separator: "\n").filter { $0.hasPrefix(name + ":") }.map(String.init)
		}

		func hasSetting(_ group: String) -> Bool {
			read("etc/wired.conf").contains("\nnew accounts group = \(group)\n")
		}

		let new = lines("Members"), moderators = lines("Moderators")

		XCTAssertEqual(new.count, 1)
		XCTAssertEqual(moderators.count, 1)
		XCTAssertEqual(accounts.groupNames, ["Members", "Moderators"])
		XCTAssertEqual(config.newAccountsGroup, "Members")
		XCTAssertEqual(config.registration, .invite)

		// Those that the user sees.
		select("Members", in: model, isGroup: true)
		XCTAssertEqual(accounts.draft.privileges, [.postNews, .download, .upload])
		XCTAssertEqual(Right.all.filter(accounts.hasRight).map(\.id).filter { ["invite", "moderate", "answer-pages", "manage-boards"].contains($0) }, [])
		select("Moderators", in: model, isGroup: true)
		XCTAssertEqual(accounts.draft.privileges, [.getUserInfo, .postNews, .download, .upload, .setTopic, .kickUsers, .banUsers])
		XCTAssertEqual(accounts.draft.rights.filter { $0.value != WCRightDerived }, ["moderate": WCRightGiven])
		XCTAssertTrue(accounts.hasRight(try XCTUnwrap(Right.all.first { $0.id == "answer-pages" })))

		// None, and one that somebody else has deleted.
		for isMissing in [false, true] {
			select("Members", in: model, isGroup: true)
			prompter.agreements = [.deleteAccount(name: "Members")]
			accounts.delete()
			config.newAccountsGroup = isMissing ? "gone" : ""
			XCTAssertTrue(model.save())
			XCTAssertEqual(lines("Members"), [])

			// All or nothing.
			let before = ["groups", "etc/wired.conf"].map(read), errors = prompter.errors.count

			chmod(path("etc"), 0o500)
			accounts.useMembersGroup()
			chmod(path("etc"), 0o700)
			XCTAssertEqual(prompter.errors.count, errors + 1)
			XCTAssertEqual(["groups", "etc/wired.conf"].map(read), before)

			accounts.useMembersGroup()
			XCTAssertEqual(lines("Members"), new)
			XCTAssertTrue(hasSetting("Members"))
			XCTAssertEqual(prompter.errors.count, errors + 1)
		}

		// One that is there already is only selected.
		select("Members", in: model, isGroup: true)
		accounts.draft.privileges = [.download]
		config.newAccountsGroup = ""
		XCTAssertTrue(model.save())

		let changed = read("groups")

		XCTAssertNotEqual(lines("Members"), new)
		accounts.useMembersGroup()
		XCTAssertEqual(read("groups"), changed)
		XCTAssertTrue(hasSetting("Members"))
		XCTAssertEqual(lines("Moderators"), moderators)
	}

	func testMembersGroupOfUnreadableFile() async throws {
		try WCInstaller.installDefaults()
		chmod(path("groups"), 0)

		let model = try await openModel()

		XCTAssertEqual(model.accounts.groupNames, [])
		XCTAssertEqual(prompter.errors.count, 1)
		model.accounts.useMembersGroup()
		XCTAssertEqual(prompter.errors.count, 2)
		XCTAssertEqual(model.accounts.groupNames, [])

		chmod(path("groups"), 0o600)
		model.accounts.useMembersGroup()
		XCTAssertEqual(prompter.errors.count, 2)
		XCTAssertEqual(model.accounts.groupNames, ["Members", "Moderators"])
	}

	/// Members must not lose their group because only a part of a change was saved.
	func testChangedGroupIsSavedAsAWhole() async throws {
		let model = try await openModel()
		let accounts = model.accounts
		let files = ["users", "groups", "etc/wired.conf"]

		accounts.add()
		accounts.draft.name = "crew"
		accounts.selectType(isGroup: true)
		model.config.newAccountsGroup = "crew"
		XCTAssertTrue(model.save())
		accounts.add()
		accounts.draft.name = "mira"
		accounts.selectGroup("crew")
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("users").contains("\nmira::crew:"))

		func change(_ file: String, _ action: () throws -> Void) throws {
			select("crew", in: model, isGroup: true)
			try action()
			try write(read(file) + (file == "etc/wired.conf" ? "# theirs\n" : "theirs:::1\n"), to: file)

			let contents = files.map(read)

			prompter.agreements = [.deleteAccount(name: "crew")]
			XCTAssertTrue(model.save(), "discarded")
			XCTAssertEqual(files.map(read), contents)
			XCTAssertEqual(model.config.newAccountsGroup, "crew")
			try write(read(file).replacingOccurrences(of: "# theirs\n", with: "").replacingOccurrences(of: "theirs:::1\n", with: ""), to: file)
			model.reload()
		}

		for file in files {
			try change(file) { accounts.draft.name = "friends" }
			try change(file) {
				prompter.agreements = [.deleteAccount(name: "crew")]
				accounts.delete()
			}
			try change(file) { accounts.selectType(isGroup: false) }
		}

		// Nor if one of them can't be written.
		select("crew", in: model, isGroup: true)
		accounts.draft.name = "friends"

		let before = files.map(read)

		chmod(path("etc"), 0o500)
		XCTAssertFalse(model.save())
		XCTAssertEqual(files.map(read), before)
		XCTAssertEqual(prompter.errors.count, 1)
		chmod(path("etc"), 0o700)
		accounts.draft.name = "crew"
		XCTAssertTrue(model.save())
		XCTAssertEqual(files.map(read), before)

		// Nor if the user does not enter a password that is needed.
		select("crew", in: model, isGroup: true)
		accounts.draft.name = "friends"
		select("mira", in: model)
		accounts.selectGroup("")
		accounts.draft.privileges = [.elevatePrivileges, .createAccounts, .editAccounts]

		let contents = files.map(read)

		if !model.save() {
			XCTAssertEqual(files.map(read), contents)
			prompter.passwords = ["secret", "secret"]
			XCTAssertTrue(model.save())
		}

		XCTAssertTrue(read("groups").contains("\nfriends:"))
		XCTAssertTrue(read("etc/wired.conf").contains("\nnew accounts group = friends\n"))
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
