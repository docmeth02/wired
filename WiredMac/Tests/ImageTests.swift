import SwiftUI
import Vision
import XCTest

@testable import WiredMacKit

/// Draws the window without showing it. If WIRED_MAC_IMAGES names a folder, the images are saved there.
final class ImageTests: ViewTestCase {
	private let isEnglish = Locale.current.language.languageCode == .english
	/// What VoiceOver was told in the test.
	private var labels: Set<String> = []
	private let folder = ProcessInfo.processInfo.environment["WIRED_MAC_IMAGES"].map { URL(filePath: $0) }

	/// What VoiceOver tells an application, so that all elements are there.
	override func setUp() async throws {
		try await super.setUp()
		NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
	}

	/// The other tests only check texts in English, so this one checks that the language is used at all.
	func testLanguage() async throws {
		let language = try XCTUnwrap(ProcessInfo.processInfo.environment["WIRED_MAC_LANGUAGE"], "run this with ctest")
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

	/// Checks that the texts can be read in English, and that VoiceOver has something to say about each element. Text on
	/// paper is light in both appearances.
	private func draw(_ view: some View, name: String, size: NSSize, isPaper: Bool = false, showing texts: [String] = [], line: UInt = #line) async throws {
		for appearance in isEnglish || folder != nil ? [NSAppearance.Name.aqua, .darkAqua] : [.aqua] {
			let hostingView = NSHostingView(rootView: view)

			hostingView.sceneBridgingOptions = .all

			let window = openWindow(hostingView, width: size.width, height: size.height,
				styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])

			// The chat has only one text view, which a window keeps as long as it has the view around it.
			defer {
				window.close()
				window.contentView = nil
			}
			window.appearance = NSAppearance(named: appearance)

			let (image, shownText) = try await finishedImage(of: XCTUnwrap(window.contentView?.superview), showing: isEnglish ? texts : [])
			let background = try XCTUnwrap(image.colorAt(x: image.pixelsWide - 20, y: image.pixelsHigh - 6)?.usingColorSpace(.sRGB))

			XCTAssertEqual(background.brightnessComponent > 0.5, isPaper || appearance == .aqua, "\(name) \(appearance.rawValue)")

			if let folder {
				let file = folder.appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png")

				try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
			}

			for text in texts where isEnglish {
				XCTAssertTrue(shownText.contains(text), "\(name): no \(text) in \(shownText)", line: line)
			}

			if appearance == .aqua {
				try await checkAccessibility(of: window, name: name, line: line)
			}
		}
	}

	/// The image as soon as it has all texts and doesn't change any more, or as it is after some seconds.
	private func finishedImage(of view: NSView, showing texts: [String]) async throws -> (image: NSBitmapImageRep, text: String) {
		let deadline = ContinuousClock.now + .seconds(10)
		var last: Data?
		var sameCount = 0

		while true {
			try await Task.sleep(for: .milliseconds(50))

			let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			fillSelections(in: view)
			view.cacheDisplay(in: view.bounds, to: image)

			let data = image.tiffRepresentation
			let isLate = ContinuousClock.now > deadline

			sameCount = data == last ? sameCount + 1 : 0
			last = data

			// Something may always move, such as a transfer.
			guard sameCount >= 3 || isLate else { continue }

			let text = texts.isEmpty ? "" : try image.readText()

			if isLate || texts.allSatisfy(text.contains) {
				return (image, text)
			}
		}
	}

	/// The system leaves a selection with a blurred background black in an image, also in its own tables.
	private func fillSelections(in view: NSView) {
		if let effectView = view as? NSVisualEffectView, effectView.material == .selection, !effectView.isHidden {
			let box = NSBox(frame: effectView.frame)

			box.boxType = .custom
			box.borderWidth = 0
			box.cornerRadius = 8
			box.fillColor = .unemphasizedSelectedContentBackgroundColor
			effectView.superview?.addSubview(box, positioned: .below, relativeTo: effectView)
			effectView.isHidden = true
		} else {
			view.subviews.forEach(fillSelections)
		}
	}

	/// VoiceOver needs a name for everything that can be used, and for pictures.
	private func checkAccessibility(of window: NSWindow, name: String, line: UInt) async throws {
		let roles: Set<NSAccessibility.Role> = [.button, .checkBox, .colorWell, .disclosureTriangle, .image, .incrementor, .menuButton, .outline,
			.popUpButton, .progressIndicator, .radioButton, .radioGroup, .slider, .table, .textArea, .textField]
		var count = 0

		func walk(_ element: NSObject, path: String) {
			let role = element.accessibilityText("accessibilityRole", .role).map(NSAccessibility.Role.init)
			let label = element.accessibilityText("accessibilityLabel", .description) ?? element.accessibilityText("accessibilityTitle", .title)
			let path = "\(path)/\(role?.rawValue ?? "?")\(label.map { " “\($0)”" } ?? "")"

			count += 1
			label.map { _ = labels.insert($0) }

			// The system describes the buttons of a window, search fields and the triangles of a list.
			if let role, roles.contains(role), role != .disclosureTriangle || !path.contains("AXOutline"), !["NSTheme", "SearchField"].contains(where: String(describing: type(of: element)).contains) {
				XCTAssertFalse(label?.isEmpty ?? true, "\(name): no label for \(path)", line: line)
			}

			if role == .incrementor {
				XCTAssertNotNil(element.accessibilityText("accessibilityValueDescription", .valueDescription), "\(name): no value for \(path)", line: line)
			}

			// Their parts belong to the system.
			for child in role == .scrollBar || role == .incrementor ? [] : element.accessibilityElements {
				walk(child, path: path)
			}
		}

		// The labels of fields are only there after somebody has asked for them.
		_ = window.accessibilityElements
		count = 0
		try await Task.sleep(for: .milliseconds(50))
		walk(window, path: "")
		XCTAssertGreaterThan(count, 5, "\(name): no elements", line: line)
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
		try await draw(model, name: "messages", showing: "Yes, that one!", "Broadcast to everyone")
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

		model.show(.chat, of: session)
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
		try await draw(model, name: "files-empty", showing: "No files")
		try await draw(SheetView(model: model, sheet: .newFolder(session, folder: "/")).background(.background), name: "new-folder", size: NSSize(width: 420, height: 240),
			showing: ["New Folder", "Create"])

		session.search.text = "mix"
		session.search.start()
		try await wait { session.search.results.count == 2 }
		session.search.selection = ["/Audio/Mixtape 14.m4a"]
		model.show(.search, of: session)
		try await draw(model, name: "search", showing: "Mixtape 15.m4a", "Audio", "Where", "2 items")
		session.search.text = "zzz"
		session.search.start()
		try await wait { session.search.searchedText == "zzz" }
		try await draw(model, name: "search-nothing", showing: "Nothing found")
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

		let person = session.publicChat.people[0]

		try await draw(SheetView(model: model, sheet: .kick(person, session)).background(.background), name: "kick", size: NSSize(width: 460, height: 220),
			showing: ["Kick", "Message"])
		try await draw(SheetView(model: model, sheet: .ban(person, session)).background(.background), name: "ban", size: NSSize(width: 460, height: 220),
			showing: ["can't come back"])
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
			(SettingsView.Page.profile, "profile", "Choose Picture"), (.bookmarks, "bookmarks", "Connect when Wired starts"),
			(.connections, "connections", "Ask before disconnecting"), (.chat, "chat", "Highlighted Words"),
			(.notifications, "notifications", "Highlighted Chat Received"), (.files, "files", "Download folder"),
			(.trackers, "trackers", "tracker.example.com"),
		] {
			model.settingsPage = page
			try await draw(SettingsView(model: model), name: "settings-\(name)", size: NSSize(width: SettingsView.size.width, height: SettingsView.size.height), showing: [text])
		}

		// All of the page that is longer than the window.
		try await draw(ChatSettings(settings: model.settings).formStyle(.grouped), name: "settings-chat-all", size: NSSize(width: 630, height: 900),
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
			showing: ["Import from Wired Classic", "3 bookmarks", "2 trackers", "2 trusted certificates", "Don't Import"])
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
		try await draw(model, name: "tracker-nothing", showing: "No servers")
		model.page = .localServers
		try await draw(model, name: "local-servers", showing: "Attic", "Harbor Lights", "On This Network")
		try await draw(SheetView(model: model, sheet: .newTracker(address: "tracker.example.com")).background(.background), name: "new-tracker",
			size: NSSize(width: 420, height: 260), showing: ["Add Tracker"])
	}

	func testTransfers() async throws {
		let model = try makeModel(bookmarks: ["Owls"])
		let (session, server, _) = try await connect(model, files: [
			("House Rules.txt", 2200), ("Mixtape 14.m4a", 20_000_000_000), ("Mixtape 15.m4a", 3_670_000), ("Short story.txt", 4_000_000),
			("Pictures/", 0), ("Pictures/Lighthouse.jpg", 3100), ("Pictures/Harbor.jpg", 5100),
		])
		let transfers = session.transfers

		model.show(.transfers, of: session)
		try await draw(model, name: "transfers-none", showing: "No transfers")
		transfers.download(try file("/House Rules.txt"))
		transfers.download(try file("/Pictures", kind: .folder))
		try await wait { transfers.unfinished.isEmpty }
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
		transfers.remove(running)
		await running.work?.value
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

private extension NSBitmapImageRep {
	/// The text that can be read in the image, in one line.
	func readText() throws -> String {
		let request = VNRecognizeTextRequest()

		request.recognitionLanguages = ["en-US"]
		request.usesLanguageCorrection = false
		try VNImageRequestHandler(cgImage: try XCTUnwrap(cgImage)).perform([request])

		return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
	}
}

/// Elements of SwiftUI only have the methods for this, and rows of lists only the older attributes.
private extension NSObject {
	private func accessibilityObject(_ name: String, _ attribute: NSAccessibility.Attribute) -> Any? {
		let selector = Selector((name))

		if responds(to: selector), let object = perform(selector)?.takeUnretainedValue() {
			return object
		}

		let names = perform(NSSelectorFromString("accessibilityAttributeNames"))?.takeUnretainedValue() as? [String]

		guard names?.contains(attribute.rawValue) == true else { return nil }

		return perform(NSSelectorFromString("accessibilityAttributeValue:"), with: attribute.rawValue)?.takeUnretainedValue()
	}

	func accessibilityText(_ name: String, _ attribute: NSAccessibility.Attribute) -> String? {
		let object = accessibilityObject(name, attribute)

		return object as? String ?? (object as? NSAttributedString)?.string
	}

	/// The elements in this one that VoiceOver sees.
	var accessibilityElements: [NSObject] {
		NSAccessibility.unignoredChildren(from: accessibilityObject("accessibilityChildren", .children) as? [Any] ?? []) as? [NSObject] ?? []
	}
}
