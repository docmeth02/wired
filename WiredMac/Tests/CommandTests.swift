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
			(.deleteUser("alex", withEntries: true), "DELETEUSER alex|entries=1"),
			(.deleteGroup("staff"), "DELETEGROUP staff"),
			(.react(7, "👍", isAdded: true), "REACT 7|👍|1"),
			(.react(7, "👍", isAdded: false), "REACT 7|👍|0"),
			(.reactions(7), "REACTIONS 7"),
			(.trackerCategories, "CATEGORIES"),
			(.trackerServers, "SERVERS"),
		]

		for (command, expected) in commands {
			XCTAssertEqual(encoded(command), expected)
		}
	}

	/// What the client offers to servers for Wired 1.2 is in a field that others ignore.
	func testOffer() {
		XCTAssertEqual(encoded(.client(version: "Wired Classic/2.1", offer: Agreement.offer)), "CLIENT Wired Classic/2.1|x1 draft=1 rights=1 transfers=1 entries=1 change=2 style=1 account=2 page=1 boards=1 profile=1 files=1 pictures=1 settings=1 monitor=1 events=1")
	}

	func testBoardCommands() {
		func encoded(_ command: Command) -> String {
			String(command.encoded(with: 7).dropLast()).replacing("\u{1C}", with: "|").replacing("\u{1D}", with: "/").replacing("\u{1E}", with: ",")
		}

		let access = [AccountID(kind: .user, name: "zo\u{1D}e"): Board.Access(canRead: true, canReply: false), AccountID(kind: .group, name: "Crew"): Board.Access()]
		let commands: [(Command, String)] = [
			(.boards, "BOARDS"),
			(.createBoard("Bo\u{1D}ats", BoardChanges()), "CREATEBOARD Bo ats"),
			(.createBoard("Boats", BoardChanges(about: "", isBulletin: true, isClosed: false, position: 4)), "CREATEBOARD Boats|about=|position=4|bulletin=1|closed=0"),
			(.editBoard(3, BoardChanges(name: "Ships", isNews: false, access: access)), "EDITBOARD 3|name=Ships|news=0|access=user,zo e,1,,0/group,Crew,,,"),
			(.deleteBoard(3), "DELETEBOARD 3"),
			(.entries(.board(3), before: 9, limit: 50, sortedByLast: true), "ENTRIES b3|before=9|limit=50|sort=last"),
			(.topicStart(7), "ENTRIES t7|after=0|limit=1"),
			(.write(.board(3), FormattedText("Hi\nall"), title: "New\nboats"), "WRITE b3|Hi\nall|title=New boats"),
			(.write(.topic(7), FormattedText("Yes"), answering: 9), "WRITE t7|Yes|reply=9"),
			(.edit(7, FormattedText("Hi"), title: ""), "EDIT 7|Hi|title="),
			(.deleteEntry(7, withReplies: true), "DELETEENTRY 7|tree=1"),
			(.seen(.topic(7), 12), "SEEN t7|12"),
		]

		for (command, expected) in commands {
			XCTAssertEqual(encoded(command), "@7 " + expected)
		}
	}

	func testPictureCommands() {
		func encoded(_ command: Command) -> String {
			String(command.encoded(with: 7).dropLast()).replacing("\u{1C}", with: "|").replacing("\u{1D}", with: "/")
		}

		XCTAssertEqual(encoded(.attach(name: "Har\nbor.png", size: 1234)), "@7 ATTACH Har bor.png|1234")
		XCTAssertEqual(encoded(.picture(31)), "@7 PICTURE 31")
		XCTAssertEqual(encoded(.say(1, "", pictures: [31, 32])), "@7 SAY 1||pictures=31/32")
		XCTAssertEqual(encoded(.say(1, "Look", answering: 9, pictures: [31])), "@7 SAY 1|Look|reply=9|pictures=31")
		XCTAssertEqual(encoded(.message("Look", to: 8, pictures: [31])), "@7 MSG 8|Look|pictures=31")
		XCTAssertEqual(encoded(.write(.topic(7), "Look", answering: 9, pictures: [31, 32])), "@7 WRITE t7|Look|reply=9|pictures=31/32")
		// Without pictures, nothing is different.
		XCTAssertEqual(encoded(.message("Look", to: 8)), "@7 MSG 8|Look")
	}

	/// The rules of Wired 1.2 about control characters are different for texts, lines and paths.
	func testTaggedCommands() {
		func encoded(_ command: Command) -> String {
			XCTAssertEqual(command.encoded(with: 7).last, "\u{4}")

			return String(command.encoded(with: 7).dropLast()).replacing("\u{1C}", with: "|")
		}

		XCTAssertEqual(encoded(.news), "@7 NEWS")
		XCTAssertEqual(encoded(.pass(PasswordHash(password: ""))), "@7 PASS ")
		XCTAssertEqual(encoded(.list(path: "/a\u{7}\n b")), "@7 LIST /a\u{7}\n b")
		XCTAssertEqual(encoded(.setComment("one\r\ntwo\rthree\u{2028}four\tfive\u{2029}", path: "/a\r")), "@7 COMMENT /a\r|one\ntwo\nthree\nfour\tfive\n")
		XCTAssertEqual(encoded(.say(1, "a\u{0}b\u{4}c\u{1C}d\u{1D}e\u{1E}f\u{7F}g\u{85}h\r\r\n\n")), "@7 SAY 1|ab c d e f g h\n\n\n")
		XCTAssertEqual(encoded(.topic(1, "a\r\nb\tc\u{2028}d\ne")), "@7 TOPIC 1|a b c d e")
		XCTAssertEqual(encoded(.nick("\u{1F468}\u{200D}\u{1F469} é \u{202E}")), "@7 NICK \u{1F468}\u{200D}\u{1F469} é \u{202E}")

		// In Wired 1.1, only what would break the command is left out.
		XCTAssertEqual(self.encoded(.topic(1, "a\r\nb\u{1D}")), "TOPIC 1|a\r\nb\u{1D}")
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

		// Only what was changed is sent.
		let rights: RightChanges = [.moderate: .derived, .invite: .given, .pageSysop: .denied]

		XCTAssertEqual(encoded(.createUser(user, rights: rights)), "CREATEUSER alex|hash||\(fields)|rights=invite=1 page-sysop=0 moderate=")
		XCTAssertEqual(encoded(.editGroup(group, rights: [.manageBoards: .given])), "EDITGROUP staff|\(fields)|rights=manage-boards=1")
		XCTAssertEqual(encoded(.editGroup(group, rights: [.hideActivity: .given])), "EDITGROUP staff|\(fields)|rights=hide-activity=1")
	}

	func testJoining() {
		let (old, new) = (PasswordHash(received: "old"), PasswordHash(received: "new"))

		XCTAssertEqual(encoded(.register("zoe", new, code: nil)), "REGISTER zoe|new")
		XCTAssertEqual(encoded(.register("zoe", new, code: "K7QF2MZX4RTB3WNA")), "REGISTER zoe|new|code=K7QF2MZX4RTB3WNA")
		XCTAssertEqual(encoded(.register("zoe", new, code: nil, text: "one\ntwo=2")), "REGISTER zoe|new|text=one\ntwo=2")
		XCTAssertEqual(encoded(.applications), "APPLICATIONS")
		XCTAssertEqual(encoded(.decide(login: "zoe", isApproved: true)), "DECIDE zoe|1")
		XCTAssertEqual(encoded(.decide(login: "zoe", isApproved: false)), "DECIDE zoe|0")
		XCTAssertEqual(encoded(.changePassword(from: old, to: new)), "PASSWORD old|new")
		XCTAssertEqual(encoded(.codes), "CODES")
		XCTAssertEqual(encoded(.monitor), "MONITOR")
		XCTAssertEqual(encoded(.bans), "BANS")
		XCTAssertEqual(encoded(.liftBan(12)), "LIFTBAN 12")
		XCTAssertEqual(encoded(.events(EventFilter(), after: nil, before: nil, limit: 50)), "EVENTS limit=50")
		XCTAssertEqual(encoded(.events(EventFilter(group: .files, login: "mira", search: "a=b c"), after: 7, before: 90, limit: 200)),
			"EVENTS after=7|before=90|limit=200|group=files|login=mira|search=a=b c")
		XCTAssertEqual(encoded(.settings), "SETTINGS")
		XCTAssertEqual(encoded(.setSettings(["name": "A = B", "idle-time": "60", "banner": ""])), "SETSETTINGS banner=|idle-time=60|name=A = B")
		XCTAssertEqual(encoded(.createCode(expires: nil, note: "")), "CREATECODE")
		XCTAssertEqual(encoded(.createCode(expires: nil, note: "for b=c")), "CREATECODE note=for b=c")
		XCTAssertTrue(encoded(.createCode(expires: Date(timeIntervalSince1970: 0), note: "")).hasPrefix("CREATECODE expires=19"))
		XCTAssertEqual(encoded(.deleteCode(7)), "DELETECODE 7")
		XCTAssertEqual(encoded(.page("one\ntwo")), "PAGE one\ntwo")
		XCTAssertEqual(encoded(.pages), "PAGES")
		XCTAssertEqual(encoded(.deletePage(7)), "DELETEPAGE 7")
	}

	func testProfiles() throws {
		XCTAssertEqual(encoded(.connects(limit: 200)), "CONNECTS limit=200")
		XCTAssertEqual(encoded(.profile(login: "mira")), "PROFILE mira")

		let links = [ProfileLink(name: "My\npage", address: try XCTUnwrap(LinkAddress("https://example.org/"))),
			ProfileLink(name: "Harbor", address: try XCTUnwrap(LinkAddress("wired://example.org/")))]
		let changes = ProfileChanges(text: FormattedText(received: "Hello\nall", style: "bold:0,5"), image: Data([1, 2, 3]), links: links, isHidden: true)

		XCTAssertEqual(encoded(.setProfile(changes)), "SETPROFILE text=Hello\nall|style=bold:0,5|image=AQID|"
			+ "links=My page\u{1E}https://example.org/\u{1D}Harbor\u{1E}wired://example.org/|hidden=1")
		XCTAssertEqual(encoded(.setProfile(ProfileChanges(text: "", image: Data(), links: [], isHidden: false))), "SETPROFILE text=|image=|links=|hidden=0")
	}

	func testNewFiles() {
		let date = Date(timeIntervalSince1970: 0)

		XCTAssertEqual(encoded(.newFiles(since: date, before: nil, limit: 200)), "NEWFILES \(date.protocolString)|limit=200")
		XCTAssertEqual(encoded(.newFiles(since: date, before: 7, limit: 200)), "NEWFILES \(date.protocolString)|before=7|limit=200")
	}

	/// Pasted text can't begin another command or argument.
	func testSeparatorsInArguments() {
		XCTAssertEqual(encoded(.say(1, "a\u{4}DELETE /\u{1C}b\u{0}\u{4}\u{301}")), "SAY 1|aDELETE /b\u{301}")
	}
}
