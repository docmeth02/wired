import SwiftUI
import XCTest

@testable import WiredMacKit

/// Draws the window without showing it. If WIRED_MAC_IMAGES names a folder, the images are saved there.
final class ImageTests: ViewTestCase {
	private let isEnglish = Locale.current.language.languageCode == .english
	/// What VoiceOver was told in the test.
	private var labels: Set<String> = []
	private let folder = ProcessInfo.processInfo.environment["WIRED_MAC_IMAGES"].map { URL(filePath: $0) }

	override func setUp() async throws {
		try await super.setUp()
		showAllToAccessibility()
	}

	/// The other tests only check texts in English, so this one checks that the language is used at all.
	func testLanguage() async throws {
		let language = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_TEST_LANGUAGE"], "run this with ctest")
		let texts = ["en": "Trackers", "de": "Serverlisten", "fr": "Annuaires", "it": "Tracker", "ja": "トラッカー"]

		XCTAssertEqual(Bundle.main.preferredLocalizations.first, language)
		XCTAssertEqual(Locale.current.language.languageCode?.identifier, language)
		try await draw(SidebarView(model: makeModel(bookmarks: [])), name: "sidebar", size: NSSize(width: 220, height: 400))
		XCTAssertTrue(labels.contains(try XCTUnwrap(texts[language])), "\(labels)")
	}

	/// Checks that the texts can be read in the window.
	private func draw(_ model: AppModel, name: String, showing texts: String..., line: UInt = #line) async throws {
		try await draw(MainView(model: model), name: name, size: NSSize(width: 1180, height: 760), showing: texts, line: line)
		// The system draws the rows of a sidebar below a toolbar in a way that is missing in the image.
		try await draw(SidebarView(model: model), name: "\(name)-sidebar", size: NSSize(width: 220, height: 400))

		if folder != nil {
			try await draw(MainView(model: model), name: "\(name)-small", size: NSSize(width: 860, height: 480))
		}
	}

	private func draw(_ view: some View, name: String, size: NSSize, isPaper: Bool = false, showing texts: [String] = [], line: UInt = #line) async throws {
		labels.formUnion(try await drawImages(of: view, name: name, size: size, into: folder, isPaper: isPaper, showing: texts, line: line))
	}

	func testStart() async throws {
		try await draw(makeModel(bookmarks: []), name: "start-empty", showing: "Connect")
		try await draw(makeModel(bookmarks: ["Harbor", "Owls", "Attic"]), name: "start", showing: "Harbor", "Owls", "Attic")

		let model = try makeModel(bookmarks: ["Harbor", "Owls"])

		model.page = .bookmark(model.settings.bookmarks[0].id)
		try await draw(model, name: "bookmark", showing: "Address", "guest", "Edit")
	}

	/// Two servers with the same name, one of them collapsed, and what the user can do about a refused password.
	func testServers() async throws {
		let model = try makeModel(bookmarks: [])
		let (first, _, _) = try await connect(model, files: [])
		let (second, _, _) = try await connect(model, files: [])

		first.display.isCollapsed = true
		try await wait { second.publicChat.people.count == 1 }
		try await draw(model, name: "servers", showing: "Test Server", "127.0.0.1")
		model.addBookmark(for: second)

		let bookmark = try XCTUnwrap(second.bookmark)

		model.close(first)
		model.close(second)
		model.connect(to: bookmark, password: "wrong")
		try await wait { model.refusal(of: bookmark) != nil }
		try await draw(model, name: "bookmark-refused", showing: "rejected", "Connect", "Edit")
	}

	/// A server for Wired 1.2 tells who is a member, and can hide addresses.
	func testMembers() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: [])
		let answers = server.answer(agreement: "x1 draft=1") { command in
			switch command {
			case "INFO 8": ["308 8|0|0|0|Mira|mira|||Wired Classic/2.1 (macOS; 27.0; arm64)|TLS_AES_256_GCM_SHA384|256|2026-12-24T13:31:00+01:00|||||Mixing"]
			case "INFO 10": ["308 10|0|0|0|Okapi|guest|127.0.0.1||Wired Client/1.4 (macOS; 27.0; arm64)|TLS_AES_256_GCM_SHA384|256|2026-12-24T13:31:00+01:00|||||"]
			default: []
			}
		}

		defer { answers.cancel() }

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.isLoading == false && model.sessions.first?.canInspect == true }

		for message in [
			"302 1|8|0|0|0|Mira|mira|||Mixing the harbor recordings||member=1|extended=1",
			"302 1|10|0|0|0|Okapi|guest|||||member=0|extended=0",
			"302 1|11|1|0|0|Somebody with a very long name|guest|||Just looking around||member=0|extended=1",
		] {
			try server.send(message)
		}

		let session = model.sessions[0]

		try await wait { session.publicChat.people.count == 4 }

		let language = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_TEST_LANGUAGE"])
		let texts = try XCTUnwrap(["en": ["Member", "Guest"], "de": ["Mitglied", "Gast"], "fr": ["Membre", "Invité"], "it": ["Membro", "Ospite"],
			"ja": ["メンバー", "ゲスト"]][language])

		try await draw(model, name: "members")
		XCTAssertTrue(texts.allSatisfy { text in labels.contains { $0.contains(text) } }, "\(labels)")
		session.inspect(session.publicChat.people[1])
		try await wait { session.inspectedInfo != nil && !session.isLoadingUserInfo }
		labels = []
		try await draw(model, name: "member-info")
		XCTAssertTrue(labels.contains { $0.contains(texts[0]) }, "\(labels)")
		session.inspect(session.publicChat.people[2])
		try await wait { session.inspectedInfo?.id == 10 && !session.isLoadingUserInfo }
		labels = []
		try await draw(model, name: "guest-info")
		XCTAssertTrue(labels.contains { $0.contains(texts[1]) }, "\(labels)")
	}

	/// The chat as a server for Wired 1.2 has stored it, and a line that is edited.
	func testStoredChat() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: [])

		func date(_ hours: Double) -> String {
			Date.now.addingTimeInterval(-hours * 3600).formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon))
		}

		let entries = [
			"3|say|\(date(50))|Mira|mira|Morning everyone, the harbor recordings are in the archive|member=1",
			"4|say|\(date(50))|Mira|mira|I have added the ones from the lighthouse, too|member=1|edited=\(date(49))",
			"5|say|\(date(49.9))|Okapi|guest|Thank you! Which folder?|member=0",
			"6|me|\(date(49.8))|Alex|alex|looks for them|member=1",
			"8|topic|\(date(26))|Mira|mira|Lighthouse walk on Friday|member=1",
			"9|say|\(date(25.9))|Noor|noor|I will bring the good microphones and something warm to drink|member=1",
			"10|say|\(date(25.8))||||member=0|deleted=1",
			"11|me|\(date(25.8))|Noor|noor|packs the bag|member=1|edited=\(date(25))",
			"14|say|\(date(0.1))|Alex|alex|See you at the peer|member=1",
			"15|say|\(date(0.1))|Mira|mira|Is there still a place in the car?|member=1",
		]
		let answers = server.answer(agreement: "x1 draft=1 entries=1 change=1",
			parameters: "protocol=1.2 command=262144 text=65536 store=A history=2592000 latest=25 edit=900") { command in
			switch command.prefix(while: { $0 != " " }) {
			case "MARKERS": ["356 c1|8|3"]
			case "ENTRIES": entries.map { "350 c1|\($0)" }
			default: []
			}
		}

		defer { answers.cancel() }

		model.form.address = server.address.hostAndPort
		model.form.login = "alex"
		model.form.password = "secret"
		model.connect()
		try await wait { model.sessions.first?.publicChat.firstUnreadID != nil && model.sessions.first?.canInspect == true }

		let session = model.sessions[0], chat = session.publicChat

		try server.send("302 1|8|0|0|0|Mira|mira|||Mixing the harbor recordings||member=1|extended=1")
		try await wait { chat.people.count == 2 }
		try await draw(model, name: "chat-stored", showing: "Lighthouse walk on Friday", "packs the bag")
		chat.edit(try XCTUnwrap(session.lastEditableLine(in: chat)))
		chat.draft = "See you at the pier"
		try await draw(model, name: "chat-editing", showing: "See you at the pier", "Editing your line")
		chat.endEditing()
		chat.refuseEditing()
		try await draw(model, name: "chat-too-old", showing: "can't be edited any more")
	}

	/// Lines with what the second version of `change` brings: several lines in one message and replies.
	func testEntries() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: [])

		func date(_ minutes: Double) -> String {
			Date.now.addingTimeInterval(-minutes * 60).formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon))
		}

		let entries = [
			"3|say|\(date(9))|Mira|mira|What do we need for Friday?\nI have the tent and the stove, but we could use more light when we come back late in the evening.|member=1|reactions=👍:2:1 ❤️:1",
			"4|say|\(date(8))|Noor|noor|I can bring:\ntwo lamps\na warm blanket|member=1|style=item:13,9 item:23,14 bold:17,5|reply=3",
			"5|say|\(date(8))|Noor|noor|And tea, of course|member=1",
			"6|say|\(date(7))||||member=0|deleted=1",
			"7|say|\(date(7))|Alex|alex|Then I take the map and the good microphones|member=1|reply=3|reactions=🎉:1 👍:12 🦉:1:1",
			"8|say|\(date(6))|Mira|mira|Perfect!|member=1|reply=7",
			"9|say|\(date(6))|Mira|mira|Please don’t forget the batteries this time|member=1|reply=7",
			"10|me|\(date(5))|Noor|noor|laughs|member=1|reply=9",
			"11|say|\(date(4))|Okapi|guest|Good question|member=0|reply=6",
			"12|say|\(date(3))|Okapi|guest|I was there last year|member=0|reply=2",
			"13|say|\(date(1))|Mira|mira|See you\non Friday!|member=1|reactions=👍:3:1 😂:2 🎉:1 😮:1 😢:1 🐙:1 🦉:4 🇩🇪:1 👨‍👩‍👧:1 🍕:7 ☀️:1:1 ❤️:128",
		]
		let answers = server.answer(agreement: "x1 draft=1 entries=1 change=2 style=1",
			parameters: "protocol=1.2 command=262144 text=65536 store=A history=2592000 latest=25 edit=900 lines=100") { command in
			if command == "REACTIONS 7" {
				return ["355 7|🎉|1|Mira|mira|1"] + ["Mira", "Noor", "Zoe", "Alexander", "Okapi", "Quentin", "Lighthouse Keeper", "Una", "Bo", "Ida"].map { "355 7|👍|1|\($0)|\($0)|12" }
					+ ["355 7|🦉|1|Alex|alex|1"]
			}

			return command.hasPrefix("ENTRIES") ? entries.map { "350 c1|\($0)" } : []
		}

		defer { answers.cancel() }

		model.form.address = server.address.hostAndPort
		model.form.login = "alex"
		model.form.password = "secret"
		model.connect()
		try await wait { model.sessions.first?.publicChat.transcript.entries.count { $0.number != nil } == entries.count && model.sessions.first?.canInspect == true }

		let session = model.sessions[0], chat = session.publicChat

		try server.send("302 1|8|0|0|0|Mira|mira|||Mixing the harbor recordings||member=1|extended=1")
		try await wait { chat.people.count == 2 }
		try await draw(model, name: "chat-entries", showing: "on Friday!", "Good question")
		chat.answer(try XCTUnwrap(chat.transcript.entries.first { $0.number == 7 }))
		chat.draft = "one more thing:\nthe batteries"
		try await draw(model, name: "chat-answering", showing: "Reply to Alex", "the batteries")
		chat.endAnswering()
		chat.clearDraft()

		// The names come from the server.
		let panel = ReactionPanel(session: session, number: 7) { _ in }

		try await draw(panel.background(.background), name: "reactions", size: NSSize(width: 300, height: 240), showing: ["Mira", "Zoe", "2 more"])
		model.settings.chatAppearance.isCompact = true
		try await draw(model, name: "chat-entries-compact", showing: "two lamps", "Good question")
	}

	/// What is only there on a server where users can create accounts: codes, pages, the password and rights.
	func testJoining() async throws {
		let server = try await startJoiningServer()
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.codes.canList == true }

		let session = model.sessions[0], codes = session.codes

		model.show(.codes, of: session)
		try await wait { !codes.isLoading }
		try await draw(model, name: "codes-none", showing: "No Invitation Codes", "With a code, somebody can")
		// The window follows the settings of the server.
		try await server.order("off")
		try await wait { codes.obstacle == .registrationIsOff }
		try await draw(model, name: "codes-none-closed", showing: "No Invitation Codes", "does not accept new accounts", "new accounts group", "Never")
		try await server.order("invite")
		try await wait { codes.obstacle == nil }

		let result = await codes.create(count: 2, validFor: .seconds(24 * 3600), note: "for Zoe and her sister")
		var created = result.codes

		XCTAssertNil(result.error)
		XCTAssertEqual(created.count, 2)

		// Those of the server are random, and the recognition of text confuses some characters.
		for (index, code) in zip(created.indices, ["4AEF7PHKMRTX3NEA", "HKMR3NTX4AEF7PHK"]) {
			created[index].code = code
			codes.secrets[created[index].id] = code
		}

		_ = await codes.create(count: 1, validFor: nil, note: "")
		try await wait { codes.list.count == 3 && !codes.isLoading }
		codes.selection = [created[0].id]
		try await draw(model, name: "codes", showing: "for Zoe and her sister", "4AEF 7PHK MRTX 3NEA")
		try await server.order("off")
		try await wait { codes.obstacle == .registrationIsOff }
		try await draw(model, name: "codes-closed", showing: "for Zoe and her sister", "does not accept new accounts")
		try await server.order("invite")
		try await wait { codes.obstacle == nil }

		func drawSheet(_ sheet: AppModel.Sheet, name: String, height: CGFloat = 480, showing texts: String...) async throws {
			try await draw(SheetView(model: model, sheet: sheet).background(.background), name: name, size: NSSize(width: 540, height: height), showing: texts)
		}

		try await drawSheet(.newCodes(session), name: "codes-new", showing: "Each code creates one account")
		try await draw(NewCodesView(codes: codes, created: created).background(.background), name: "codes-created", size: NSSize(width: 540, height: 480),
			showing: ["Copy the codes now", "Copy Invitation", "Put the right one into the invitation"])
		try await drawSheet(.password(session), name: "password", showing: "This changes the password of")

		let guest = try await logIn("Zoe", to: server)

		try await wait { guest.canPage }
		try await drawSheet(.page(guest), name: "page-sysop", showing: "Those who run the server")
		try await draw(PageSysopView(session: guest, delivery: PageDelivery(isStored: true, isActive: false)).background(.background), name: "page-stored", size: NSSize(width: 540, height: 300),
			showing: ["Nobody may be there at the moment"])
		model.show(.pages, of: session)
		try await wait { !session.pages.isLoading }
		try await draw(model, name: "pages-none", showing: "No Pages", "All of them see the pages here")
		model.show(.chat, of: session)
		_ = try await guest.page("The folder for uploads is full. Can you make some room?")
		try await wait { session.messages.conversations.count == 1 }
		session.messages.selection = session.messages.conversations[0].id
		model.show(.messages, of: session)
		try await draw(model, name: "page-received", showing: "The folder for uploads is full")
		model.close(session)

		// Nobody is there for a while.
		try await wait { guest.publicChat.people.count == 1 }
		_ = try await guest.page("I have uploaded the photos from the lighthouse walk, but the server says that my login has expired. What should I do?\nThank you!")

		let other = try await logIn("Mira", to: server)

		try await wait { other.canPage }
		_ = try await other.page("Is the server moving on Friday?")
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.pages.list.count == 3 }

		let second = model.sessions[0]

		second.pages.selection = [second.pages.list[0].id]
		model.show(.pages, of: second)
		try await draw(model, name: "pages", showing: "Is the server moving on Friday?", "lighthouse walk", "The folder for uploads")

		let form = Registration(guest: guest)

		try await drawSheet(.registration(form), name: "registration", showing: "You get an account on", "The connection as a guest ends", "Address: ")
		(form.login, form.password, form.repeatedPassword, form.code) = ("zoe", "lighthouse", "lighthorse", "K7QF 2MZX 4RTB 3WNA")
		try await drawSheet(.registration(form), name: "registration-problem", showing: "The passwords are not the same")

		// A name that looks like another one, so long that it needs several lines, from a link without a code.
		let imitation = ServerAddress(host: "hаrbor." + String(repeating: "lighthouse-and-buoy.", count: 6) + "example.com", port: 2010)

		try await drawSheet(.registration(Registration(address: imitation, offer: RegistrationOffer(serverName: "Harbor", mode: .invite), code: "hello")), name: "registration-ambiguous", height: 560,
			showing: "can look like those of another one", "xn--", "example.com:2010)", "no valid invitation code")

		// The rights, those of a group, and why somebody can't save an account.
		let editing = second.accounts

		try await wait { editing.canList }
		editing.loadIfNeeded()
		editing.go(to: .select([AccountID(kind: .group, name: "newcomers")]))
		try await wait { editing.editor?.id.name == "newcomers" && !editing.list.isEmpty }
		try XCTUnwrap(editing.editor).set(.invite, to: .given)
		try XCTUnwrap(editing.editor).set(.startTopics, to: .denied)
		model.show(.accounts, of: second)
		try await draw(MainView(model: model), name: "rights", size: NSSize(width: 1180, height: 1500), showing: ["Create Invitation Codes", "Automatic rights"])
		editing.save()
		try await wait { !editing.isSaving && editing.editor?.hasChanges == false }
		editing.go(to: .create)

		let helper = try XCTUnwrap(editing.editor)

		helper.id = AccountID(kind: .user, name: "helper")
		helper.passwordChange = .new("lighthouse")
		helper.set(\.createAccounts, to: true)
		helper.set(\.editAccounts, to: true)
		helper.set(.manageBoards, to: .denied)
		editing.save()
		try await wait { !editing.isSaving && editing.editor?.isNew == false }
		editing.go(to: .create)

		let member = try XCTUnwrap(editing.editor)

		member.id = AccountID(kind: .user, name: "zoe")
		member.group = "newcomers"
		editing.readGroup()
		try await wait { member.groupRights != nil }
		try await draw(MainView(model: model), name: "rights-of-group", size: NSSize(width: 1180, height: 1500), showing: ["The group decides the rights"])
		editing.discard(andGoTo: .select([AccountID(kind: .user, name: "admin")]))
		try await wait { editing.editor?.id.name == "admin" }

		let limited = try makeModel(bookmarks: [])

		limited.form = AppModel.Form(address: server.address.hostAndPort, login: "helper", password: "lighthouse")
		limited.connect()
		try await wait { limited.sessions.first?.accounts.canList == true && limited.sessions.first?.has(.approveAccounts) == true }
		limited.sessions[0].accounts.go(to: .select([AccountID(kind: .user, name: "admin")]))
		try await wait { limited.sessions[0].accounts.obstacle == .privileges }
		limited.show(.accounts, of: limited.sessions[0])
		try await draw(MainView(model: limited), name: "rights-refused", size: NSSize(width: 1180, height: 1500),
			showing: ["You can only give rights", "because it has privileges that you"])
		limited.close(limited.sessions[0])
		model.close(second)
	}

	func testMonitor() async throws {
		let script = ScriptedMonitor()
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: ScriptedMonitor.agreement) { script.answer($0) }

		defer { work.cancel() }

		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.monitor.canLoad == true }
		try ScriptedMonitor.people.forEach(server.send)

		let session = model.sessions[0], monitor = session.monitor

		try await wait { session.publicChat.people.count == 3 }
		model.show(.monitor, of: session)
		monitor.isShown = true
		try await wait { monitor.rows.count == 3 }
		monitor.selection = 10
		try await draw(model, name: "monitor", showing: "Harbor at night.aiff", "Waiting for the client", "Guest of Honor")
		monitor.part = .bans
		monitor.isShown = true
		try await wait { monitor.bans.count == 2 }
		monitor.selectedBan = 4
		try await draw(model, name: "monitor-bans", showing: "Flooding the chat", "Permanent bans")
		monitor.isShown = true
		monitor.refresher.failureDelays = [.seconds(600)]
		script.refusals = ["500"]
		monitor.load()
		try await wait { monitor.refresher.hasFailed }
		model.alerts.dismiss()
		try await draw(model, name: "monitor-outdated", showing: "Not current", "Barnacle")
		script.bans = []
		monitor.isShown = true
		monitor.load()
		try await wait { monitor.bans.isEmpty }
		try await draw(model, name: "monitor-no-bans", showing: "Nobody", "Permanent bans")
		model.close(session)
	}

	func testEventLog() async throws {
		let script = ScriptedEvents()
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: ScriptedEvents.agreement) { script.answer($0) }

		defer { work.cancel() }

		let model = try makeModel(bookmarks: [])

		script.addAll()
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.eventLog.canLoad == true }

		let session = model.sessions[0], log = session.eventLog

		model.show(.eventLog, of: session)
		log.isShown = true
		try await wait { log.isLoaded }
		try await draw(MainView(model: model), name: "events", size: NSSize(width: 1180, height: 900), showing: ["12 failed logins", "Account registered", "tide-turned", "30 days"])
		log.selection = 26
		try await draw(model, name: "events-setting", showing: "Old value", "Restore the Old Value")
		log.selection = 2
		try await draw(model, name: "events-kick", showing: "Flooding the chat", "Concerned login")
		log.selection = nil
		log.isShown = true
		log.filter.search = "nothing"
		try await wait { log.isLoaded && log.events.isEmpty }
		try await draw(model, name: "events-none", showing: "No Matching Events")
		script.switchOff()
		log.isShown = true
		log.filter = EventFilter()
		try await wait { log.isLoaded && log.keptTime == 0 }
		try await draw(model, name: "events-off", showing: "Switched Off")
		model.close(session)
	}

	func testServerSettings() async throws {
		let script = ScriptedSettings()
		let server = try await startServer(.scripted)
		let work = server.answer(agreement: ScriptedSettings.agreement) { script.answer($0) }

		defer { work.cancel() }

		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.configuration.canLoad == true }

		let session = model.sessions[0], configuration = session.configuration

		model.show(.serverSettings, of: session)
		configuration.load()
		try await wait { !configuration.settings.isEmpty && !configuration.isLoading }
		try await draw(MainView(model: model), name: "server-settings", size: NSSize(width: 900, height: 1160),
			showing: ["Downloads per client", "Keep logins", "Without a group"])

		// No screen is high enough for all of them.
		script.settings = ScriptedSettings.usual.filter { !$0.hasPrefix("total") && !$0.hasPrefix("client") }
		configuration.load()
		try await wait { configuration.setting(.totalDownloads) == nil }
		configuration.setText("Quay", for: .name)
		configuration.setText("0", for: .idleTime)
		try server.send(script.set("name", to: "Harbor Radio"))
		try await wait { configuration.changedByOthers == [.name] }
		script.refusal = "540|setting=new-accounts-group"
		configuration.setText("10", for: .idleTime)
		configuration.setText("Nobody", for: .newAccountsGroup)
		configuration.save()
		try await wait { configuration.problem(.newAccountsGroup) != nil }
		configuration.setText("0", for: .idleTime)
		try await draw(MainView(model: model), name: "server-settings-problems", size: NSSize(width: 900, height: 1160),
			showing: ["Somebody else has changed", "Enter a number from", "no such group"])

		for file in ["unwritable", "changed"] {
			script.end = "0|file=\(file)"
			configuration.load()
			try await wait { configuration.file?.rawValue == file }
			try await draw(model, name: "server-settings-\(file)", showing: "wired.conf", "Check Again")
		}

		// The second half.
		configuration.revert()
		script.settings = ScriptedSettings.usual.filter { !["name", "description", "banner", "index"].contains($0.prefix { $0 != "|" && $0 != "-" }) && !$0.hasPrefix("total") && !$0.hasPrefix("client") }
		script.end = "0|file=writable"
		configuration.load()
		try await wait { configuration.file == .writable }
		configuration.setOn(true, for: .newsLimit)
		XCTAssertTrue(configuration.canSave)
		try await draw(MainView(model: model), name: "server-settings-rest", size: NSSize(width: 900, height: 1160), showing: ["Limit the number of entries"])
		script.settings = script.settings.filter { $0.hasSuffix("fixed=1") }
		configuration.load()
		try await wait { configuration.setting(.pictures) == nil }
		try await draw(model, name: "server-settings-fixed", showing: "Only on the Server", "quiet-hours")

		model.close(session)
	}

	func testProfiles() async throws {
		let server = try await startJoiningServer(version: .simulated, with: "profiles")
		let model = try makeModel(bookmarks: [])

		for order in ["connected 95 Okapi guest", "connected 1500 Quentin quentin", "connected 1600 Noor noor", "connected 4400 Mira mira", "connected 9000 Lighthouse_Keeper keeper",
			"created admin 400"] {
			try await server.order(order)
		}

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.connects.canList == true }

		let session = model.sessions[0], connects = session.connects

		model.show(.connects, of: session)
		connects.load()
		try await wait { !connects.isLoading && connects.list.count == 6 }
		connects.selection = 3
		try await draw(model, name: "connects", showing: "Lighthouse_Keeper", "Quentin")
		connects.searchText = "nobody"
		try await draw(model, name: "connects-search", showing: "nobody")
		connects.searchText = ""

		let address = try XCTUnwrap(LinkAddress("https://example.org/harbor-recordings"))
		let picture = try XCTUnwrap(NSWorkspace.shared.icon(for: .image).tiffRepresentation)
		let file = try makeFolder("Pictures").appending(path: "a.tiff")

		try picture.write(to: file)

		let image = await Icon.profileData(from: file, maximumBytes: 48 * 1024)
		let text = FormattedText(received: "I record the sounds of harbors, mostly at night.\nAsk me about:\nmicrophones\nthe walk on Friday", style: "bold:2,6 item:63,11 item:75,18")

		func drawSheet(_ name: String, height: CGFloat = 520, draft: ProfileDraft? = nil, of session: Session? = nil, showing texts: String...) async throws {
			let session = session ?? model.sessions[0]
			let view = MemberProfileView(session: session, login: session.login, nick: session.ownPerson?.nick ?? "", draft: draft)

			try await draw(view.background(.background), name: name, size: NSSize(width: 540, height: height), showing: texts)
		}

		try await drawSheet("profile-empty", height: 340, showing: "You have not written anything")
		try await session.perform([.setProfile(ProfileChanges(text: text, image: try XCTUnwrap(image), links: [ProfileLink(name: "Harbor recordings", address: address)]))])
		try await drawSheet("profile", showing: "microphones", "Harbor recordings", "Member since")

		var draft = ProfileDraft(try await session.profile(of: "admin"))

		draft.links.append(ProfileDraft.Link(name: "Walks", address: "not an address"))
		try await drawSheet("profile-editing", height: 640, draft: draft, showing: "A link needs a complete")

		let accounts = session.accounts

		accounts.go(to: .create)

		let editor = try XCTUnwrap(accounts.editor)

		editor.id = AccountID(kind: .user, name: "mira")
		editor.passwordChange = .new("secret")
		editor.set(.editProfile, to: .denied)
		accounts.save()
		try await wait { accounts.editor?.isNew == false }

		let mira = try await logIn("Mira", to: server, login: "mira")

		try await wait { mira.rights != nil }
		try await drawSheet("profile-hiding", height: 300, draft: ProfileDraft(try await mira.profile(of: "mira")), of: mira, showing: "You may only change whether")

		// The server can hide an account as well.
		let right = try XCTUnwrap(accounts.editor)

		right.set(.hideActivity, to: .given)
		right.set(.editProfile, to: .derived)
		model.show(.accounts, of: session)
		try await draw(MainView(model: model), name: "rights-hidden", size: NSSize(width: 1180, height: 1500), showing: ["Hidden from Activities", "Not listed in Last Connects"])
		accounts.save()
		try await wait { mira.isHiddenByServer && mira.canEditProfile }
		try await drawSheet("profile-hidden-by-server", height: 300, of: mira, showing: "The server doesn't list you")
		try await drawSheet("profile-hidden-by-server-editing", height: 520, draft: ProfileDraft(try await mira.profile(of: "mira")), of: mira,
			showing: "The server hides your account")
		model.close(session)
	}

	func testApplications() async throws {
		let server = try await startJoiningServer(.approval, version: .simulated)
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.has(.applications) == true }

		let session = model.sessions[0], applications = session.applications

		model.show(.applications, of: session)
		try await wait { !applications.isLoading }
		try await draw(model, name: "applications-none", showing: "No Applications")

		// Nobody wants to read all of it at once.
		let story = """
			My grandfather repaired boats in a village that you will not find on many maps. When he was old, he gave me his tape recorder and forty tapes. \
			On most of them there is only wind. On some, somebody hums while a saw is running, and on one a storm takes the roof of the shed. \
			I have begun to clean them up, which takes much longer than I thought, because the oldest ones stick together and have to be warmed first. \
			Last winter I met Noor at the ferry, who carried a microphone as long as an oar, and we talked until the last boat had gone. \
			She said that you collect such things and know how to keep them for a long time. I would bring the tapes, a list of what is on them, and cake. \
			If you want to hear one before you decide, I can send it. The one with the storm is the best, but please turn down the volume first. \
			I also have a question about the old foghorn on the pier, whose sound I can only remember. Has anybody recorded it before it was taken away? \
			That would be worth more to me than everything else, since we could always hear it from the kitchen when the weather changed.
			"""

		for order in ["applied zoe 3000 I am a friend of Mira. We record harbors together, and she told me that you have a collection of buoys and foghorns. I would like to share mine.",
			"applied quentin 200", "applied keeper 12 I keep the lighthouse.",
			"applied otto 5 \(story)"] {
			try await server.order(order)
		}

		applications.load()
		try await wait { applications.list.count == 4 && !applications.isLoading }
		applications.selection = ["zoe"]
		try await draw(model, name: "applications", showing: "friend of Mira", "keeper", "127.0.0.1", "My grandfather", "Show All")

		func drawSheet(_ sheet: AppModel.Sheet, name: String, height: CGFloat, showing texts: String...) async throws {
			try await draw(SheetView(model: model, sheet: sheet).background(.background), name: name, size: NSSize(width: 540, height: height), showing: texts)
		}

		let form = Registration(address: server.address, offer: RegistrationOffer(serverName: "Harbor Lights", mode: .approval))

		try await drawSheet(.registration(form), name: "application", height: 520, showing: "decides about your application", "Who are you")
		try await drawSheet(.waiting(AppModel.Applicant(address: server.address, login: "zoe", isNew: true)), name: "application-sent", height: 260,
			showing: "Your Application Was Sent", "Come In as Guest")
		try await drawSheet(.waiting(AppModel.Applicant(address: server.address, login: "zoe", isGuest: true)), name: "application-waiting", height: 260,
			showing: "Your Application Is Waiting")
		model.close(session)
	}

	func testNewFiles() async throws {
		let server = try await startJoiningServer(version: .simulated, with: "profiles", "files")
		let model = try makeModel(bookmarks: [])

		for order in ["connected 1500 Alex admin", "file 9000 40000 /Audio/Buoys.wav"] + (1...6).map({ "file \(1300 - $0) \($0 * 30_000) /Audio/Field Recordings/Harbor at night \($0).wav" })
			+ ["file 700 90000 /Walks/Map.pdf", "file 690 120000 /Walks/Lighthouse.jpg", "file 95 800000 /Archive.zip", "file 12 3000 /Audio/Read me.txt"] {
			try await server.order(order)
		}

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.newFiles.rows.count == 5 }

		let session = model.sessions[0], newFiles = session.newFiles

		model.show(.files, of: session)
		try await wait { !session.files.listing.isLoading }
		try await draw(model, name: "files-new", showing: "10 new files", "Archive.zip")
		model.settings.filesStyle = .columns
		session.files.select(["/Audio"], inColumn: "/")
		session.files.select(["/Audio/Read me.txt"], inColumn: "/Audio")
		try await wait { session.files.listings["/Audio"]?.isLoading == false }
		try await draw(model, name: "files-new-columns", showing: "Read me.txt", "Archive.zip")
		model.settings.filesStyle = .list
		model.show(.newFiles, of: session)
		newFiles.toggle("/Audio/Field Recordings")
		newFiles.selection = ["/Archive.zip"]
		try await draw(model, name: "new-files", showing: "Field Recordings", "Harbor at night 3", "Archive.zip")
		model.close(session)
		try await server.order("connected 0 Alex admin")
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.newFiles.isLoading == false }
		model.show(.newFiles, of: model.sessions[0])
		try await draw(model, name: "new-files-none", showing: "Nothing New")
		model.close(model.sessions[0])
	}

	func testBoards() async throws {
		let server = try await startBoardServer()
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.last?.boards.canManage == true && model.sessions.last?.boards.isLoaded == true }

		let session = try XCTUnwrap(model.sessions.last)
		let boards = session.boards

		func createBoard(_ name: String, _ changes: BoardChanges = BoardChanges()) async throws -> BoardContents {
			var changes = changes

			changes.name = name
			try await boards.save(changes, of: nil)

			return try XCTUnwrap(boards.selectedBoard)
		}

		func post(_ title: String, _ text: FormattedText, in board: BoardContents, _ session: Session) async throws -> BoardTopic {
			session.shownPage = .boards
			session.boards.select(board.id)
			try await wait { session.boards.selectedBoard?.start != nil }

			let board = try XCTUnwrap(session.boards.selectedBoard)

			session.boards.setDraft(Boards.Draft(title: title, text: text), for: board)
			try await session.boards.post(in: board)

			return try XCTUnwrap(board.selectedTopic)
		}

		func reply(_ text: FormattedText, to id: EntryID, answering answered: EntryID? = nil, _ session: Session) async throws {
			try await wait { session.boards.selectedBoard?.topic(id) != nil }

			let topic = try XCTUnwrap(session.boards.selectedBoard?.topic(id))

			session.boards.open(topic)
			try await wait { topic.start != nil && !topic.isOpening }
			topic.answered = answered.flatMap(topic.entry)
			session.boards.setDraft(text, for: topic)
			session.boards.reply(to: topic)
			try await wait { !session.boards.isReplying && session.boards.replyDrafts[id] == nil }
		}

		func drawSheet(_ sheet: AppModel.Sheet, name: String, height: CGFloat, showing texts: String...) async throws {
			try await draw(SheetView(model: model, sheet: sheet).background(.background), name: name, size: NSSize(width: 600, height: height), showing: texts)
		}

		// What is older than an account is not new for it.
		try await session.perform([.createUser(UserAccount(name: "zoe", password: PasswordHash(password: "lighthouse"), group: "", privileges: Privileges()), rights: [:])])
		model.isWindowActive = true
		model.show(.boards, of: session)

		let everything = Board.Access(canStartTopics: true, canReply: true)
		let rules = try await createBoard("Announcements", BoardChanges(about: "What everybody on this server should know", isBulletin: true))
		let boats = try await createBoard("Lighthouse Walk", BoardChanges(about: "Plans, pictures and stories of our walks along the coast. Everybody can join, also those who walk slowly.",
			access: [AccountID(kind: .user, name: "guest"): everything]))

		try await wait { boats.start != nil }
		try await draw(model, name: "boards-empty", showing: "No Topics", "Lighthouse Walk")
		_ = try await createBoard("Crew", BoardChanges(isClosed: true, access: [AccountID(kind: .group, name: "newcomers"): Board.Access(canRead: true, canReply: false)]))

		let mira = try await logIn("Mira", to: server)
		_ = try await post("", FormattedText(received: "Who has a map of the north coast?\nThe one in the harbor is gone.", style: "bold:10,3"), in: boats, session)
		let plan = try await post("Next walk on Saturday", FormattedText(received: "We meet at ten at the harbor.\nBring something to drink, and look at https://example.com/coast for the way.", style: "bold:11,3"), in: boats, session)

		_ = try await post("Welcome to the new boards", "Please write about one thing in each topic, and be kind to each other.", in: rules, session)
		try await wait { mira.boards.boards.count == 3 }
		mira.shownPage = .boards
		mira.boards.select(boats.id)
		try await reply("I'll be there, with cake.", to: plan.id, mira)
		boards.select(boats.id)
		boards.selectTopic(plan.id)
		try await wait { plan.start != nil && plan.replies.count == 1 }
		try await reply("What kind of cake? I am asking for a friend.", to: plan.id, answering: plan.replies[0].id, session)
		boards.selectTopic(nil)
		try await reply("Apple.", to: plan.id, answering: plan.replies.last?.id, mira)
		try await reply("Can we start at eleven? The first bus is late on Saturdays, and I have to bring the dog as well.", to: plan.id, mira)
		try await wait { plan.unreadCount == 3 }
		XCTAssertEqual(boats.unreadCount, 3)
		try await draw(model, name: "boards-topics", showing: "Next walk on Saturday", "Who has a", "Lighthouse Walk", "Announcements", "Plans, pictures")

		// The window that was drawn is not active.
		model.isWindowActive = true
		boards.selectTopic(plan.id)
		try await wait { plan.start != nil && !plan.isOpening && plan.replies.count == 4 }
		plan.answered = plan.replies[3]
		boards.setDraft("Eleven is fine", for: plan)
		try await draw(model, name: "boards-topic", showing: "We meet at ten", "there, with cake.", "What kind of cake?", "Reply to Mira")

		try await drawSheet(.newTopic(session, boats), name: "boards-new-topic", height: 380, showing: "New Topic", "Can be left empty")
		try await drawSheet(.editedEntry(session, plan.first), name: "boards-edit", height: 380, showing: "Edit Topic", "Next walk on Saturday")
		try await drawSheet(.board(session, nil), name: "boards-new-board", height: 620, showing: "Description", "Bulletin")

		let crew = try XCTUnwrap(boards.boards.last)

		session.accounts.load()
		try await wait { !session.accounts.isLoading }
		try await drawSheet(.board(session, crew), name: "boards-edit-board", height: 700, showing: "Edit Board", "newcomers", "Access", "Result for")

		// What a user sees who comes back.
		let other = try makeModel(bookmarks: [])

		other.form = AppModel.Form(address: server.address.hostAndPort, login: "zoe", password: "lighthouse")
		other.connect()
		try await wait { other.sessions.last?.boards.bulletins.count == 1 }
		try await draw(other, name: "boards-bulletin", showing: "Welcome to the new boards")

		let member = try XCTUnwrap(other.sessions.last)

		other.isWindowActive = true
		other.show(.boards, of: member)
		member.boards.select(boats.id)
		try await wait { member.boards.selectedBoard?.topics.count == 2 }
		member.boards.selectTopic(plan.id)
		try await wait { member.boards.selectedBoard?.selectedTopic.map { $0.start != nil && !$0.isOpening } == true }
		member.boards.setDraft("I'll bring a map", for: plan)
		try await boards.save(BoardChanges(isClosed: true, access: [AccountID(kind: .user, name: "zoe"): Board.Access(canRead: false)]), of: boats)
		try await wait { member.boards.closedBoard != nil }
		try await draw(other, name: "boards-closed", showing: "Is Gone", "Copy My Text")

		// The same while the user reads another board.
		try await boards.save(BoardChanges(isClosed: false, access: [AccountID(kind: .user, name: "zoe"): Board.Access(canRead: true)]), of: boats)
		try await wait { member.boards.board(boats.id) != nil }
		member.boards.select(try XCTUnwrap(member.boards.boards.first { $0.id != boats.id }).id)
		try await boards.save(BoardChanges(access: [AccountID(kind: .user, name: "zoe"): Board.Access(canRead: false)]), of: boats)
		try await wait { member.boards.lostDrafts.count == 1 && member.boards.selectedBoard?.start != nil }
		try await draw(other, name: "boards-lost-draft", showing: "Is Gone", "Copy My Text")

		model.show(.accounts, of: session)
		session.accounts.go(to: .select([AccountID(kind: .user, name: "zoe")]))
		try await wait { session.accounts.editor?.boards != nil }

		let editor = try XCTUnwrap(session.accounts.editor)

		try await draw(AccountBoardsView(editor: editor, boards: editor.boards ?? [], power: session.power).padding(20).background(.background), name: "boards-account",
			size: NSSize(width: 520, height: 420), showing: ["Single Boards", "Can't see the board", "Crew"])
	}

	/// Pictures in all states in the chat, those of a message that is written, a message of another user, and the window of one.
	func testPictures() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: [])
		let answers = server.answer(agreement: "x1 draft=1 entries=1 pictures=1 rights=1 boards=1",
			parameters: "protocol=1.2 command=262144 text=65536 store=a history=600 latest=25 edit=900 pictures=4 picture-size=1000000") { command in
			switch command {
			case "PICTURE 34": ["540"]
			case "PICTURE 35": ["541|retry=60"]
			default: []
			}
		}

		defer { answers.cancel() }

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.isLoading == false && model.sessions.first?.canSendPictures == true }

		let session = model.sessions[0], chat = session.publicChat
		var number = 0

		func pictures(_ pictures: [(id: Int, kind: String, size: Int, width: Int, height: Int)]) -> String {
			"pictures=" + pictures.map { "\($0.id)\u{1E}\($0.kind)\u{1E}\($0.size)\u{1E}Harbor \($0.id).\($0.kind)\u{1E}\u{1E}\($0.width)\u{1E}\($0.height)" }.joined(separator: "\u{1D}")
		}

		func say(_ text: String, _ items: [(id: Int, kind: String, size: Int, width: Int, height: Int)], reactions: String = "") throws {
			number += 1
			try server.send("300 1|8|\(text)|id=\(number)|time=\(Date.now.formatted(.iso8601))|\(pictures(items))\(reactions)")
		}

		session.settings.pictureOptions.loading = .small
		session.settings.pictureOptions.motion = .onClick
		try server.send("302 1|8|0|0|0|Mira|mira|||At the harbor||member=1|extended=1")
		try server.send("302 1|10|0|0|0|Okapi|guest|||||member=0|extended=0")
		try await wait { chat.people.count == 3 }

		let photo = try await PictureDecoder.shared.decode(TestPicture.photo(width: 900, height: 600))
		let animation = try await PictureDecoder.shared.decode(TestPicture.animation(width: 200, height: 120))

		for (id, content) in [(31, photo), (32, animation), (36, photo)] {
			let file = content.file

			session.pictures.add(Picture(id: EntryID(id), kind: file.kind, size: file.data.count, name: "", dimensions: file.dimensions), content: content)
		}

		try say("The harbor this morning, and the new buoy", [(31, "jpeg", 180_000, 900, 600), (32, "gif", 24_000, 200, 120)])
		try await wait { chat.transcript.entries.last?.number == 1 }
		model.isWindowActive = true
		model.show(.chat, of: session)
		try await draw(model, name: "pictures-chat", showing: "The harbor this morning")
		try say("", [(33, "png", 5_400_000, 3000, 2000), (34, "png", 90_000, 300, 200), (35, "png", 120_000, 240, 180), (37, "bmp", 9000, 200, 200)])
		try say("Lighthouse", [(38, "png", 5_400_000, 60, 60)])
		try await wait { chat.transcript.entries.last?.number == 3 }

		// What is read is decoded again, so it has to be real.
		chat.pictures.add([.data(try TestPicture.photo(width: 3000, height: 2000), name: "Boats.jpg"), .data(TestPicture.animation(), name: "Buoy.gif"), .data(Data(), name: "Letter.txt")],
			maximumCount: 4)
		try await wait { chat.pictures.readingCount == 0 && chat.pictures.items.count == 2 }
		chat.draft = "And these are from yesterday"
		try await draw(model, name: "pictures-chat-all", showing: "was deleted", "Keep the original size", "Everybody can see", "yesterday")

		// Without the note about the file that is none.
		chat.pictures.remove(chat.pictures.items[1].id)

		// Nobody answers at this address.
		let link = try XCTUnwrap(PictureLink(html: "<img src=\"https://pictures.invalid/buoy.gif\">"))

		chat.pictures.linkConfiguration.protocolClasses = [StandIn.self]
		chat.pictures.add([.still(try TestPicture.photo(.png), name: "Buoy.png", originals: [.link(link)])], maximumCount: 4)
		try await wait { chat.pictures.readingCount == 0 && chat.pictures.items.count == 2 }
		try await draw(model, name: "pictures-chat-still", showing: "Only the still picture is used")
		chat.pictures.remove(chat.pictures.items[1].id)

		// Two that have replaced a still picture, one of them from a host with a long name, and one that was an animation before.
		for address in ["https://pictures.example/buoy.gif", "https://media.pictures.harbor.example/buoy.gif"] {
			let link = try XCTUnwrap(PictureLink(html: "<img src=\"\(address)\">"))

			StandIn.state.withLock { $0.answers[link.address] = StandIn.Answer(content: animation.file.data) }
			chat.pictures.add([.still(try XCTUnwrap(animation.image.file(as: .png)), name: "Buoy.png", originals: [.link(link)])], maximumCount: 4)
		}

		chat.pictures.add([.data(animation.file.data, name: "Buoy.gif")], maximumCount: 4)
		try await wait { chat.pictures.readingCount == 0 && chat.pictures.items.count == 4 }
		XCTAssertEqual(chat.pictures.items.map(\.animationHost), [nil, "pictures.example", "media.pictures.harbor.example", nil])
		try await draw(model, name: "pictures-chat-animations", showing: "Everybody can see")
		(1...3).forEach { _ in chat.pictures.remove(chat.pictures.items[1].id) }
		model.settings.chatAppearance.isCompact.toggle()
		try await draw(model, name: "pictures-chat-compact", showing: "Mira: Lighthouse")

		// Another user, whose program can't show any.
		try server.send("305 8|Look|\(pictures([(36, "jpeg", 180_000, 900, 600), (39, "png", 3_000_000, 800, 600)]))")
		try await wait { session.messages.conversations.count == 1 }
		session.showConversation(with: try XCTUnwrap(chat.people.first { $0.nick == "Okapi" }))

		let conversation = try XCTUnwrap(session.messages.conversations.first { $0.person.nick == "Okapi" })

		conversation.pictures.add([.data(try TestPicture.photo(.png), name: "Boats.png")], maximumCount: 4)
		try await wait { conversation.pictures.items.count == 1 }
		model.show(.messages, of: session)
		try await draw(model, name: "pictures-message-old", showing: "The server deletes the pictures", "Okapi")
		session.messages.selection = session.messages.conversations.first { $0.person.nick == "Mira" }?.id
		try await draw(model, name: "pictures-message", showing: "Look")

		// What was chosen for somebody who has left can be sent to another one.
		session.messages.selection = conversation.id
		try server.send("303 1|10")
		try await wait { chat.people.count == 2 }
		try await draw(model, name: "pictures-message-left", showing: "Copy My Pictures", "has left")

		for (name, content, isPrivate) in [("photo", photo, true), ("animation", animation, false)] {
			let picture = Picture(id: 1, kind: content.file.kind, size: content.file.data.count, name: "Harbor", dimensions: content.file.dimensions)

			try await draw(PictureViewer(picture: picture, shown: content, isPrivate: isPrivate, settings: model.settings).background(.background), name: "pictures-window-\(name)",
				size: PictureViewer.size(of: content.file.shownDimensions, on: CGSize(width: 1000, height: 700)), showing: ["Save"])
		}
	}

	/// A topic of which each entry has pictures, and a new one.
	func testPicturesOnBoards() async throws {
		let server = try await startJoiningServer(version: .extended, with: "boards")
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.last?.boards.canManage == true && model.sessions.last?.boards.isLoaded == true && model.sessions.last?.canSendPictures == true }

		let session = try XCTUnwrap(model.sessions.last), boards = session.boards

		model.isWindowActive = true
		model.show(.boards, of: session)
		try await boards.save(BoardChanges(name: "Boats"), of: nil)

		let board = try XCTUnwrap(boards.selectedBoard)

		func add(_ pictures: [(Data, String)], to draft: PictureDraft) async throws {
			draft.add(pictures.map { .data($0.0, name: $0.1) }, maximumCount: 4)
			try await wait { draft.items.count == pictures.count }
		}

		try await wait { board.start != nil }
		boards.setDraft(Boards.Draft(title: "", text: ""), for: board)
		try await add([(TestPicture.photo(width: 600, height: 400), "Harbor.jpg")], to: boards.pictures(for: board))
		try await boards.post(in: board)

		let topic = try XCTUnwrap(board.selectedTopic)

		try await add([(TestPicture.photo(width: 300, height: 400), "Tower.jpg"), (TestPicture.animation(), "Buoy.gif")], to: boards.pictures(for: topic))
		boards.setDraft("Two more", for: topic)
		boards.reply(to: topic)
		try await wait { topic.replies.count == 1 && !boards.isReplying }

		// An answer without words.
		topic.answered = topic.replies[0]
		try await add([(TestPicture.photo(width: 120, height: 80), "Jetty.jpg")], to: boards.pictures(for: topic))
		boards.reply(to: topic)
		try await wait { topic.replies.count == 2 && !boards.isReplying }
		try await add([(TestPicture.photo(width: 300, height: 400), "Tower.jpg")], to: boards.pictures(for: topic))
		try await draw(model, name: "pictures-topic", showing: "Two more")

		boards.setDraft(Boards.Draft(title: "Sails", text: "All of them"), for: board)
		try await add([(TestPicture.photo(width: 3000, height: 2000), "Sail.jpg")], to: boards.pictures(for: board))
		try await draw(SheetView(model: model, sheet: .newTopic(session, board)).background(.background), name: "pictures-new-topic", size: NSSize(width: 600, height: 480),
			showing: ["New Topic", "Keep the original"])

		// The board goes, and with it the topic with a reply that was not sent.
		try await boards.save(BoardChanges(name: "Party"), of: nil)
		boards.select(try XCTUnwrap(boards.boards.first { $0.board.name == "Party" }).id)
		boards.delete(board)
		try await wait { boards.lostDrafts.count == 1 }
		try await draw(model, name: "pictures-board-gone", showing: "Is Gone", "Copy My Text", "Copy My Pictures")
	}

	/// Text with all formats, in the chat with its looks, in messages, in the topic and while it is written.
	func testFormattedText() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: [])
		let answers = server.answer(agreement: "x1 draft=1 entries=1 change=1 style=1",
			parameters: "protocol=1.2 command=262144 text=65536 lines=100 styles=256")

		defer { answers.cancel() }

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.canInspect == true && model.sessions.first?.publicChat.people.isEmpty == false }

		let session = model.sessions[0], chat = session.publicChat

		func text(_ parts: [(String, String?)]) -> String {
			var string = "", styles: [String] = []

			for (part, kinds) in parts {
				let place = "\(string.utf8.count),\(part.utf8.count)"

				styles += (kinds ?? "").split(separator: " ").map { kind in
					let kind = kind.split(separator: ":", maxSplits: 1)

					return "\(kind[0]):\(place)" + (kind.count > 1 ? ":\(kind[1])" : "")
				}
				string += part
			}

			return "\(string)|style=\(styles.joined(separator: " "))"
		}

		let colors = TextColor.allCases.flatMap { [($0.rawValue, "color:\($0.rawValue)"), (" ", nil)] }
		let mixed = text([("Bold", "bold"), (", ", nil), ("italic", "italic"), (", ", nil), ("both", "bold italic"), (", ", nil), ("struck", "strike"),
			(" and ", nil), ("open recordings", "code"), (" with a ", nil), ("link", "link:https://www.example.com/lighthouse"), (", ", nil),
			("bold one", "bold link:https://www.example.com/"), (" :-)", nil)])
		let quote = text([("The recordings are in the archive, and those who want can listen to all of them there before the walk begins.\nSee you!", "quote"),
			("\nThanks, I found them.", nil)])
		let list = text([("To bring:", nil), ("\n", nil), ("Microphones", "item"), ("\n", nil), ("Tea, in the big can that does not leak, and enough cups for all who come along this time", "item"),
			("\n", nil), ("Sugar", "item:2"), ("\n", nil), ("First the pier", "number"), ("\n", nil), ("then the ", nil), ("lighthouse", "bold")])
		let code = text([("#!/bin/sh\n\nfor file in *.wav; do\n    lame \"$file\"\ndone", "pre")])

		for message in [
			"302 1|8|0|0|0|Mira|mira|||Mixing the harbor recordings||member=1|extended=1",
			"341 1|Mira|mira||\(Date.now.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon)))|" + text([("Lighthouse walk", "bold"), (" on ", nil), ("Friday", "color:red")]),
			"300 1|8|\(mixed)", "300 1|8|Nothing special here", "300 1|8|\(text(colors))", "300 1|8|\(quote)", "300 1|9|\(list)", "300 1|8|\(code)",
			"301 1|8|" + text([("is ", nil), ("very", "bold"), (" happy", "color:green")]),
			"305 8|\(mixed)", "305 8|\(quote)", "305 8|\(list)", "305 8|\(code)", "305 8|\(text(colors))",
		] {
			try server.send(message)
		}

		try await wait { session.messages.conversations.first?.messages.count == 5 }

		let draft = FormattedText(received: "Bring warm clothes\nand the map\nFriday at eight", style: "bold:6,4 item:0,18 item:19,11 color:31,6:magenta code:41,5")

		chat.draft = draft
		try await draw(model, name: "formatted-chat", showing: "open recordings", "Lighthouse walk", "Friday at eight")
		model.settings.chatAppearance.isCompact = true
		model.settings.chatOptions = ChatOptions(showsTimes: true, showsSmileys: true,
			highlights: [Highlight(text: "archive", color: ChatAppearance.Color(red: 1, green: 0.6, blue: 0))])
		try await draw(model, name: "formatted-compact", showing: "open recordings")
		model.settings.chatAppearance = ChatAppearance(fontName: "Menlo", textSize: 12,
			textColor: ChatAppearance.Color(red: 0.6, green: 1, blue: 0.7), backgroundColor: ChatAppearance.Color(red: 0, green: 0.1, blue: 0.2))
		try await draw(model, name: "formatted-own-colors", showing: "open recordings")
		model.settings.chatAppearance = ChatAppearance()
		model.settings.chatOptions = ChatOptions()

		session.messages.selection = session.messages.conversations[0].id
		session.reply(FormattedText(received: "Yes, all of it!", style: "bold:0,3 color:5,3:blue"), to: session.messages.conversations[0])
		model.show(.messages, of: session)
		try await draw(model, name: "formatted-messages", showing: "Yes, all of it!")
		try await draw(SheetView(model: model, sheet: .topic(session, chat)).background(.background), name: "formatted-topic", size: NSSize(width: 500, height: 300),
			showing: ["Lighthouse walk"])

		let formatter = TextFormatter(font: .systemFont(ofSize: 15))

		try await draw(LinkEditor(formatter: formatter).background(.background), name: "formatted-link", size: NSSize(width: 500, height: 300))
		model.close(session)
	}

	/// All pages of a server, with what a scripted server says.
	func testSession() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: ["Owls"])

		model.form.address = server.address.hostAndPort
		model.connect()
		while let command = await server.nextCommand(), command != "HELLO" {}

		for message in [
			"200 Wired/1.4 (macOS; 27.0; arm64)|1.1|Harbor Lights|Field recordings, zines and quiet conversation|2026-12-24T13:31:00+01:00|14|149700000",
			"201 9", "202 Pong", "602 1|1|1|1|1|1|0|0|0|0|0|0|0|0|0|1|1|0|0|0|0|0|1",
			"310 1|7|0|1|0|Mira|mira|127.0.0.1|localhost|Mixing the harbor recordings|",
			"310 1|8|0|0|0|Noor|noor|127.0.0.1||Uploading photos|",
			"310 1|9|0|1|0|Alex|alex|127.0.0.1||Keeping the lights on|",
			"310 1|10|1|0|0|Tomás|tomas|127.0.0.1|localhost||",
			"310 1|11|1|0|0|Juniper|juniper|127.0.0.1||Just looking around|",
			"310 1|12|1|0|0|Okapi|okapi|127.0.0.1||Back at eight|",
			"311 1", "341 1|Mira|mira|127.0.0.1|2026-12-24T12:00:00+01:00|Listening session on Friday at 20:00",
			"300 1|7|Morning everyone. The new field recordings are in Audio/Field Recordings.",
			"300 1|10|Nice, grabbing them now",
			"300 1|11|Is the zine finished?",
			"300 1|7|Almost! The draft is in Documents, comments are welcome :-) The last pages still need somebody who reads them with care, and the table of contents is not up to date either.",
			"300 1|12|See http://www.example.com/harbor for the old issues",
			"301 1|10|puts the kettle on",
			"300 1|9|Thanks Mira, they sound wonderful!",
			"303 1|12", "302 1|12|1|0|0|Okapi|okapi|127.0.0.1||Back at eight|",
			// Around the lists of users and news.
			"202 Pong", "202 Pong", "202 Pong",
			"320 Mira|2026-12-24T10:58:00+01:00|The archive has moved to a larger disk. If you miss something, please send me a message.",
			"320 Tomás|2026-12-23T10:58:00+01:00|Listening session on Friday at 20:00 in the public chat.\nBring one track each, see https://www.example.com/tracks",
			"320 Noor|2026-12-21T11:58:00+01:00|Photos from the lighthouse walk are in Pictures. Thanks to everyone who came!",
			"321 Done", "202 Pong",
			"309 7|The server restarts at midnight.",
			"305 10|Can I bring a friend on Friday?",
			"305 8|The photos from the lighthouse walk are in Pictures now.",
			"305 8|I left out the blurry ones. The best one is Lighthouse.jpg, maybe for the cover? See https://www.example.com/cover",
		] {
			if message == "202 Pong" {
				while let command = await server.nextCommand(), command != "PING" {}
			}

			try server.send(message)
		}

		try await wait { model.sessions.first?.messages.unreadCount == 4 }

		let session = model.sessions[0]
		let people = session.publicChat.people

		session.publicChat.selection = people[0].id
		XCTAssertEqual(model.page, .session(session.id, .chat))
		try await draw(model, name: "chat", showing: "Mixing the har", "Tomás", "puts the kettle on", "Listening session on Friday")

		model.settings.chatAppearance = ChatAppearance(fontName: "Menlo", textSize: 12,
			textColor: ChatAppearance.Color(red: 0.6, green: 1, blue: 0.7), backgroundColor: ChatAppearance.Color(red: 0, green: 0.1, blue: 0.2),
			isCompact: true)
		try await draw(model, name: "chat-compact", showing: "Mira: Morning everyone")
		model.settings.chatOptions = ChatOptions(showsTimes: true, showsSmileys: true,
			highlights: [Highlight(text: "zine", color: ChatAppearance.Color(red: 1, green: 0.6, blue: 0))])
		try await draw(model, name: "chat-options", showing: "Mira: Morning everyone")
		model.settings.chatAppearance = ChatAppearance()
		model.settings.chatOptions = ChatOptions()

		session.inspect(people[3])
		while let command = await server.nextCommand(), command != "INFO 10" {}
		try server.send("202 Pong")
		try server.send("308 10|1|0|0|Tomás|tomas|127.0.0.1|localhost|Wired Client/1.4 (macOS; 27.0; arm64) (Darwin 27)|TLS_AES_256_GCM_SHA384|256|2026-12-24T13:31:00+01:00|2026-12-24T14:31:00+01:00|/Audio/Mixtape 14.m4a\u{1E}2700000\u{1E}39100000\u{1E}391200|||")
		while let command = await server.nextCommand(), command != "PING" {}
		try server.send("202 Pong")
		try await wait { session.inspectedInfo != nil && !session.isLoadingUserInfo }
		try await draw(model, name: "user-info", showing: "Mixtape 14.m4a", "Wired Client 1.4 on macOS 27.0 (arm64)", "256 bits")

		// The answer is missing.
		session.inspect(people[1])
		while let command = await server.nextCommand(), command != "INFO 8" {}
		try server.send("202 Pong")
		try server.send("512 Client Not Found")
		while let command = await server.nextCommand(), command != "PING" {}
		try server.send("202 Pong")
		try await wait { !session.isLoadingUserInfo }
		try await draw(model, name: "user-info-failed", showing: "could not be loaded", "Try Again")
		session.inspect(nil)

		session.messages.selection = session.messages.conversations[0].id
		session.reply("Yes, that one!", to: session.messages.conversations[0])
		model.show(.messages, of: session)
		try await draw(model, name: "messages", showing: "Yes, that one!", "Broadcast to")
		model.show(.news, of: session)
		try await draw(model, name: "news", showing: "The archive has moved", "Photos from the lighthouse walk")

		try server.send("331 40|7")
		try server.send("331 41|8")
		try await wait { session.invitations.count == 2 }
		try await draw(model, name: "invitations", showing: "Mira and Noor invite you", "2 invitations")
		session.accept(session.invitations[0])

		for message in [
			"310 40|7|0|1|0|Mira|mira|127.0.0.1|localhost||", "310 40|9|0|1|0|Alex|alex|127.0.0.1|||", "311 40",
			"300 40|7|I wanted to ask you about the zine before Friday", "300 40|9|Sure, what do you need?",
			"300 40|7|Two pages about the lighthouse walk would be great",
		] {
			try server.send(message)
		}

		try await wait { session.privateChats[0].transcript.entries.count == 3 }
		XCTAssertEqual(model.page, .session(session.id, .privateChat(session.privateChats[0].id)))
		try await draw(model, name: "private-chat", showing: "Sure, what do you need?", "Private Chat")

		try server.send("203 \(try banner().base64EncodedString())")
		try await wait { session.banner != nil }

		for (sheet, name) in [
			(AppModel.Sheet.serverInfo(session), "server-info"), (.topic(session, session.publicChat), "topic"),
			(.newsPost(session), "news-post"), (.broadcast(session), "broadcast"),
		] {
			try await draw(SheetView(model: model, sheet: sheet).background(.background), name: name, size: NSSize(width: 500, height: 480))
		}

		// Noor leaves, which ends the conversation.
		try server.send("303 1|8")
		try await wait { session.recipient(of: session.messages.conversations[0]) == nil }
		model.show(.messages, of: session)
		try await draw(model, name: "messages-left", showing: "Noor has left")

		// The user has read the chat to here.
		model.show(.chat, of: session)
		model.isWindowActive = true
		model.show(.news, of: session)
		XCTAssertNil(session.publicChat.firstUnreadID)
		try server.send("300 1|7|The first line after a pause")
		try await wait { session.publicChat.firstUnreadID != nil }
		// Whoever leaves the window has seen the end of the chat, and the window of the image is never active.
		model.isWindowActive = false
		model.show(.chat, of: session)
		session.submit("/whatever", in: session.publicChat)
		try await draw(model, name: "chat-unread", showing: "The first line after a pause", "Unknown command")

		// The user reads the beginning while somebody says something.
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1180, height: 760)
		let textView = session.publicChat.transcriptController.textView

		// The button is above what is said, as notes in the middle around it would make it hard to read.
		try (0..<5).forEach { try server.send("300 1|7|Line \($0)") }
		try await wait { textView.string.contains("Line 4") }
		(0..<60).forEach { session.publicChat.note("Note \($0)") }
		try await wait { textView.string.contains("Note 59") && textView.window != nil && textView.visibleRect.height > 100 }
		textView.scroll(.zero)
		try server.send("300 1|7|A line below")
		try await wait { session.publicChat.newLineCount == 1 }
		window.contentView = nil
		try await draw(model, name: "chat-new-lines", showing: "1 new", "Morning everyone")
		session.publicChat.transcriptController.scrollToEnd()
		try server.closeConnection()
		try await wait { !session.isConnected }
		try await draw(model, name: "lost", showing: "Lost connection to Harbor Lights", "unexpectedly")
		session.reconnect()
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.send("200 a|1.1|Harbor Lights")
		while let command = await server.nextCommand(), !command.hasPrefix("PASS") {}
		try server.send("510 Login Failed")
		try await wait { session.isLoginRefused }
		try await draw(model, name: "lost-refused", showing: "rejected", "Connect Again")
		model.close(session)
	}

	private func banner() throws -> Data {
		let image = NSImage(size: NSSize(width: 200, height: 32), flipped: false) { bounds in
			NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: bounds, angle: 0)

			return true
		}

		return try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]))
	}

	private func waitForList(_ session: Session) async throws {
		try await wait { session.files.columns.allSatisfy { session.files.listings[$0].map { !$0.isLoading } == true } }
	}

	func testFiles() async throws {
		let model = try makeModel(bookmarks: ["Owls"])
		let (session, _, _) = try await connect(model, files: [
			("Audio/", 0), ("Audio/Field Recordings/", 0), ("Audio/Field Recordings/Harbor at dawn.aiff", 48_200_000),
			("Audio/Field Recordings/Rain on the roof.aiff", 31_900_000), ("Audio/Mixtape 14.m4a", 39_100_000), ("Audio/Mixtape 15.m4a", 36_700_000),
			("Documents/", 0), ("Documents/House Rules.txt", 2200), ("Documents/Zine draft.pdf", 5_400_000), ("Empty Shelf/", 0),
			("Pictures/", 0), ("Pictures/Lighthouse.jpg", 3_100_000), ("Software/", 0), ("Welcome.txt", 135),
		])
		let files = session.files

		model.show(.files, of: session)
		files.loadIfNeeded()
		try await waitForList(session)
		files.selection = ["/Pictures"]
		try await wait { files.details.info != nil }
		files.change(try XCTUnwrap(files.details.info), name: "Pictures", kind: .folder, comment: "Lighthouse walk")
		try await wait { files.details.info?.comment == "Lighthouse walk" }
		try await draw(model, name: "files", showing: "Empty Shelf", "Uploads Folder", "Welcome.txt", "135", "Pictures", "Lighthouse walk", "1 item")

		files.selection = ["/Audio", "/Documents", "/Welcome.txt"]
		try await draw(model, name: "files-several", showing: "3 items", "Don't Change")

		model.settings.filesStyle = .columns
		files.select(["/Audio"], inColumn: "/")
		try await waitForList(session)
		files.select(["/Audio/Field Recordings"], inColumn: "/Audio")
		try await waitForList(session)
		files.select(["/Audio/Field Recordings/Harbor at dawn.aiff"], inColumn: "/Audio/Field Recordings")
		try await wait { files.details.info != nil }
		try await draw(model, name: "files-columns", showing: "Mixtape 14.m4a", "Rain on the roof.aiff", "Checksum", "Audio")

		model.settings.filesStyle = .list
		files.open("/Empty Shelf")
		try await waitForList(session)
		try await draw(model, name: "files-empty", showing: "No Files", "0 items")
		try await draw(SheetView(model: model, sheet: .newFolder(session, folder: "/")).background(.background), name: "new-folder", size: NSSize(width: 420, height: 240),
			showing: ["New Folder", "Create"])

		model.show(.search, of: session)
		try await draw(model, name: "search-before", showing: "Search This Server")
		session.search.text = "mix"
		session.search.start()
		try await wait { session.search.results.count == 2 }
		session.search.selection = ["/Audio/Mixtape 14.m4a"]
		try await draw(model, name: "search", showing: "Mixtape 15.m4a", "Audio", "Where", "2 items")
		session.search.text = "zzz"
		session.search.start()
		try await wait { session.search.searchedText == "zzz" }
		try await draw(model, name: "search-nothing", showing: "No Results for")
		model.close(session)
	}

	func testAccounts() async throws {
		let model = try makeModel(bookmarks: ["Owls"])
		let (session, _, _) = try await connect(model, files: [])
		let accounts = session.accounts
		var members = Privileges()

		members.getUserInfo = true
		members.download = true
		members.upload = true
		members.downloadSpeedLimit = 200 * 1024
		try await session.perform([.createGroup(GroupAccount(name: "members", privileges: members)),
			.createGroup(GroupAccount(name: "friends", privileges: members))])
		try await session.perform([("mira", ""), ("noor", "members"), ("tomas", "friends")].map { name, group in
			.createUser(UserAccount(name: name, password: PasswordHash(password: name), group: group, privileges: members))
		})
		model.show(.accounts, of: session)
		accounts.load()
		try await wait { accounts.list.count == 7 }
		try await draw(model, name: "accounts-none", showing: "5 users, 2 groups", "No account selected", "Group")

		accounts.go(to: .select([AccountID(kind: .user, name: "mira")]))
		try await wait { accounts.editor != nil }
		try await draw(model, name: "accounts-user", showing: "Elevate Privileges", "View Drop Boxes", "200", "No limit", "Select All")
		accounts.editor?.passwordChange = .new("harbor")
		accounts.editor?.set(\.broadcast, to: true)
		try await draw(model, name: "accounts-changed", showing: "Save")
		accounts.revert()

		accounts.go(to: .select([AccountID(kind: .user, name: "noor")]))
		try await wait { accounts.editor?.groupPrivileges != nil }
		try await draw(model, name: "accounts-with-group", showing: "The group decides the privileges")
		accounts.editor?.groupPrivileges = nil
		labels = []
		try await draw(model, name: "accounts-group-loading", showing: "The group decides the privileges")
		XCTAssertFalse(labels.contains("Get User Info"))
		accounts.editor?.group = "gone"
		accounts.readGroup()
		try await wait { accounts.editor?.isGroupUnavailable == true }
		model.alerts.dismiss()
		try await draw(model, name: "accounts-group-missing", showing: "could not be loaded", "Try Again")
		accounts.revert()
		accounts.go(to: .select([AccountID(kind: .group, name: "members")]))
		try await wait { accounts.editor?.id.kind == .group }
		try await draw(model, name: "accounts-group", showing: "members")
		accounts.go(to: .create)
		try await draw(model, name: "accounts-new", showing: "Create", "No password")
		accounts.go(to: .select([AccountID(kind: .user, name: "mira"), AccountID(kind: .user, name: "noor")]))
		try await draw(model, name: "accounts-several", showing: "2 accounts selected")

		// Nothing tells of what a server for Wired 1.1 doesn't have.
		if isEnglish {
			XCTAssertTrue(labels.contains("Privileges"))

			for text in ["Rights", "Invitation Codes", "Sysop Pages"] {
				XCTAssertFalse(labels.contains { $0.hasPrefix(text) }, text)
			}
		}

		let person = session.publicChat.people[0]

		try await draw(SheetView(model: model, sheet: .kick(person, session)).background(.background), name: "kick", size: NSSize(width: 460, height: 220),
			showing: ["Kick", "Message"])
		try await draw(SheetView(model: model, sheet: .ban(person, session)).background(.background), name: "ban", size: NSSize(width: 460, height: 270),
			showing: ["can't come back", "for example in an office"])
		model.close(session)
	}

	func testSettings() async throws {
		let model = try makeModel(bookmarks: ["Harbor", "Owls"])

		model.settings.trackers = [TrackerBookmark(name: "Lighthouse Tracker", address: ServerAddress(host: "tracker.example.com", port: 2002))]
		model.settings.chatOptions.highlights = [Highlight(text: "zine", color: ChatAppearance.Color(red: 0.85, green: 0.35, blue: 0))]
		model.settings.chatAppearance.textColor = ChatAppearance.Color(red: 0.6, green: 1, blue: 0.7)
		model.settings.ignoredUsers = [IgnoredUser(nick: "Gull", login: "guest", address: "192.0.2.7")]
		model.settings.downloadFolder = URL(filePath: "/Users/Shared/Downloads")

		for (page, name, text) in [
			(SettingsView.Page.general, "general", "Application Language"), (.profile, "profile", "Choose Picture"), (.bookmarks, "bookmarks", "Connect when Wired Classic starts"),
			(.connections, "connections", "Ask before disconnecting"), (.chat, "chat", "Highlighted Words"),
			(.notifications, "notifications", "Highlighted Chat Received"), (.files, "files", "Download folder"),
			(.trackers, "trackers", "tracker.example.com"),
		] {
			model.settingsPage = page
			try await draw(SettingsView(model: model), name: "settings-\(name)", size: NSSize(width: SettingsView.size.width, height: SettingsView.size.height), showing: [text])
		}

		model.settingsPage = .general
		model.language.select(isEnglish ? "ja" : "en")
		try await draw(SettingsView(model: model), name: "settings-general-changed", size: NSSize(width: SettingsView.size.width, height: SettingsView.size.height),
			showing: ["The language changes when", "Restart Application"])

		// All of the page that is longer than the window.
		try await draw(ChatSettings(settings: model.settings, edits: model.unfinishedEdits).formStyle(.grouped), name: "settings-chat-all", size: NSSize(width: 630, height: 920),
			showing: ["Ignored Users", "Address: 192.0.2.7", "Stop Ignoring"])
	}

	func testIgnoreRuleForm() async throws {
		let model = try makeModel(bookmarks: [])

		try await draw(IgnoreRuleForm(settings: model.settings, original: IgnoredUser(nick: "Gull", login: "", address: "")).background(.background),
			name: "ignore-rule", size: NSSize(width: 340, height: 320), showing: ["Edit Ignored User", "Gull", "Address"])
	}

	func testImport() async throws {
		let model = try makeModel(bookmarks: [])
		let old = try XCTUnwrap(OldSettings(FakeOldClient.usualPreferences()))

		try await draw(SheetView(model: model, sheet: .importSettings(old)).background(.background), name: "import", size: NSSize(width: 480, height: 380),
			showing: ["Import from Wired Classic 1.4", "3 bookmarks", "2 trackers", "2 trusted certificates", "Don't Import"])
	}

	func testTrackers() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel(bookmarks: ["Owls"], browser: FakeBrowser([
			LocalServer(name: "Attic", domain: "local."), LocalServer(name: "Harbor Lights", domain: "local."),
		]))

		model.addTracker(name: "Lighthouse Tracker", address: server.address)

		let tracker = model.tracker(for: model.settings.trackers[0])

		tracker.load()
		while let command = await server.nextCommand(), command != "HELLO" {}

		for message in [
			"200 a|1.0|Lighthouse|", "710 Regional", "710 Regional/Europe", "710 Music", "711 Done",
			"720 Regional/Europe|wired://harbor.example.com/|Harbor Lights|12|12500000|1|1|1482|149700000000|Field recordings, zines and quiet conversation",
			"720 Music|wired://owls.example.com:3000/|Night Owls|7|1250000|0|1|312|48200000000|Mixtapes until late",
			"720 Regional|wired://attic.example.com/|The Attic|0|0|1|0|0|0|", "721 Done",
		] {
			try server.send(message)
		}

		try await wait { tracker.isLoaded }
		tracker.selection = 0
		try await draw(model, name: "tracker", showing: "Lighthouse Tracker", "3 servers", "Mixtapes until late", "149.7", "Regional/Europe", "Guests")
		tracker.searchText = "zzz"
		try await draw(model, name: "tracker-nothing", showing: "No Results for")
		tracker.searchText = ""

		model.page = .localServers
		try await draw(model, name: "local-servers", showing: "Attic", "Harbor Lights", "On This Network")
		try await draw(SheetView(model: model, sheet: .newTracker(address: "tracker.example.com")).background(.background), name: "new-tracker",
			size: NSSize(width: 420, height: 260), showing: ["Add Tracker"])
		try await draw(SheetView(model: model, sheet: .newTracker(address: "a b:x")).background(.background), name: "new-tracker-invalid",
			size: NSSize(width: 420, height: 320), showing: ["not a valid address"])

		let lonelyModel = try makeModel(bookmarks: [], browser: FakeBrowser([]))

		lonelyModel.page = .localServers
		try await draw(MainView(model: lonelyModel), name: "local-servers-none", size: NSSize(width: 860, height: 480),
			showing: ["No Servers on This Network"])
	}

	func testTransfers() async throws {
		let model = try makeModel(bookmarks: ["Owls"])
		let (session, server, _) = try await connect(model, files: [
			("House Rules.txt", 2200), ("Mixtape 14.m4a", 20_000_000_000), ("Mixtape 15.m4a", 3_670_000), ("Short story.txt", 4_000_000),
			("Pictures/", 0), ("Pictures/Lighthouse.jpg", 3100), ("Pictures/Harbor.jpg", 5100),
		])
		let transfers = session.transfers

		model.show(.transfers, of: session)
		try await draw(model, name: "transfers-none", showing: "No Transfers")
		model.show(.messages, of: session)
		try await draw(model, name: "messages-none", showing: "No Messages")
		model.show(.transfers, of: session)
		transfers.download(try file("/House Rules.txt"))
		transfers.download(try file("/Pictures", kind: .folder))
		try await wait { transfers.unfinished.isEmpty }
		transfers.recoveryDelays = []
		try await server.order("cut 2000000")
		transfers.download(try file("/Short story.txt"))
		try await wait { transfers.transfers[2].state == .disconnected }
		model.alerts.dismiss()
		model.settings.queuesTransfers = true
		// The large file must not really fill the disk.
		try await server.order("slow 4000000")
		transfers.download(try file("/Mixtape 14.m4a"))
		transfers.download(try file("/Mixtape 15.m4a"))

		let running = transfers.transfers[3]

		try await wait { running.transferred > 1_000_000 }
		transfers.pause(running)
		transfers.start(running)
		try await wait { running.state == .running && running.speed > 0 && transfers.transfers[4].state == .finished }
		XCTAssertTrue(!isEnglish || running.statusDescription.hasSuffix(" left"), running.statusDescription)
		transfers.download(try file("/Welcome.txt"))
		try await draw(model, name: "transfers", showing: "Mixtape 14.m4a", "Queued", "Show in Finder", "of 20 GB", "Interrupted", "2 files")
		model.show(.news, of: session)
		try await draw(model, name: "transfer-strip", showing: "of 20 GB", "1 queued")

		// Only a running transfer is worth a question.
		model.remove(running, of: session)

		guard case .removeTransfer(let transfer, _) = model.question else { return XCTFail("no question") }

		XCTAssertTrue(transfer === running && transfers.transfers.contains { $0 === running })
		model.question = nil
		model.remove(transfers.transfers[2], of: session)
		XCTAssertNil(model.question)
		XCTAssertEqual(transfers.transfers.count, 5)
		transfers.remove(running)
		await running.work?.value
		model.close(session)
	}

	/// The reason why an upload was stopped, with what the user can do.
	func testOutdatedUpload() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, server, _) = try await connect(model, files: [])
		let source = try makeFolder("Source").appending(path: "Lighthouse walk.aiff")

		session.transfers.recoveryDelays = []
		try Data(count: 4_000_000).write(to: source)
		try await server.order("cut 2000000")
		session.transfers.upload(source, to: "/")

		let transfer = session.transfers.transfers[0]

		try await wait { transfer.state == .disconnected }
		model.alerts.dismiss()
		try Data(count: 5_000_000).write(to: source)
		session.transfers.start(transfer)
		try await wait { transfer.state == .stopped }
		model.alerts.dismiss()
		model.show(.transfers, of: session)
		try await draw(model, name: "transfer-outdated", showing: "Stopped", "To send it from the beginning", "with another name")
		model.close(session)
	}

	func testPreviews() async throws {
		let folder = try makeFolder("Preview")

		func draw(_ data: Data, _ name: String, _ kind: PreviewKind, showing texts: String...) async throws {
			let url = folder.appending(path: name)

			try data.write(to: url)
			try await self.draw(PreviewView(url: url, kind: kind), name: "preview-\(name)", size: Previews.size,
				isPaper: [.text, .richText].contains(kind), showing: texts)
		}

		let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
		let picture = try XCTUnwrap(page.bitmapImageRepForCachingDisplay(in: page.bounds))

		page.appearance = NSAppearance(named: .aqua)
		page.textContainerInset = NSSize(width: 40, height: 40)
		page.font = .systemFont(ofSize: 24)
		page.string = "Lighthouse walk"
		page.cacheDisplay(in: page.bounds, to: picture)

		try await draw(Data("<b>Plain</b> text\nof two lines".utf8), "page.html", .text, showing: "<b>Plain</b>")
		try await draw(Data([0x43, 0x61, 0x66, 0xE9]) + Data(" menu".utf8), "latin.txt", .text, showing: "menu")
		try await draw(Data(#"{\rtf1\ansi Rich \b words}"#.utf8), "note.rtf", .richText, showing: "Rich words")
		// The system doesn't draw what is on a page into the image, only the page.
		try await draw(page.dataWithPDF(inside: page.bounds), "page.pdf", .document)
		try await draw(XCTUnwrap(picture.representation(using: .png, properties: [:])), "picture.png", .image, showing: "Lighthouse walk")
		try await draw(Data("nonsense".utf8), "broken.png", .image, showing: "can't be shown")
		try await draw(Data("nonsense".utf8), "broken.pdf", .document, showing: "can't be shown")
	}
}
