import XCTest

@testable import WiredMacKit

final class MessageTests: XCTestCase {
	/// Parses a message, with "|" for the separator of fields.
	private func parse(_ string: String) -> ServerMessage? {
		ServerMessage(Data(string.replacing("|", with: "\u{1C}").utf8))
	}

	private func date(_ string: String) -> Date? {
		try? Date(string, strategy: .iso8601)
	}

	// MARK: - Splitting

	func testSplitting() {
		let long = String(repeating: "x", count: MessageSplitter.maximumLength - 4)
		let stream = Data("200 a\u{4}\u{4}300 é\u{4}301 \(long)\u{4}302 \(long)x\u{4}303 b\u{4}304".utf8)
		let expected = ["200 a", "", "300 é", "301 \(long)", "303 b"].map { Data($0.utf8) }

		for size in [1, 2, 3, 7, 1000, MessageSplitter.maximumLength, stream.count] {
			var splitter = MessageSplitter()
			var messages: [Data] = []

			for start in stride(from: 0, to: stream.count, by: size) {
				messages += splitter.append(stream[start..<min(start + size, stream.count)])
			}

			XCTAssertEqual(messages, expected, "parts of \(size) bytes")
			XCTAssertEqual(splitter.append(Data(" c\u{4}".utf8)), [Data("304 c".utf8)])
		}
	}

	// MARK: - Messages

	func testMessages() throws {
		XCTAssertEqual(parse("201 7"), .loggedIn(7))
		XCTAssertEqual(parse("202 Pong"), .pong)
		XCTAssertEqual(parse("203 aGFsbG8="), .banner(Data("hallo".utf8)))
		XCTAssertEqual(parse("300 1|7|two\nlines"), .chat(1, from: 7, text: "two\nlines"))
		XCTAssertEqual(parse("301 1|7|waves"), .action(1, from: 7, text: "waves"))
		XCTAssertEqual(parse("303 1|7"), .userLeft(1, 7))
		XCTAssertEqual(parse("305 7|psst"), .message(from: 7, text: "psst"))
		XCTAssertEqual(parse("306 7|8|spam"), .userKicked(7, by: 8, reason: "spam"))
		XCTAssertEqual(parse("307 7|8|"), .userBanned(7, by: 8, reason: ""))
		XCTAssertEqual(parse("309 7|all"), .broadcast(from: 7, text: "all"))
		XCTAssertEqual(parse("311 1"), .usersCompleted(1))
		XCTAssertEqual(parse("321 Done"), .newsCompleted)
		XCTAssertEqual(parse("330 9"), .privateChatCreated(9))
		XCTAssertEqual(parse("331 9|7"), .privateChatInvitation(9, from: 7))
		XCTAssertEqual(parse("332 9|7"), .privateChatDeclined(9, by: 7))
		XCTAssertEqual(parse("340 7|"), .userIconChanged(7, nil))
		XCTAssertEqual(parse("400 /a|5|hash"), .transferReady(path: "/a", offset: 5, hash: "hash"))
		XCTAssertEqual(parse("401 /a|2"), .transferQueued(path: "/a", position: 2))
		XCTAssertEqual(parse("411 /|1000"), .filesCompleted(path: "/", available: 1000))
		XCTAssertEqual(parse("411 /"), .filesCompleted(path: "/", available: nil))
		XCTAssertEqual(parse("421 Done"), .searchCompleted)
		XCTAssertEqual(parse("610 alex"), .userAccountName("alex"))
		XCTAssertEqual(parse("611 Done"), .userAccountsCompleted)
		XCTAssertEqual(parse("620 staff"), .groupAccountName("staff"))
		XCTAssertEqual(parse("621 Done"), .groupAccountsCompleted)
		XCTAssertEqual(parse("710 Music"), .trackerCategory("Music"))
		XCTAssertEqual(parse("711 Done"), .trackerCategoriesCompleted)
		XCTAssertEqual(parse("721 Done"), .trackedServersCompleted)
	}

	func testJoining() throws {
		XCTAssertEqual(parse("305 7|help|page=1"), .message(from: 7, text: "help", isPage: true))
		XCTAssertEqual(parse("305 7|help|page=1|id=12"), .message(from: 7, text: "help", isPage: true, pageID: 12))
		XCTAssertEqual(parse("305 7|help|page=0"), .message(from: 7, text: "help"))

		guard case .storedPage(let page) = parse("380 3|2026-01-02T03:04:05+01:00|Zoe|zoe|one\ntwo|member=1|later") else { return XCTFail("no page") }

		XCTAssertEqual(page.id, 3)
		XCTAssertEqual(page.date, date("2026-01-02T02:04:05Z"))
		XCTAssertEqual([page.nick, page.login, page.text], ["Zoe", "zoe", "one\ntwo"])
		XCTAssertEqual(page.isMember, true)

		let times = "2026-01-02T03:04:05+01:00|2026-01-09T03:04:05+01:00"

		guard case .invitationCode(let code) = parse("630 4|alex|\(times)|note=for a=b|code=k7qf2mzx4rtb3wna") else { return XCTFail("no code") }

		XCTAssertEqual(code.id, 4)
		XCTAssertEqual([code.creator, code.note, code.code], ["alex", "for a=b", "K7QF2MZX4RTB3WNA"])
		XCTAssertEqual(code.expires.timeIntervalSince(code.created), 7 * 24 * 3600)

		guard case .setting(let setting) = parse("650 quiet-hours|22-6|default=|fixed=1|later=2") else { return XCTFail("no setting") }

		XCTAssertEqual([setting.name, setting.value], ["quiet-hours", "22-6"])
		XCTAssertNil(setting.key)
		XCTAssertTrue(setting.isFixed)

		guard case .settingChanged(let changed) = parse("651 idle-time|600|default=600") else { return XCTFail("no setting") }

		XCTAssertEqual(changed.key, .idleTime)
		XCTAssertFalse(changed.isFixed)
		XCTAssertNil(parse("650 |x"))

		guard case .invitationCode(let listed) = parse("630 4|alex|\(times)") else { return XCTFail("no code") }

		XCTAssertEqual(listed.note, "")
		XCTAssertNil(listed.code)

		guard case .storedPage(let long) = parse("380 3|2026-01-02T03:04:05+01:00|Zoe|zoe|" + String(repeating: "x", count: 20_000)) else { return XCTFail("no page") }

		XCTAssertEqual(long.text.count, 10_000)

		for message in ["380 0|2026-01-02T03:04:05+01:00|Zoe|zoe|a", "380 3||Zoe|zoe|a", "630 x|alex|\(times)", "630 4|alex"] {
			XCTAssertNil(parse(message), message)
		}
	}

	/// Codes can be typed as people write them down.
	func testInvitationCode() {
		XCTAssertEqual(InvitationCode.normalized(" k7qf-2mzx 4rtb\n3wna "), "K7QF2MZX4RTB3WNA")
		XCTAssertEqual(InvitationCode.grouped("K7QF2MZX4RTB3WNA"), "K7QF 2MZX 4RTB 3WNA")

		for code in ["", "K7QF2MZX4RTB3WN", "K7QF2MZX4RTB3WNA2", "K7QF2MZX4RTB3WN1", "K7QF2MZX4RTB3WNÄ"] {
			XCTAssertNil(InvitationCode.normalized(code), code)
		}
	}

	func testRightsOfAccounts() {
		let flags = Array(repeating: "0", count: 23).joined(separator: "|")

		guard case .userAccount(let user) = parse("600 zoe|hash|staff|\(flags)|rights=invite=1 later=1 moderate=0|effective=invite read-latest later|inviter=alex") else {
			return XCTFail("no account")
		}

		XCTAssertEqual(user.rights, AccountRights(settings: [.invite: true, .moderate: false], effective: [.invite, .readLatest]))
		XCTAssertEqual(user.inviter, "alex")

		guard case .groupAccount(let group) = parse("601 staff|\(flags)|rights=|effective="), case .groupAccount(let old) = parse("601 staff|\(flags)") else {
			return XCTFail("no group")
		}

		XCTAssertEqual(group.rights, AccountRights(settings: [:], effective: []))
		XCTAssertNil(old.rights)
	}

	func testServerInfo() throws {
		guard case .serverInfo(let info) = parse("200 Wired/1.4|1.1|Harbor|By the sea|2026-01-02T03:04:05+01:00|3|4") else {
			return XCTFail("no server info")
		}

		XCTAssertEqual(info.version, "Wired/1.4")
		XCTAssertEqual(info.protocolVersion, 1.1)
		XCTAssertEqual(info.name, "Harbor")
		XCTAssertEqual(info.description, "By the sea")
		XCTAssertEqual(info.started, date("2026-01-02T02:04:05Z"))
		XCTAssertEqual(info.fileCount, 3)
		XCTAssertEqual(info.fileSize, 4)
	}

	/// Only the servers of this project give nothing but "Wired" as their name.
	func testNameOfServerSoftware() {
		for (version, description) in [("Wired/2.1 (macOS; 27.0; arm64) (OpenSSL 3.5.0)", "Wired Classic 2.1"), ("Wired/1.4", "Wired Classic 1.4"), ("Wired", "Wired Classic"),
			("Wired Client/1.5 (Mac OS X)", "Wired Client 1.5"), ("Wired Server/2.0/b (x)", "Wired Server 2.0/b"), ("wired/1.0", "wired 1.0"), ("Other", "Other"), ("", "")] {
			guard case .serverInfo(let info) = parse("200 \(version)|1.1|Harbor") else { return XCTFail(version) }

			XCTAssertEqual(info.softwareDescription, description)
		}
	}

	/// The login must not depend on fields that an old or strange server leaves out.
	func testIncompleteServerInfo() {
		for string in ["200 ", "200 a|nan|b", "200 a|inf|b||yesterday|-1|99999999999999999999999"] {
			guard case .serverInfo(let info) = parse(string) else { return XCTFail(string) }

			XCTAssertEqual(info.protocolVersion, 1.0)
			XCTAssertNil(info.started)
			XCTAssertNil(info.fileCount)
			XCTAssertNil(info.fileSize)
		}
	}

	func testUsers() throws {
		let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"

		guard case .userJoined(1, let user) = parse("302 1|7|0|1|0|Mira|mira|192.0.2.1|host|Hi|\(pixel)") else {
			return XCTFail("no user")
		}

		XCTAssertEqual(user.id, 7)
		XCTAssertFalse(user.isIdle)
		XCTAssertTrue(user.isAdmin)
		XCTAssertEqual([user.nick, user.login, user.address, user.host, user.status], ["Mira", "mira", "192.0.2.1", "host", "Hi"])
		XCTAssertEqual(user.icon?.image.width, 1)

		// This is not a picture.
		guard case .user(1, let other) = parse("310 1|7|0|1|0|Mira|mira|192.0.2.1|host|Hi|aGFsbG8=") else { return XCTFail("no user") }

		XCTAssertEqual(other.nick, "Mira")
		XCTAssertNil(other.icon)

		// Protocol 1.0 has neither status nor image.
		guard case .user(1, let old) = parse("310 1|7|1|0|0|Mira|mira|192.0.2.1|host") else { return XCTFail("no user") }

		XCTAssertEqual(old.status, "")
		XCTAssertNil(old.icon)

		guard case .userChanged(let change) = parse("304 7|1|0|0|Mira|Away") else { return XCTFail("no change") }

		XCTAssertEqual([change.nick, change.status], ["Mira", "Away"])
		XCTAssertTrue(change.isIdle)
	}

	func testUserInfo() throws {
		let transfers = "/a\u{1E}1\u{1E}2\u{1E}3\u{1D}/broken\u{1E}x\u{1E}2\u{1E}3\u{1D}/b\u{1E}4\u{1E}5\u{1E}6"
		let message = "308 7|0|1|0|Mira|mira|192.0.2.1|host|Wired|AES|256|2026-01-02T03:04:05+00:00||\(transfers)||Hi|"

		guard case .userInfo(let info) = parse(message) else { return XCTFail("no user info") }

		XCTAssertEqual(info.clientVersion, "Wired")
		XCTAssertEqual(info.cipherBits, 256)
		XCTAssertEqual(info.loginDate, date("2026-01-02T03:04:05Z"))
		XCTAssertNil(info.idleDate)
		XCTAssertEqual(info.downloads, [
			UserInfo.Transfer(path: "/a", transferred: 1, size: 2, speed: 3),
			UserInfo.Transfer(path: "/b", transferred: 4, size: 5, speed: 6),
		])
		XCTAssertEqual(info.uploads, [])
		XCTAssertEqual(info.status, "Hi")
	}

	func testTopicAndNews() {
		guard case .topic(1, let topic) = parse("341 1|Mira|mira|192.0.2.1|2026-01-02T03:04:05+00:00|Friday") else {
			return XCTFail("no topic")
		}

		XCTAssertEqual(topic.nick, "Mira")
		XCTAssertEqual(topic.text, "Friday")
		XCTAssertNotNil(topic.date)

		guard case .news(let post) = parse("320 Mira|2026-01-02T03:04:05+00:00|one\ntwo") else { return XCTFail("no news") }

		XCTAssertEqual(post.text, "one\ntwo")
		XCTAssertEqual(parse("322 Mira|2026-01-02T03:04:05+00:00|one\ntwo"), .newsPosted(post))
	}

	func testFiles() {
		let fields = "/a b/c|0|18446744073709551615|2026-01-02T03:04:05+00:00|2026-01-02T03:04:05+00:00"

		guard case .file(let file) = parse("410 \(fields)") else { return XCTFail("no file") }

		XCTAssertEqual(file.path, "/a b/c")
		XCTAssertEqual(file.kind, .file)
		XCTAssertEqual(file.size, .max)
		XCTAssertEqual(parse("420 \(fields)"), .foundFile(file))
		XCTAssertEqual(parse("402 \(fields)|abc|good"), .fileInfo(file, checksum: "abc", comment: "good"))
	}

	func testAccounts() throws {
		var privileges = Privileges()

		privileges.getUserInfo = true
		privileges.cannotBeKicked = true
		privileges.downloadSpeedLimit = 1000
		privileges.uploadLimit = 2
		privileges.setTopic = true

		let fields = "1|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|1|1000|0|0|2|1"

		XCTAssertEqual(parse("602 \(fields)"), .privileges(privileges))
		XCTAssertEqual(parse("600 alex|hash|staff|\(fields)"), .userAccount(UserAccount(name: "alex",
			password: PasswordHash(received: "hash"), group: "staff", privileges: privileges)))
		XCTAssertEqual(parse("601 staff|\(fields)"), .groupAccount(GroupAccount(name: "staff", privileges: privileges)))
		XCTAssertEqual(privileges.arguments.joined(separator: "|"), fields)
		XCTAssertEqual(parse("602 "), .privileges(Privileges()))
		XCTAssertNil(parse("602 0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|0|99999999999|0|0|0|0"), "must not turn into unlimited")
	}

	func testTrackedServer() {
		guard case .trackedServer(let server) = parse("720 Chat|wired://192.0.2.1/|Harbor|3|-1|1|0|5|6|By the sea") else {
			return XCTFail("no server")
		}

		XCTAssertEqual([server.category, server.url, server.name, server.description],
			["Chat", "wired://192.0.2.1/", "Harbor", "By the sea"])
		XCTAssertEqual(server.userCount, 3)
		XCTAssertNil(server.speed)
		XCTAssertTrue(server.allowsGuests)
		XCTAssertFalse(server.allowsDownloads)
	}

	func testErrors() {
		XCTAssertEqual(parse("516 Permission Denied"), .error(ServerError(code: .permissionDenied, text: "Permission Denied")))
		XCTAssertEqual(parse("599 New"), .error(ServerError(code: nil, text: "New")))
	}

	// MARK: - Hostile input

	func testMalformedMessages() {
		for string in ["", "2", "200", "20 a", "2000 a", "-20 a", "٢٠٠ a", "200\ta", " 200 a", "999 a", "100 a", "000 ",
			"201 ", "201 x", "201 -1", "201 4294967296", "201 99999999999999999999999999", "201 7.5",
			"300 ", "300 1", "300 x|7|a", "302 1", "302 |7", "303 1|", "304 ", "308 x", "331 1", "341 x|a",
			"410 /a", "410 |0|1", "410 /a|4|1", "410 /a|0|-1", "410 /a|0|18446744073709551616", "410 /\(String(repeating: "a", count: 4096))|0|1", "400 /a|x|hash"] {
			XCTAssertNil(parse(string), string)
		}
	}

	func testAdditionalFields() {
		XCTAssertEqual(parse("303 1|7|and|more"), .userLeft(1, 7))
		XCTAssertEqual(parse("300 1|7|a" + String(repeating: "|", count: 100_000)), .chat(1, from: 7, text: "a"))
	}

	// MARK: - Wired 1.2

	func testAttributes() throws {
		let attributes = Attributes(["a=1", "nothing", "", "=x", "b==c=d", "a=2", "empty=", "accent=\u{301}", "yes=1", "no=0"])

		XCTAssertEqual(attributes["a"], "1")
		XCTAssertEqual(attributes["b"], "=c=d")
		XCTAssertEqual(attributes["empty"], "")
		XCTAssertEqual(attributes["accent"], "\u{301}")
		XCTAssertNil(attributes["nothing"])
		XCTAssertEqual(attributes.flag("yes"), true)
		XCTAssertEqual(attributes.flag("no"), false)
		XCTAssertNil(attributes.flag("empty"))
		XCTAssertEqual(attributes.number("a"), 1)
		XCTAssertNil(attributes.number("b") as Int?)
	}

	func testMembers() throws {
		func user(_ attributes: String) throws -> User {
			guard case .user(1, let user) = parse("310 1|9|0|0|0|Mira|mira|||Reading|\(attributes)") else { throw MalformedMessage() }

			return user
		}

		let member = try user("|member=1|extended=0")

		XCTAssertEqual(member.nick, "Mira")
		XCTAssertEqual(member.address, "")
		XCTAssertEqual(member.isMember, true)
		XCTAssertEqual(member.isExtended, false)
		XCTAssertEqual(try user("|later|unknown=x|extended=1|member=0|member=1").isMember, false)
		XCTAssertEqual(try user("|later|unknown=x|extended=1|member=0").isExtended, true)
		XCTAssertNil(try user("").isMember)
		XCTAssertNil(try user("|member=yes").isMember)
		// This is the picture.
		XCTAssertNil(try user("member=1").isMember)
	}

	/// A server can hide addresses.
	func testAddresses() throws {
		for (fields, expected) in [("|", nil), ("10.0.0.1|", "10.0.0.1"), ("10.0.0.1|10.0.0.1", "10.0.0.1"), ("10.0.0.1|zoo.example", "10.0.0.1 (zoo.example)"),
			("|zoo.example", "zoo.example")] as [(String, String?)] {
			guard case .userInfo(let info) = parse("308 9|0|0|0|Mira|mira|\(fields)|Wired Classic/2.1") else { return XCTFail(fields) }

			XCTAssertEqual(info.addressDescription, expected, fields)
		}
	}

	func testPictures() throws {
		func parse(_ string: String) -> ServerMessage? {
			self.parse(string.replacing("/", with: "\u{1D}").replacing(",", with: "\u{1E}").replacing("\\", with: "/"))
		}

		func pictures(_ attribute: String) -> [WiredMacKit.Picture] {
			guard case .chat(1, from: 9, let text, _, let pictures) = parse("300 1|9||pictures=\(attribute)") else {
				XCTFail(attribute)

				return []
			}

			XCTAssertTrue(text.isEmpty)

			return pictures
		}

		let found = pictures("31,png,1234,Harbor.png,\\Attachments\\31 Harbor.png,640,480/32,gif,99,Buoy.gif,,60,40,new,parts")

		XCTAssertEqual(found.map(\.id), [31, 32])
		XCTAssertEqual(found.map(\.kind), [.png, .gif])
		XCTAssertEqual(found.map(\.size), [1234, 99])
		XCTAssertEqual(found.map(\.name), ["Harbor.png", "Buoy.gif"])
		XCTAssertEqual(found.map(\.path), ["/Attachments/31 Harbor.png", ""])
		XCTAssertEqual(found.map(\.dimensions), [PictureDimensions(width: 640, height: 480), PictureDimensions(width: 60, height: 40)])

		// What can't be true is left out, and what is only strange is shown as something that can't be loaded.
		XCTAssertEqual(pictures("/,,/0,png,1,a,,1,1/-1,png,1,a,,1,1/x,png,1,a,,1,1/31,png,-1,a,,1,1/31,png,99999999999999999999,a,,1,1/31,png,1,a,1,1"), [])
		XCTAssertNil(pictures("31,svg,1,a,,1,1").first?.kind)

		for sides in ["0,1", "-1,1", "x,", "16385,1", "16384,16384", "4294967295,4294967295", "99999999999999999999,1"] {
			XCTAssertEqual(pictures("31,png,1,a,,\(sides)").map(\.dimensions.isAllowed), [false], sides)
		}

		// Neither the same one twice nor more than any server allows.
		XCTAssertEqual(pictures("31,png,1,a,,1,1/31,gif,1,b,,1,1").map(\.name), ["a"])
		XCTAssertEqual(pictures((1...1000).map { "\($0),png,1,a,,1,1" }.joined(separator: "/")).count, 16)
		XCTAssertEqual(pictures("31,png,1,a\u{202E}gnp,,1,1").first?.name.contains("\u{202E}"), false)

		guard case .message(from: 9, _, _, _, _, let sent) = parse("305 9|Look|pictures=31,png,1,a,,1,1") else { return XCTFail("no message") }

		XCTAssertEqual(sent.map(\.id), [31])
		XCTAssertEqual(parse("403 31|hash"), .pictureReady(31, hash: "hash"))
		XCTAssertEqual(parse("404 31|0"), .pictureReceived(31, nil))

		guard case .pictureReceived(31, let error?) = parse("404 31|542") else { return XCTFail("no error") }

		XCTAssertEqual(error.code, .contentRefused)

		for message in ["403 x|hash", "403 |", "404 x|0"] {
			if case .pictureReady = parse(message) { XCTFail(message) }
			if case .pictureReceived = parse(message) { XCTFail(message) }
		}
	}

	/// What a server for Wired 1.2 adds to messages, and what it sends about stored entries.
	func testEntries() throws {
		let date = "2026-01-02T03:04:05+00:00"
		let stamp = Stamp(entryID: 7, date: Date(protocolString: date))

		XCTAssertNotNil(stamp.date)
		XCTAssertEqual(parse("300 1|9|hi|id=7|time=\(date)|later=1"), .chat(1, from: 9, text: "hi", stamp: stamp))
		XCTAssertEqual(parse("301 1|9|waves|id=7|time=\(date)"), .action(1, from: 9, text: "waves", stamp: stamp))
		XCTAssertEqual(parse("300 1|9|hi|id=0|time=x"), .chat(1, from: 9, text: "hi"))
		XCTAssertEqual(parse("305 9|hi|time=\(date)"), .message(from: 9, text: "hi", date: stamp.date))
		XCTAssertEqual(parse("211 7|0|more=1"), .commandEnded(7, nil, hasMore: true))

		let privileges = Array(repeating: "0", count: 23).joined(separator: "|")

		XCTAssertEqual(parse("602 \(privileges)|effective=later read-history"), .privileges(Privileges(), [.readHistory]))
		XCTAssertEqual(parse("602 \(privileges)"), .privileges(Privileges()))

		guard case .entry(let entry) = parse("350 c1|7|me|\(date)|Mira|mira|waves|member=1|edited=\(date)|later=1") else { return XCTFail("no entry") }

		XCTAssertEqual(entry.place, .chat(1))
		XCTAssertEqual(entry.id, 7)
		XCTAssertEqual(entry.kind, .action)
		XCTAssertEqual(entry.date, stamp.date)
		XCTAssertEqual([entry.nick, entry.login, entry.text.string], ["Mira", "mira", "waves"])
		XCTAssertEqual(entry.isMember, true)
		XCTAssertTrue(entry.isEdited)
		XCTAssertFalse(entry.isDeleted)
		XCTAssertEqual(parse("353 c1|7|me|\(date)|Mira|mira|waves|member=1|edited=\(date)"), .entryChanged(entry))
		XCTAssertEqual(parse("354 c1|7"), .entryRemoved(.chat(1), 7))

		// Emoji that are none are left out, like those that come twice.
		guard case .entry(let popular) = parse("350 c1|7|say|\(date)|Mira|mira|hi|reactions=👍🏽:2:1 lol:3 ❤️:1 👍🏽:9 ❤:4 🇩🇪:4 👨‍👩‍👧:12 👍👍:1 1️⃣:1 1:2 🎉:0 🎉:x 🇩:3 🏴󠁧󠁢󠁳󠁣󠁴󠁿:1:later x") else {
			return XCTFail("no entry")
		}

		XCTAssertEqual(popular.reactions.map { "\($0.emoji) \($0.count) \($0.isOwn)" },
			["👍🏽 2 true", "❤️ 1 false", "❤ 4 false", "🇩🇪 4 false", "👨‍👩‍👧 12 false", "1️⃣ 1 false", "🏴󠁧󠁢󠁳󠁣󠁴󠁿 1 false"])

		for emoji in ["\u{2764}", "\u{263A}\u{FE0F}", "\u{1F44B}\u{1F3FD}", "\u{1F1E9}\u{1F1EA}", "#\u{20E3}", "*\u{FE0F}\u{20E3}", "\u{1F469}\u{1F3FD}\u{200D}\u{1F680}",
			"\u{2764}\u{FE0F}\u{200D}\u{1F525}", "\u{1F3F4}", "\u{1F3F4}\u{200D}\u{2620}\u{FE0F}", "\u{1FAFF}", "\u{1FAFF}\u{1F3FD}"] {
			XCTAssertTrue(Reaction.isValid(emoji), emoji)
		}

		for text in ["", "a", "1", "1\u{FE0F}", "\u{1F3FD}", "\u{1F600}\u{1F3FD}", "\u{1F600}\u{FE0E}", "\u{1F600}\u{1F600}", "\u{1F1E9}", "\u{200D}", "\u{1F600}\u{200D}",
			"\u{1F600}\u{0301}", "\u{1F600}a", " \u{1F600}", "\u{1F3F4}\u{E007F}", "\u{1F3F4}\u{E0067}", String(repeating: "\u{1F468}\u{200D}", count: 10) + "\u{1F468}"] {
			XCTAssertFalse(Reaction.isValid(text), text)
		}

		guard case .reactionChanged(let change) = parse("355 7|👍|1|Mira|mira|3|later=1") else { return XCTFail("no change") }

		XCTAssertEqual([change.emoji, change.nick, change.login], ["👍", "Mira", "mira"])
		XCTAssertEqual([Int(change.entryID), change.count], [7, 3])
		XCTAssertTrue(change.isAdded)
		XCTAssertEqual(parse("356 c1|7|3"), .readMarker(.chat(1), 7, unreadCount: 3))
		XCTAssertEqual(parse("357 c1"), .entriesOutdated(.chat(1)))

		for text in ["350 c1|7|later|\(date)|Mira|mira|x", "350 c1|0|say|\(date)|Mira|mira|x", "350 c1|7|say|x|Mira|mira|x",
			"350 x1|7|say|\(date)|Mira|mira|x", "354 c1", "355 7|x|1|Mira|mira|1", "355 7|👍|1|Mira|mira", "355 0|👍|1|Mira|mira|1", "356 c1|7", "357 x", "357 "] {
			XCTAssertNil(parse(text), text)
		}
	}

	func testProfiles() throws {
		let date = "2026-10-05T12:00:00+02:00"

		guard case .connect(let connect) = parse("370 \(date)|Mira|mira|member=1|later=1") else { return XCTFail("no login") }

		XCTAssertEqual(connect.date, self.date(date))
		XCTAssertEqual([connect.nick, connect.login], ["Mira", "mira"])
		XCTAssertEqual(connect.isMember, true)

		let links = ["Page\u{1E}https://example.org/", "Bad\u{1E}javascript:x", "\u{1E}https://example.org/a", "no address", "4\u{1E}https://example.org/4", "5\u{1E}https://example.org/5"]

		guard case .profile(let profile) = parse("371 mira|text=Hello|style=bold:0,5|image=AQID|links=\(links.joined(separator: "\u{1D}"))|since=\(date)|hidden=0|later=1") else {
			return XCTFail("no profile")
		}

		XCTAssertEqual(profile.login, "mira")
		XCTAssertEqual(profile.text, FormattedText(received: "Hello", style: "bold:0,5"))
		XCTAssertEqual(profile.image, Data([1, 2, 3]))
		XCTAssertEqual(profile.links.map(\.name), ["Page", "https://example.org/a", "4"])
		XCTAssertEqual(profile.since, self.date(date))
		XCTAssertNil(profile.seen)
		XCTAssertEqual(profile.isHidden, false)

		guard case .profile(let odd) = parse("371 mira|text=\(String(repeating: "x", count: 9000))|image=???|links=|since=x|hidden=2") else { return XCTFail("no profile") }

		XCTAssertEqual(odd.text.string.count, 8192)
		XCTAssertNil(odd.image)
		XCTAssertEqual(odd.links, [])
		XCTAssertNil(odd.since)
		XCTAssertNil(odd.isHidden)

		for text in ["370 x|Mira|mira", "370 ", "371 "] {
			XCTAssertNil(parse(text), text)
		}
	}

	func testApplications() throws {
		let date = "2026-10-05T12:00:00+02:00"

		XCTAssertEqual(parse("211 7|0|waiting=1"), .commandEnded(7, nil, isWaiting: true))
		XCTAssertEqual(parse("211 7|0|waiting=0"), .commandEnded(7, nil))

		guard case .application(let application) = parse("640 zoe|\(date)|one\ntwo|ip=127.0.0.1|later=1") else { return XCTFail("no application") }

		XCTAssertEqual([application.login, application.text, application.address], ["zoe", "one\ntwo", "127.0.0.1"])
		XCTAssertEqual(application.date, self.date(date))

		guard case .applicationAdded(let added) = parse("641 zoe|\(date)|") else { return XCTFail("no application") }

		XCTAssertEqual(added.text, "")
		XCTAssertNil(added.address)

		for text in ["640 |\(date)|x", "640 zoe|x|x", "641 zoe"] {
			XCTAssertNil(parse(text), text)
		}
	}

	func testNewFiles() throws {
		let date = "2026-10-05T12:00:00+02:00"

		XCTAssertEqual(parse("201 7|last=\(date)|later"), .loggedIn(7, lastVisit: self.date(date)))
		XCTAssertEqual(parse("201 7"), .loggedIn(7))

		guard case .newFile(let file) = parse("420 /a|0|5|\(date)|\(date)|id=9|found=\(date)|later=1") else { return XCTFail("no file") }

		XCTAssertEqual(file.number, 9)
		XCTAssertEqual(file.found, self.date(date))
		XCTAssertEqual(file.file.path, "/a")

		// The results of a search have no number.
		guard case .foundFile = parse("420 /a|0|5|\(date)|\(date)") else { return XCTFail("no result") }
	}

	func testBoardEntries() throws {
		let date = "2026-01-02T03:04:05+00:00"
		let fields = "b3|7|post|\(date)|Mira|mira|Hi|member=1|title=Boats|replies=2|last=12"

		guard case .entry(let topic) = parse("350 \(fields)|unread=1") else { return XCTFail("no topic") }

		XCTAssertEqual(topic.place, .board(3))
		XCTAssertEqual(topic.kind, .post)
		XCTAssertEqual(topic.title, "Boats")
		XCTAssertEqual(topic.topicState, TopicState(replyCount: 2, lastEntry: 12))
		XCTAssertEqual(topic.unreadCount, 1)

		guard case .entryAdded(let reply) = parse("352 t7|12|post|\(date)|Zoe|guest|Yes|reply=7") else { return XCTFail("no reply") }

		XCTAssertEqual(reply.place, .topic(7))
		XCTAssertEqual(reply.answeredEntry, 7)
		XCTAssertNil(reply.topicState)
		XCTAssertEqual(reply.title, "")

		guard case .entryChanged(let placeholder) = parse("353 b3|7|post|\(date)||||deleted=1|replies=0") else { return XCTFail("no placeholder") }

		XCTAssertTrue(placeholder.isDeleted)
		XCTAssertEqual(placeholder.topicState, TopicState(replyCount: 0, lastEntry: nil))
		XCTAssertEqual(parse("354 t7|12|replies=1|last=9"), .entryRemoved(.topic(7), 12, TopicState(replyCount: 1, lastEntry: 9)))
		XCTAssertEqual(parse("354 b3|7"), .entryRemoved(.board(3), 7))
		XCTAssertEqual(parse("356 t7|12|0"), .readMarker(.topic(7), 12, unreadCount: 0))
		XCTAssertEqual(parse("357 b3"), .entriesOutdated(.board(3)))
	}

	func testBoards() throws {
		guard case .board(let board) = parse("360 3|Boats|about=Sails|bulletin=1|news=1|write=1|position=4|topics=2|last=12|unread=5|later=1") else {
			return XCTFail("no board")
		}

		XCTAssertEqual([board.name, board.about], ["Boats", "Sails"])
		XCTAssertEqual([board.isBulletin, board.isNews, board.canStartTopics, board.canReply, board.isClosed], [true, true, true, false, false])
		XCTAssertEqual([board.position, board.topicCount, board.unreadCount], [4, 2, 5])
		XCTAssertEqual(board.lastEntry, 12)
		XCTAssertNil(board.access)

		let access = "group\u{1E}Crew\u{1E}1\u{1E}1\u{1E}1\u{1D}user\u{1E}zoe\u{1E}1\u{1E}\u{1E}0\u{1D}later\u{1E}x\u{1E}1\u{1E}1\u{1E}1\u{1D}user\u{1E}x"

		guard case .boardChanged(let changed) = parse("361 3|Boats|closed=1|access=\(access)") else { return XCTFail("no board") }

		XCTAssertTrue(changed.isClosed)
		XCTAssertEqual(changed.access, [AccountID(kind: .group, name: "Crew"): Board.Access(canRead: true, canStartTopics: true, canReply: true),
			AccountID(kind: .user, name: "zoe"): Board.Access(canRead: true, canReply: false)])
		XCTAssertEqual(parse("362 3"), .boardRemoved(3))

		guard case .board(let open) = parse("360 3||access=") else { return XCTFail("no board") }

		XCTAssertEqual(open.access, [:])

		for text in ["360 0|x", "360 x|x", "361 ", "362 x"] {
			XCTAssertNil(parse(text), text)
		}
	}

	func testResults() {
		XCTAssertEqual(parse("211 7|0"), .commandEnded(7, nil))
		XCTAssertEqual(parse("211 7|0|id=5|later"), .commandEnded(7, nil, created: 5))
		XCTAssertEqual(parse("211 7|0|stored=1|active=0"), .commandEnded(7, nil, delivery: PageDelivery(isStored: true, isActive: false)))
		XCTAssertEqual(parse("211 7|0|stored=0|active=1"), .commandEnded(7, nil, delivery: PageDelivery(isStored: false, isActive: true)))
		XCTAssertEqual(parse("211 7|516"), .commandEnded(7, ServerError(code: .permissionDenied, text: "")))
		XCTAssertEqual(parse("211 7|541|retry=90"), .commandEnded(7, ServerError(code: .tooManyRequests, text: "", retryDelay: 90)))

		guard case .commandEnded(7, let error?, _, _, _, _, _) = parse("211 7|540|setting=new-accounts-group|file=writable") else { return XCTFail("no error") }

		XCTAssertEqual(error, ServerError(code: .notFound, text: "", setting: "new-accounts-group", file: .writable))
		XCTAssertEqual(AnswerSummary(Attributes(["file=changed"]))?.file, .changed)
		XCTAssertNil(AnswerSummary(Attributes(["file=else"])))

		// Whoever waits for a command must get to know its end.
		for result in ["599", "", "x", "00"] {
			XCTAssertEqual(parse("211 7|\(result)"), .commandEnded(7, ServerError(code: nil, text: "")), result)
		}

		XCTAssertEqual(parse("211 7"), .commandEnded(7, ServerError(code: nil, text: "")))
		XCTAssertNil(parse("211 |0"))
		XCTAssertEqual(parse("400 /a|5|hash|tag=12"), .transferReady(path: "/a", offset: 5, hash: "hash", tag: 12))
		XCTAssertEqual(parse("401 /a|2|later|tag=12"), .transferQueued(path: "/a", position: 2, tag: 12))
		XCTAssertEqual(parse("405 /a|1|0|tag=12"), .transferEnded(12, nil))
		XCTAssertEqual(parse("405 /a|0|520|tag=12"), .transferEnded(12, ServerError(code: .fileNotFound, text: "")))
		XCTAssertNil(parse("405 /a|0|520"))
	}

	/// A server for Wired 1.2 sends only the codes of errors.
	func testErrorsHaveTexts() {
		for code in (500...599).map({ ServerError.Code(rawValue: $0) }) {
			for delay in [nil, 90] as [UInt32?] {
				let error = ServerError(code: code, text: "", retryDelay: delay)

				XCTAssertFalse(error.errorDescription?.isEmpty ?? true, "\(error)")
				XCTAssertFalse(error.failureReason?.isEmpty ?? true, "\(error)")
			}
		}

		XCTAssertEqual(ServerError(code: .notFound, text: "").errorDescription, "Not Found")
		XCTAssertEqual(ServerError(code: .tooManyRequests, text: "", retryDelay: 90).failureReason,
			"The server received too many requests. Please wait: 1 minute, 30 seconds")
		XCTAssertEqual(ServerError(code: .commandFailed, text: "Command Failed").failureReason, "Command Failed")
	}

	func testAgreement() throws {
		let agreement = try XCTUnwrap(Agreement("x1 draft=1 rights=1 boards=1 transfers=1", parameters: "protocol=1.3 text=100000 command=300000 later=1 lone text=5"))

		XCTAssertEqual(agreement.capabilities, [.rights, .transfers])
		XCTAssertEqual(agreement.parameters.protocolVersion, "1.3")
		XCTAssertEqual(agreement.parameters.commandLength, 300_000)
		XCTAssertEqual(agreement.parameters.textLength, 100_000)
		XCTAssertEqual(agreement.parameters.messageLength, 165_536)

		// Without values that make sense, those count that every server has. No server can fill the memory.
		for (parameters, length) in [("", 65_536), ("text=1 command=x", 65_536), ("text=99999999999999999999", 65_536), ("text=9999999999", 1_048_576)] {
			let agreement = try XCTUnwrap(Agreement("x1 draft=1", parameters: parameters))

			XCTAssertEqual(agreement.capabilities, [])
			XCTAssertEqual(agreement.parameters.protocolVersion, "1.2")
			XCTAssertEqual(agreement.parameters.commandLength, 262_144)
			XCTAssertEqual(agreement.parameters.textLength, length, parameters)
		}

		// A version that this client doesn't know was not offered.
		for version in ["0", "2", "-1", "", "x"] {
			XCTAssertEqual(Agreement("x1 draft=1 transfers=\(version)", parameters: "")?.capabilities, [], version)
		}

		// The first version that is well formed counts, and several spaces are the same as one.
		for (answer, capabilities) in [("x1  draft=1   transfers=1", [.transfers]), ("x1 draft=1 transfers=x transfers= transfers=+1 transfers transfers=1", [.transfers]),
			("x1 draft=1 transfers=0 transfers=1", [])] as [(String, Set<Capability>)] {
			XCTAssertEqual(Agreement(answer, parameters: "")?.capabilities, capabilities, answer)
		}

		for answer in ["", "x1", "x1 transfers=1", "x1 draft=2", "x2 draft=1", "x1 draft=01", "x1 draft=1 draft=1", "x1 draft=1 transfers=1 draft=2",
			"x1 draft=1 draft", "x1 transfers=1 draft=1", "draft=1 x1", "x1 draft=1\u{301}"] {
			XCTAssertNil(Agreement(answer, parameters: "protocol=1.2 command=262144 text=65536"), answer)
			XCTAssertEqual(parse("210 \(answer)|protocol=1.2"), .agreement(nil), answer)
		}
	}

	func testLongerMessages() {
		var splitter = MessageSplitter()
		let long = Data(repeating: UInt8(ascii: "x"), count: 150_000)

		XCTAssertEqual(splitter.append(long + [4]), [])
		splitter.maximumLength = 150_000
		XCTAssertEqual(splitter.append(long + [4]), [long])
		XCTAssertEqual(splitter.append(long + long + [4]), [])
	}

	func testInvalidText() {
		XCTAssertEqual(ServerMessage(Data("305 7\u{1C}caf".utf8) + [0xE9]), .message(from: 7, text: "café"))
		XCTAssertEqual(ServerMessage(Data("305 7\u{1C}a".utf8) + [0, 0xFF]), .message(from: 7, text: "a\u{FFFD}ÿ"))
		XCTAssertNil(ServerMessage(Data([0xFF, 0xFE, 0x00, 0x20])))
	}

	func testDeceptiveText() {
		XCTAssertEqual(parse("306 7|8|a\nb\u{202E}c\u{1B}[0m"), .userKicked(7, by: 8, reason: "a\u{FFFD}b\u{FFFD}c\u{FFFD}[0m"))
		XCTAssertEqual(parse("305 7|a\n\tb\u{202E}c\u{2066}"), .message(from: 7, text: "a\n\tb\u{FFFD}c\u{FFFD}"))
		XCTAssertEqual(parse("305 7|👩‍👩‍👧 e\u{301}"), .message(from: 7, text: "👩‍👩‍👧 e\u{301}"))

		// A character that combines with the one before must not hide a separator.
		XCTAssertEqual(ServerMessage(Data("305 7\u{1C}\u{301}a".utf8)), .message(from: 7, text: "\u{301}a"))
	}

	func testInvisibleText() {
		for scalar in ["\u{AD}", "\u{115F}", "\u{200B}", "\u{2065}", "\u{3164}", "\u{FEFF}", "\u{FFA0}", "\u{E0001}", "\u{E0061}"] {
			XCTAssertEqual("a\(scalar)b".printableText, "a\u{FFFD}b", scalar)
		}

		let scotland = "🏴󠁧󠁢󠁳󠁣󠁴󠁿"

		for text in [scotland, "a\(scotland)\(scotland)b", "🇩🇪🏴🏴‍☠️", "می\u{200C}خواهم", "क्\u{200D}ष"] {
			XCTAssertEqual(text.printableLine, text)
		}

		// Tags that don't make a flag could hide text.
		XCTAssertEqual("🏴\u{E0067}\u{E0062}".printableLine, "🏴\u{FFFD}\u{FFFD}")
		XCTAssertEqual("🏴\u{E0067}\u{E007F}".printableLine, "🏴\u{FFFD}\u{FFFD}")
		XCTAssertFalse("🏴\(String(repeating: "\u{E0067}", count: 7))\u{E007F}".printableLine.unicodeScalars.contains("\u{E0067}"))
	}

	/// Nothing that a server sends may stop the client.
	func testRandomBytes() {
		var generator = SystemRandomNumberGenerator()

		for code in 0...999 {
			for _ in 0..<20 {
				let count = Int.random(in: 0...60, using: &generator)
				let bytes = (0..<count).map { _ in
					Bool.random(using: &generator) ? UInt8.random(in: 0x1C...0x39, using: &generator) : .random(in: 0...255, using: &generator)
				}

				_ = ServerMessage(Data(String(format: "%03d ", code).utf8) + bytes)
			}
		}
	}
}
