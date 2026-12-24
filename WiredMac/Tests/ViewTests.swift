import SwiftUI
import Vision
import XCTest

@testable import WiredMacKit

/// Draws the window without showing it. If WIRED_MAC_IMAGES names a folder, the images are saved there.
final class ViewTests: ServerTestCase {
	private func makeModel(bookmarks: [String], browser: FakeBrowser = FakeBrowser()) throws -> AppModel {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))

		settings.profile = Profile(nick: "Alex", status: "Keeping the lights on")
		settings.bookmarks = bookmarks.map { name in
			Bookmark(name: name, address: ServerAddress(host: "\(name.lowercased()).example.com"), login: "guest")
		}

		return AppModel(settings: settings, certificates: certificates, passwords: TestPasswords(), serviceBrowser: browser)
	}

	/// Checks that the texts can be read in the window.
	private func draw(_ model: AppModel, name: String, showing texts: String..., line: UInt = #line) async throws {
		try await draw(MainView(model: model), name: name, size: NSSize(width: 1180, height: 760), showing: texts, line: line)
		// The system draws the rows of a sidebar below a toolbar in a way that is missing in the image.
		try await draw(SidebarView(model: model), name: "\(name)-sidebar", size: NSSize(width: 220, height: 400))
	}

	/// Text on paper is light in both appearances.
	private func draw(_ view: some View, name: String, size: NSSize, isPaper: Bool = false, showing texts: [String] = [], line: UInt = #line) async throws {
		for appearance in [NSAppearance.Name.aqua, .darkAqua] {
			let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
				styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)

			window.isReleasedWhenClosed = false
			// The animations of windows that are not on a screen never end, and each of them holds a thread.
			window.animationBehavior = .none
			window.appearance = NSAppearance(named: appearance)

			let hostingView = NSHostingView(rootView: view)

			hostingView.sceneBridgingOptions = .all
			window.contentView = hostingView
			window.alphaValue = 0
			window.ignoresMouseEvents = true
			window.orderBack(nil)
			defer { window.close() }

			try await Task.sleep(for: .milliseconds(500))

			let view = try XCTUnwrap(window.contentView?.superview)
			let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))

			view.cacheDisplay(in: view.bounds, to: image)

			let background = try XCTUnwrap(image.colorAt(x: image.pixelsWide - 20, y: image.pixelsHigh - 20)?.usingColorSpace(.sRGB))

			XCTAssertEqual(background.brightnessComponent > 0.5, isPaper || appearance == .aqua, "\(name) \(appearance.rawValue)")

			let shownText = texts.isEmpty ? "" : try image.readText()

			for text in texts {
				XCTAssertTrue(shownText.contains(text), "\(name): no \(text) in \(shownText)", line: line)
			}

			if let folder = ProcessInfo.processInfo.environment["WIRED_MAC_IMAGES"] {
				let file = URL(filePath: folder).appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png")

				try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
			}
		}
	}

	func testStart() async throws {
		try await draw(makeModel(bookmarks: []), name: "start-empty", showing: "Connect")
		try await draw(makeModel(bookmarks: ["Harbor", "Owls", "Attic"]), name: "start", showing: "Harbor", "Owls", "Attic")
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
			"320 Mira|2026-12-24T10:58:00+01:00|The archive has moved to a larger disk. If you miss something, please send me a message.",
			"320 Tomás|2026-12-23T10:58:00+01:00|Listening session on Friday at 20:00 in the public chat.\nBring one track each, see https://www.example.com/tracks",
			"320 Noor|2026-12-21T11:58:00+01:00|Photos from the lighthouse walk are in Pictures. Thanks to everyone who came!",
			"321 Done",
			"309 7|The server restarts at midnight.",
			"305 10|Can I bring a friend on Friday?",
			"305 8|The photos from the lighthouse walk are in Pictures now.",
			"305 8|I left out the blurry ones. The best one is Lighthouse.jpg, maybe for the cover? See https://www.example.com/cover",
		] {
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
		try server.send("308 10|1|0|0|Tomás|tomas|127.0.0.1|localhost|Wired Client/1.4 (macOS; 27.0; arm64) (Darwin 27)|TLS_AES_256_GCM_SHA384|256|2026-12-24T13:31:00+01:00|2026-12-24T14:31:00+01:00|/Audio/Mixtape 14.m4a\u{1E}2700000\u{1E}39100000\u{1E}391200|||")
		try await wait { session.inspectedInfo != nil }
		try await draw(model, name: "user-info", showing: "Mixtape 14.m4a", "Wired Client 1.4 on macOS 27.0 (arm64)", "256 bits")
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
			try await draw(SheetView(model: model, sheet: sheet).background(.background), name: name, size: NSSize(width: 500, height: 440))
		}

		model.show(.chat, of: session)
		try server.closeConnection()
		try await wait { !session.isConnected }
		try await draw(model, name: "lost", showing: "Lost connection to Harbor Lights")
		model.close(session)
	}

	private func banner() throws -> Data {
		let image = NSImage(size: NSSize(width: 200, height: 32), flipped: false) { bounds in
			NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: bounds, angle: 0)

			return true
		}

		return try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]))
	}

	/// Connects the administrator to a server with these files, whose sizes are only claimed. Folders end with a slash.
	private func connect(_ model: AppModel, files: [(path: String, size: Int64)]) async throws -> (session: Session, server: TestServer, remote: URL) {
		let server = try await startServer(.proxied)
		let path = await server.nextLine()
		let remote = URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory)

		for name in ["readme.txt", "folder"] {
			try FileManager.default.removeItem(at: remote.appending(path: name))
		}

		for (path, size) in files {
			let url = remote.appending(path: path)

			if path.hasSuffix("/") {
				try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			} else {
				XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
				truncate(url.path, size)
			}
		}

		model.settings.downloadFolder = try makeFolder("Downloads")
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.privileges.deleteFiles == true }

		return (model.sessions[0], server, remote)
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
		try await draw(model, name: "files", showing: "Empty Shelf", "Uploads folder", "Welcome.txt", "135", "Pictures", "Lighthouse walk", "1 item")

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
		try await draw(SheetView(model: model, sheet: .newFolder(session)).background(.background), name: "new-folder", size: NSSize(width: 420, height: 240),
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
		accounts.go(to: .select([AccountID(kind: .group, name: "members")]))
		try await wait { accounts.editor?.id.kind == .group }
		try await draw(model, name: "accounts-group", showing: "members")
		accounts.go(to: .create)
		try await draw(model, name: "accounts-new", showing: "Create", "Type")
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
			(.connections, "connections", "Ask before disconnecting"), (.chat, "chat", "Highlighted words"),
			(.notifications, "notifications", "Highlighted Chat Received"), (.files, "files", "Download folder"),
			(.trackers, "trackers", "tracker.example.com"),
		] {
			try await draw(SettingsView(model: model, page: page), name: "settings-\(name)", size: NSSize(width: 700, height: 548), showing: [text])
		}
	}

	/// An address counts when it is complete, as each part of it could be another host.
	func testAddressField() async throws {
		var saved: [ServerAddress] = []
		let first = ServerAddress(host: "one.example.com")
		let field = AddressField(address: Binding(get: { saved.last ?? first }, set: { saved.append($0) }), service: .server)
		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		window.animationBehavior = .none
		window.contentView = NSHostingView(rootView: field)
		window.alphaValue = 0
		window.orderBack(nil)
		defer { window.close() }

		func findField(in view: NSView?) -> NSTextField? {
			view.flatMap { view in view as? NSTextField ?? view.subviews.lazy.compactMap { findField(in: $0) }.first }
		}

		try await wait { findField(in: window.contentView) != nil }
		window.makeFirstResponder(findField(in: window.contentView))
		try await wait { window.firstResponder is NSTextView }

		let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

		func type(_ text: String) async throws {
			editor.selectAll(nil)
			editor.insertText("", replacementRange: editor.selectedRange())

			for character in text {
				editor.insertText(String(character), replacementRange: editor.selectedRange())
				try await Task.sleep(for: .milliseconds(10))
			}
		}

		try await type("two.example.com:3000")
		XCTAssertEqual(saved, [])
		editor.doCommand(by: #selector(NSResponder.insertNewline))
		try await wait { saved == [ServerAddress(host: "two.example.com", port: 3000)] }

		// Something that is no address is not saved, and what is there when the page goes away is.
		try await type("a b:x")
		window.contentView = NSView()
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(saved.count, 1)
	}

	/// One own color must be readable in both appearances, as the other one doesn't follow the system then.
	func testSingleOwnColor() throws {
		let white = ChatAppearance.Color(red: 1, green: 1, blue: 1), black = ChatAppearance.Color(red: 0, green: 0, blue: 0)
		let yellow = ChatAppearance.Color(red: 1, green: 1, blue: 0), blue = ChatAppearance.Color(red: 0, green: 0, blue: 0.6)

		for (color, opposite) in [(white, black), (black, white), (yellow, black), (blue, white)] {
			XCTAssertEqual(TranscriptStyle(ChatLook(appearance: ChatAppearance(textColor: color))).backgroundColor, NSColor(opposite))
			XCTAssertEqual(TranscriptStyle(ChatLook(appearance: ChatAppearance(backgroundColor: color))).color, NSColor(opposite))
		}

		XCTAssertEqual(TranscriptStyle(ChatLook()).backgroundColor, .textBackgroundColor)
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
			showing: ["Import from Wired Client", "3 bookmarks", "2 trackers", "2 trusted certificates", "Don't Import"])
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
		try await draw(model, name: "tracker", showing: "Lighthouse Tracker", "3 servers", "Mixtapes until late", "149,7", "Regional/Europe", "Guests")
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
			("House Rules.txt", 2200), ("Mixtape 14.m4a", 20_000_000_000), ("Mixtape 15.m4a", 36_700_000), ("Short story.txt", 4_000_000),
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
		transfers.download(try file("/Mixtape 14.m4a"))
		transfers.download(try file("/Mixtape 15.m4a"))

		let running = transfers.transfers[3]

		try await wait { running.transferred > 10_000_000 }
		transfers.pause(running)
		transfers.start(running)
		try await wait { running.state == .running && running.speed > 0 && transfers.transfers[4].state == .finished }
		XCTAssertTrue(running.statusDescription.hasSuffix(" left"), running.statusDescription)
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

	/// A folder with thousands of files must not hold up the window.
	func testLargeFolder() async throws {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let model = AppModel(settings: settings, certificates: certificates, passwords: TestPasswords())
		let (session, _, _) = try await connect(model, files: (0..<10_000).map { ("File \($0).txt", 0) })

		model.show(.files, of: session)

		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 700), styleMask: .titled, backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		window.animationBehavior = .none
		window.contentView = NSHostingView(rootView: MainView(model: model))
		defer { window.close() }
		session.files.loadIfNeeded()

		func findTable(in view: NSView?) -> FileTableView? {
			view.flatMap { view in view as? FileTableView ?? view.subviews.lazy.compactMap { findTable(in: $0) }.first }
		}

		try await wait { findTable(in: window.contentView)?.numberOfRows == 10_002 }

		let table = try XCTUnwrap(findTable(in: window.contentView))
		let start = ContinuousClock.now

		for row in 0..<20 {
			table.selectRowIndexes([row], byExtendingSelection: false)
			window.contentView?.layoutSubtreeIfNeeded()
			try await Task.sleep(for: .milliseconds(1))
		}

		let duration = ContinuousClock.now - start

		print("print: 20 selections in 10000 files:", duration)
		XCTAssertLessThan(duration, .seconds(4))
		XCTAssertEqual(session.files.selection.count, 1)

		// The keys that a table doesn't know by itself.
		func press(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
			table.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
				windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
				keyCode: keyCode)))
		}

		try press("\u{1B}", 53)
		XCTAssertEqual(session.files.selection, [])
		table.selectRowIndexes([0], byExtendingSelection: false)

		// The list doesn't take the keys away from a field.
		window.makeFirstResponder(table)
		try await wait { session.files.details.info != nil }
		window.makeFirstResponder(nil)
		session.files.details.reload()
		session.files.reload()
		try await wait { !session.files.listing.isLoading }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertFalse(window.firstResponder is FileTableView)

		window.makeFirstResponder(table)
		try press("\u{F701}", 125, .command)
		XCTAssertEqual(session.files.folder, "/Drop Box")
		try await wait { (window.firstResponder as? FileTableView)?.numberOfRows == 1 }
		model.close(session)
	}

	func testChatKeys() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 }

		let session = model.sessions[0]
		let chat = session.publicChat
		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 500), styleMask: .titled,
			backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		window.animationBehavior = .none
		window.contentView = NSHostingView(rootView: MainView(model: model))
		defer { window.close() }
		chat.clear()

		// The field has the focus from the beginning.
		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		func type(_ text: String, _ action: Selector? = nil, result: String, line: UInt = #line) async throws {
			field.insertText(text, replacementRange: field.selectedRange())

			if let action {
				field.doCommand(by: action)
			}

			try await wait(line: line) { field.string == result && chat.draft == result }
		}

		try await type("al", #selector(NSResponder.insertTab), result: "Alex: ")
		try await type("hi", #selector(NSResponder.insertNewline), result: "")
		try await type("waves", #selector(NSResponder.insertNewlineIgnoringFieldEditor), result: "")
		try await type("half", #selector(NSResponder.moveUp), result: "/me waves")
		try await type("", #selector(NSResponder.moveUp), result: "Alex: hi")
		try await type("", #selector(NSResponder.moveDown), result: "/me waves")
		try await type("", #selector(NSResponder.moveDown), result: "half")
		try await type("", #selector(NSResponder.cancelOperation), result: "")
		try await type(String(repeating: "x", count: 5000), result: String(repeating: "x", count: 4096))
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// Up and down first move through the lines.
		chat.draft = "one\ntwo"
		try await wait { field.string == chat.draft }
		try await type("", #selector(NSResponder.moveUp), result: "one\ntwo")
		try await type("", #selector(NSResponder.moveUp), result: "/me waves")
		try await type("", #selector(NSResponder.moveDown), result: "one\ntwo")
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// A text that is too long is cut where it is pasted.
		chat.draft = String(repeating: "x", count: 4090) + "end"
		try await wait { field.string == chat.draft }
		field.setSelectedRange(NSRange(location: 2, length: 1))
		try await type("abcdefgh", result: "xxabcd" + String(repeating: "x", count: 4087) + "end")
		XCTAssertEqual(field.selectedRange(), NSRange(location: 6, length: 0))
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// Only what was typed after the last change by the program can be undone.
		let undoManager = try XCTUnwrap(field.undoManager)

		XCTAssertFalse(undoManager.canUndo)
		try await type("ab", result: "ab")
		undoManager.undo()
		try await type("", result: "")

		// An input method is not disturbed by what others do.
		field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
		chat.note("Something happens")
		session.publicChat.people[0].change(nil as Icon?)
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertTrue(field.hasMarkedText())
		XCTAssertEqual(field.string, "にほ")
		field.unmarkText()
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		try await wait { chat.transcript.entries.count == 3 }
		XCTAssertEqual(chat.transcript.entries.map(\.plainText), ["Alex: Alex: hi", "Alex waves", "Something happens"])
		model.close(session)
	}

	/// Another page and back does not lose the place in the chat.
	func testTranscriptIsKept() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 }

		let session = model.sessions[0]
		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 500), styleMask: .titled,
			backing: .buffered, defer: false)

		window.isReleasedWhenClosed = false
		window.animationBehavior = .none
		window.contentView = NSHostingView(rootView: MainView(model: model))
		defer { window.close() }
		(0..<500).forEach { session.publicChat.note("Line \($0)") }

		let textView = session.publicChat.transcriptController.textView
		let selection = NSRange(location: 1000, length: 5)

		try await wait { textView.string.contains("Line 499") && textView.window != nil && textView.visibleRect.height > 100 }
		textView.setSelectedRange(selection)
		textView.scrollRangeToVisible(selection)

		let position = textView.visibleRect.minY

		model.show(.news, of: session)
		try await wait { textView.window == nil }
		session.publicChat.note("Line 500")
		model.show(.chat, of: session)
		try await wait { textView.window != nil && textView.string.contains("Line 500") }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(textView.selectedRange(), selection)
		XCTAssertEqual(textView.visibleRect.minY, position, accuracy: 20)
		XCTAssertGreaterThan(textView.visibleRect.height, 100)
		model.close(session)
	}

	/// A long chat must not hold up the window.
	func testLongTranscript() async throws {
		let controller = TranscriptController()
		var transcript = Transcript()

		func append(_ count: Int) {
			for number in 0..<count {
				transcript.append(.said("Message \(number) with some words, see http://www.example.com/\(number) for more", by: "Mira"))
			}
		}

		func makeView() -> some View {
			TranscriptView(transcript: transcript, look: ChatLook(), controller: controller)
		}

		let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 500), styleMask: .titled,
			backing: .buffered, defer: false)
		let hostingView = NSHostingView(rootView: makeView())

		window.isReleasedWhenClosed = false
		window.animationBehavior = .none
		window.contentView = hostingView
		defer { window.close() }
		hostingView.layoutSubtreeIfNeeded()

		func measure(_ change: () -> Void) async throws -> Duration {
			let start = ContinuousClock.now

			change()
			hostingView.rootView = makeView()
			hostingView.layoutSubtreeIfNeeded()
			hostingView.display()

			return ContinuousClock.now - start
		}

		let first = try await measure { append(9000) }
		let textView = controller.textView
		var next = Duration.zero

		for _ in 0..<20 {
			next += try await measure { append(1) }
		}

		let resizing = try await measure { window.setContentSize(NSSize(width: 600, height: 500)) }

		print("9000 messages:", first, "one more:", next / 20, "other width:", resizing)
		// Only what is new is formatted, however fast this computer is at the moment.
		XCTAssertLessThan(next / 20, first / 5)
		XCTAssertEqual(textView.visibleRect.maxY, textView.bounds.maxY, accuracy: 10)

		// Who reads older text stays there.
		func firstVisibleCharacter() -> Int {
			let layoutManager = textView.layoutManager!
			let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: textView.visibleRect, in: textView.textContainer!)

			return layoutManager.characterIndexForGlyph(at: glyphs.location)
		}

		textView.scrollRangeToVisible(NSRange(location: 5000, length: 0))
		hostingView.display()

		let position = firstVisibleCharacter()

		_ = try await measure { append(1) }
		XCTAssertGreaterThan(position, 3000)
		XCTAssertLessThan(position, 5000)
		XCTAssertEqual(firstVisibleCharacter(), position)

		// Also when the oldest text is dropped.
		func firstVisibleText() -> String {
			(textView.string as NSString).substring(with: NSRange(location: firstVisibleCharacter(), length: 60))
		}

		textView.scrollRangeToVisible((textView.string as NSString).range(of: "Message 8000 "))
		hostingView.display()

		let text = firstVisibleText()

		_ = try await measure { append(3000) }
		XCTAssertLessThan(transcript.entries.first?.id ?? 0, 8000)
		XCTAssertGreaterThan(transcript.entries.first?.id ?? 0, 0)
		XCTAssertEqual(firstVisibleText(), text)

		// The pictures are not part of the text.
		XCTAssertFalse(textView.string.unicodeScalars.contains("\u{FFFC}"))

		_ = try await measure { transcript.clear() }
		XCTAssertEqual(textView.string, "")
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
