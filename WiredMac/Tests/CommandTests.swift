import XCTest

@testable import WiredMacKit

final class CommandTests: XCTestCase {
	/// The command without its end, with "|" for the separator of arguments.
	private func encoded(_ command: Command) -> String {
		XCTAssertEqual(command.encoded.last, "\u{4}")

		return String(command.encoded.dropLast()).replacing("\u{1C}", with: "|")
	}

	func testCommands() {
		let commands: [(Command, String)] = [
			(.hello, "HELLO"),
			(.client(version: "Wired Client/1.0"), "CLIENT Wired Client/1.0"),
			(.nick("Mira"), "NICK Mira"),
			(.status(""), "STATUS "),
			(.icon(Data("hallo".utf8)), "ICON 0|aGFsbG8="),
			(.user("mira"), "USER mira"),
			(.pass(PasswordHash(password: "")), "PASS "),
			(.pass(PasswordHash(password: "secret")), "PASS e5e9fa1ba31ecd1ae84f75caaa474f3a663f05f4"),
			(.ping, "PING"),
			(.banner, "BANNER"),
			(.privileges, "PRIVILEGES"),
			(.who(1), "WHO 1"),
			(.say(1, "two\nlines"), "SAY 1|two\nlines"),
			(.me(1, "waves"), "ME 1|waves"),
			(.topic(1, "Friday"), "TOPIC 1|Friday"),
			(.privateChat, "PRIVCHAT"),
			(.invite(7, to: 9), "INVITE 7|9"),
			(.join(9), "JOIN 9"),
			(.decline(9), "DECLINE 9"),
			(.leave(9), "LEAVE 9"),
			(.message("psst", to: 7), "MSG 7|psst"),
			(.broadcast("all"), "BROADCAST all"),
			(.info(7), "INFO 7"),
			(.kick(7, reason: "spam"), "KICK 7|spam"),
			(.ban(7, reason: ""), "BAN 7|"),
			(.news, "NEWS"),
			(.postNews("new"), "POST new"),
			(.clearNews, "CLEARNEWS"),
			(.list(path: "/a b"), "LIST /a b"),
			(.listRecursively(path: "/"), "LISTRECURSIVE /"),
			(.stat(path: "/a"), "STAT /a"),
			(.search("a"), "SEARCH a"),
			(.createFolder(path: "/a"), "FOLDER /a"),
			(.setKind(.dropBox, path: "/a"), "TYPE /a|3"),
			(.setComment("good", path: "/a"), "COMMENT /a|good"),
			(.move(from: "/a", to: "/b"), "MOVE /a|/b"),
			(.delete(path: "/a"), "DELETE /a"),
			(.get(path: "/a", offset: .max), "GET /a|18446744073709551615"),
			(.put(path: "/a", size: 5, checksum: "abc"), "PUT /a|5|abc"),
			(.transfer(hash: "abc"), "TRANSFER abc"),
			(.users, "USERS"),
			(.groups, "GROUPS"),
			(.readUser("alex"), "READUSER alex"),
			(.readGroup("staff"), "READGROUP staff"),
			(.deleteUser("alex"), "DELETEUSER alex"),
			(.deleteGroup("staff"), "DELETEGROUP staff"),
			(.trackerCategories, "CATEGORIES"),
			(.trackerServers, "SERVERS"),
		]

		for (command, expected) in commands {
			XCTAssertEqual(encoded(command), expected)
		}
	}

	func testAccounts() {
		var privileges = Privileges()

		privileges.broadcast = true
		privileges.uploadSpeedLimit = 7

		let fields = "0|1|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|7|0|0|0"
		let user = UserAccount(name: "alex", password: PasswordHash(received: "hash"), group: "", privileges: privileges)
		let group = GroupAccount(name: "staff", privileges: privileges)

		XCTAssertEqual(encoded(.createUser(user)), "CREATEUSER alex|hash||\(fields)")
		XCTAssertEqual(encoded(.editUser(user)), "EDITUSER alex|hash||\(fields)")
		XCTAssertEqual(encoded(.createGroup(group)), "CREATEGROUP staff|\(fields)")
		XCTAssertEqual(encoded(.editGroup(group)), "EDITGROUP staff|\(fields)")
	}

	/// Pasted text can't begin another command or argument.
	func testSeparatorsInArguments() {
		XCTAssertEqual(encoded(.say(1, "a\u{4}DELETE /\u{1C}b\u{0}\u{4}\u{301}")), "SAY 1|aDELETE /b\u{301}")
	}
}
