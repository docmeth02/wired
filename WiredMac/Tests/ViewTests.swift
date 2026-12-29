import SwiftUI
import XCTest

@testable import WiredMacKit

/// What views do with keys and long lists.
final class ViewTests: ViewTestCase {
	/// An address counts when it is complete, as each part of it could be another host.
	func testAddressField() async throws {
		var saved: [ServerAddress] = []
		let first = ServerAddress(host: "one.example.com")
		let field = AddressField(address: Binding(get: { saved.last ?? first }, set: { saved.append($0) }), service: .server, edits: UnfinishedEdits())
		let window = openWindow(NSHostingView(rootView: field), width: 300, height: 100)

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

	/// Pictures and letters have the same round corners.
	func testAvatarCorners() throws {
		let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
			space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

		context.setFillColor(.black)
		context.fill([CGRect(x: 0, y: 0, width: 64, height: 64)])

		let picture = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
		let icon = try XCTUnwrap(Icon(try XCTUnwrap(picture.representation(using: .png, properties: [:]))))

		for icon in [icon, nil] {
			let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
				hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))

			NSGraphicsContext.saveGraphicsState()
			NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
			Avatar.draw(nick: "Mira", icon: icon, in: NSRect(x: 0, y: 0, width: 64, height: 64))
			NSGraphicsContext.restoreGraphicsState()

			for (x, y, alpha) in [(1, 1, 0.0), (62, 62, 0), (7, 7, 1), (32, 1, 1), (1, 32, 1)] {
				XCTAssertEqual(try XCTUnwrap(image.colorAt(x: x, y: y)).alphaComponent, alpha, accuracy: 0.01, "\(x), \(y)")
			}
		}
	}

	/// What is typed in the settings when the application ends.
	func testUnfinishedEdits() async throws {
		let passwords = TestPasswords()
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let model = AppModel(settings: settings, certificates: certificates, passwords: passwords, serviceBrowser: FakeBrowser())
		let bookmark = Bookmark(name: "Harbor", address: ServerAddress(host: "one.example.com"), login: "alex")

		settings.bookmarks = [bookmark]
		model.settingsPage = .bookmarks

		let window = openWindow(NSHostingView(rootView: SettingsView(model: model)), width: SettingsView.size.width, height: SettingsView.size.height)

		func fields(in view: NSView?) -> [NSTextField] {
			view.map { view in (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) } ?? []
		}

		func type(_ text: String, in field: NSTextField?) async throws {
			window.makeFirstResponder(try XCTUnwrap(field))
			try await wait { window.firstResponder is NSTextView }
			(window.firstResponder as? NSTextView)?.selectAll(nil)
			(window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
			try await Task.sleep(for: .milliseconds(100))
		}

		try await wait { fields(in: window.contentView).contains { $0 is NSSecureTextField } }
		try await type("secret", in: fields(in: window.contentView).first { $0 is NSSecureTextField })
		XCTAssertFalse(model.isSavingPasswords)
		model.unfinishedEdits.save()
		XCTAssertTrue(model.isSavingPasswords)

		let error = await model.finishSavingPasswords(within: .seconds(20)).value

		XCTAssertNil(error)
		XCTAssertEqual(try passwords.password(for: bookmark), "secret")

		try await type("two.example.com", in: fields(in: window.contentView).first { $0.stringValue == "one.example.com" })
		XCTAssertEqual(settings.bookmarks[0].address.host, "one.example.com")
		model.unfinishedEdits.save()
		XCTAssertEqual(settings.bookmarks[0].address.host, "two.example.com")
		XCTAssertEqual(try passwords.password(for: settings.bookmarks[0]), "")
	}

	/// The rows of a server come and go, and the page stays.
	func testCollapsedServer() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, _, _) = try await connect(model, files: [])
		let window = openWindow(NSHostingView(rootView: SidebarView(model: model)), width: 220, height: 600)

		func rowCount(in view: NSView?) -> Int {
			view.map { view in (view as? NSTableView)?.numberOfRows ?? view.subviews.map(rowCount).reduce(0, +) } ?? 0
		}

		model.show(.files, of: session)
		try await wait { rowCount(in: window.contentView) > 10 }

		let count = rowCount(in: window.contentView)

		// A click on the name shows the next one, and nothing else.
		func table(in view: NSView?) -> NSTableView? {
			view.flatMap { view in view as? NSTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first }
		}

		func click(row: Int) throws {
			let table = try XCTUnwrap(table(in: window.contentView))
			let rect = table.convert(table.rect(ofRow: row), to: nil)
			let location = NSPoint(x: rect.minX + 80, y: rect.midY)
			let events = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
				try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
					windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
			}

			// On macOS 14, a window that is not active keeps a click from what SwiftUI draws in it, also outside of lists.
			guard #available(macOS 15, *) else {
				let view = try XCTUnwrap(window.contentView?.hitTest(location))

				view.mouseDown(with: events[0])
				view.mouseUp(with: events[1])

				return
			}

			for event in events.reversed() {
				NSApp.postEvent(event, atStart: true)
			}

			while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: nil, inMode: .default, dequeue: true) {
				window.sendEvent(event)
			}
		}

		XCTAssertEqual(session.name, "Test Server")
		try click(row: 1)
		try await wait { session.name == session.address.displayName }
		XCTAssertFalse(session.display.isCollapsed)
		XCTAssertEqual(model.page, .session(session.id, .files))

		session.display.isCollapsed = true
		try await wait { rowCount(in: window.contentView) == count - 7 }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(model.page, .session(session.id, .files))
		XCTAssertTrue(session.display.isCollapsed)
		model.show(.news, of: session)
		try await wait { rowCount(in: window.contentView) == count }
		XCTAssertEqual(model.page, .session(session.id, .news))
		model.close(session)
	}

	/// Nothing in the window keeps a server that the user has closed, with its chats and lists. The window stays open.
	func testClosedSessionsAreReleased() async throws {
		struct Closed {
			weak var session: Session?
			weak var chat: Chat?
			weak var transcript: TranscriptController?
		}

		let model = try makeModel(bookmarks: [])
		let (first, server, _) = try await connect(model, files: [("Shelf/", 0)])
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)
		let guest = try await logIn("Mira", to: server)
		var closed: [Closed] = []

		model.close(first)

		for number in 0..<4 {
			model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
			model.connect()
			try await wait { model.sessions.first?.privileges.deleteFiles == true && model.sessions.first?.publicChat.people.count == 2 }

			let session = model.sessions[0]

			closed.append(Closed(session: session, chat: session.publicChat, transcript: session.publicChat.transcriptController))
			guest.submit("Hello", in: guest.publicChat)
			guest.startPrivateChat(with: try XCTUnwrap(guest.publicChat.people.first { !guest.isOwn($0) }))
			try await wait { session.publicChat.transcript.entries.contains { $0.plainText == "Mira: Hello" } && session.invitations.count == 1 }
			session.accept(session.invitations[0])
			try await wait { !session.privateChats.isEmpty }
			session.showConversation(with: try XCTUnwrap(session.publicChat.people.first { $0.nick == "Mira" }))

			// The last one is closed with another page than the first one.
			for page in [SessionPage.chat, .messages, .news, .files, .search, .transfers, .accounts].prefix(7 - number) {
				model.show(page, of: session)
				try await Task.sleep(for: .milliseconds(50))
			}

			session.display.isCollapsed = number == 1
			try await Task.sleep(for: .milliseconds(100))
			model.close(session)
			try await wait { model.sessions.isEmpty }
		}

		try await wait { closed.allSatisfy { $0.session == nil && $0.chat == nil && $0.transcript == nil } }
		XCTAssertNotNil(window.contentView)
	}

	/// Only the page that is shown is marked in the sidebar, also after its row was added or moved.
	func testMarkedPage() async throws {
		let model = try makeModel(bookmarks: [])
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1180, height: 760)

		func tables(in view: NSView) -> [NSTableView] {
			(view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
		}

		func check(_ step: String, line: UInt = #line) async throws {
			// A row that is left behind stays, but may still have to appear.
			try await Task.sleep(for: .milliseconds(300))

			let table = try XCTUnwrap(tables(in: try XCTUnwrap(window.contentView)).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
			let marked = table.subviews.compactMap { $0 as? NSTableRowView }.filter(\.isSelected).map { table.row(for: $0) }

			XCTAssertEqual(marked, [table.selectedRow], step, line: line)
			XCTAssertGreaterThanOrEqual(table.selectedRow, 0, step, line: line)
		}

		let (first, server, _) = try await connect(model, files: [])
		try await check("connected")
		let (second, _, _) = try await connect(model, files: [])
		try await check("connected to another server")
		model.show(.news, of: first)
		try await check("the first server again")

		first.startPrivateChat(with: try XCTUnwrap(first.publicChat.people.first))
		try await wait { !first.privateChats.isEmpty }
		model.show(.privateChat(first.privateChats[0].id), of: first)
		try await check("a private chat")

		second.display.isCollapsed = true
		model.show(.accounts, of: second)
		try await check("a server that was collapsed")

		model.show(.files, of: first)
		try await server.order("drop")
		try await wait { !first.isConnected }
		try await check("connection lost")
		first.reconnect()
		try await wait { first.isConnected }
		try await check("connected again")

		model.show(.localServers)
		try await check("not a page of a server")
		model.close(first)
		model.close(second)
	}

	/// The Return key takes a new name, and Escape doesn't.
	func testNameField() async throws {
		var results: [String?] = []

		for (text, key) in [("Home", "\r"), ("Home", "\u{1B}"), ("Harbor", "\r"), (" ", "\r")] {
			let count = results.count
			let window = openWindow(NSHostingView(rootView: List {
				DisclosureGroup(isExpanded: .constant(true)) {} label: {
					NameField(text: "Harbor") { results.append($0) }
						.selectionDisabled()
				}
			}.listStyle(.sidebar)), width: 220, height: 200)

			try await wait { window.firstResponder is NSTextView }
			// Nobody types in the moment in which the field gets the focus, which macOS 14 needs to notice first.
			try await Task.sleep(for: .milliseconds(100))

			let editor = try XCTUnwrap(window.firstResponder as? NSTextView)

			editor.selectAll(nil)
			editor.insertText(text, replacementRange: editor.selectedRange())

			let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
				context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 53))

			NSApp.postEvent(event, atStart: true)
			window.sendEvent(try XCTUnwrap(NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)))
			try await wait { results.count == count + 1 }
			window.close()
		}

		XCTAssertEqual(results, ["Home", nil, nil, ""])
	}

	/// The next bookmark is selected after one was removed.
	func testRemovedBookmarkInSettings() async throws {
		let model = try makeModel(bookmarks: ["Harbor", "Owls", "Attic"])
		let bookmarks = model.settings.bookmarks

		model.settingsPage = .bookmarks

		_ = openWindow(NSHostingView(rootView: SettingsView(model: model)), width: SettingsView.size.width, height: SettingsView.size.height)

		try await wait { model.settingsBookmark == bookmarks[0].id }
		model.settingsBookmark = bookmarks[1].id
		try await Task.sleep(for: .milliseconds(100))
		model.removal(of: bookmarks[1]).perform()
		try await wait { model.settingsBookmark == bookmarks[2].id }
		model.removal(of: bookmarks[2]).perform()
		try await wait { model.settingsBookmark == bookmarks[0].id }
	}

	/// The folder is created where the user has asked for it.
	func testNewFolder() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, _, remote) = try await connect(model, files: [("first/", 0), ("second/", 0)])

		session.files.open("/first")

		let window = openWindow(NSHostingView(rootView: NewFolderView(session: session, folder: session.files.folder)), width: 420, height: 240)

		try await wait { window.firstResponder is NSTextView }
		session.files.open("/second")

		let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
			context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))

		// The button gets the Return key a moment later.
		try await wait { window.performKeyEquivalent(with: event) }
		try await wait { remote.appending(path: "first/Untitled").kind == .folder }
		XCTAssertNil(remote.appending(path: "second/Untitled").kind)
	}

	/// A page or sheet can be used at once with the keys.
	func testFocusAfterOpening() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, server, _) = try await connect(model, files: [])

		// Nobody can write to oneself.
		_ = try await logIn("Mira", to: server)
		try await wait { session.publicChat.people.count == 2 }

		let person = try XCTUnwrap(session.publicChat.people.first { $0.nick == "Mira" })
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)

		session.showConversation(with: person)
		session.accounts.load()

		func isField(_ responder: NSResponder?) -> Bool { (responder as? NSTextView)?.isEditable == true }
		func isList(_ responder: NSResponder?) -> Bool { responder is NSTableView }

		for (page, isRight) in [(SessionPage.files, isList), (.chat, isField), (.accounts, isList), (.search, isField), (.transfers, isList),
			(.chat, isField), (.messages, isField)] {
			window.makeFirstResponder(nil)
			model.show(page, of: session)
			try await wait { isRight(window.firstResponder) }
		}

		// The list that had the keys may be gone.
		for style in [FilesStyle.columns, .list] {
			model.settings.filesStyle = style
			session.files.focusedColumn = "/gone"
			model.show(.files, of: session)
			try await wait { window.firstResponder is FileTableView }
			XCTAssertEqual(session.files.focusedColumn, "/")
			window.makeFirstResponder(nil)
			model.show(.chat, of: session)
			try await wait { isField(window.firstResponder) }
		}

		session.messages.selection = nil
		model.show(.messages, of: session)
		try await wait { isList(window.firstResponder) }

		// The arrow keys stay in the list of conversations, and the Return key opens something to write in it.
		func press(_ characters: String, _ keyCode: UInt16) throws {
			let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
				windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
				keyCode: keyCode))

			NSApp.postEvent(event, atStart: true)
			window.sendEvent(try XCTUnwrap(NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)))
		}

		/// The list on the page, not the sidebar.
		func table(in view: NSView?) -> NSTableView? {
			view.flatMap { view in
				(view as? NSTableView).flatMap { $0.effectiveStyle == .inset ? $0 : nil } ?? view.subviews.lazy.compactMap { table(in: $0) }.first
			}
		}

		try press("\u{F701}", 125)
		try await wait { session.messages.selectedConversation != nil && isList(window.firstResponder) }
		XCTAssertTrue(NSApp.isMovingThroughList)
		window.makeFirstResponder(nil)
		model.show(.chat, of: session)
		try await wait { isField(window.firstResponder) }
		session.publicChat.selection = person.id
		try await wait { table(in: window.contentView)?.selectedRowIndexes.count == 1 }
		window.makeFirstResponder(table(in: window.contentView))
		XCTAssertTrue(isList(window.firstResponder))
		try press("\r", 36)
		XCTAssertFalse(NSApp.isMovingThroughList)
		try await wait { model.shownSession?.page == .messages && isField(window.firstResponder) }

		for sheet in [AppModel.Sheet.topic(session, session.publicChat), .newsPost(session), .broadcast(session), .newFolder(session, folder: "/"),
			.kick(person, session), .newTracker(address: "")] {
			let sheetWindow = openWindow(NSHostingView(rootView: SheetView(model: model, sheet: sheet)), width: 480, height: 400)

			try await wait { isField(sheetWindow.firstResponder) }
			sheetWindow.close()
		}

		model.close(session)
	}

	/// The same with what only a server has where users can create accounts.
	func testFocusOnJoiningServer() async throws {
		let server = try await startJoiningServer()
		let model = try makeModel(bookmarks: [])
		let guest = try await logIn("Zoe", to: server)

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.codes.canList == true && guest.canPage }

		let session = model.sessions[0]
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)

		for page in [SessionPage.codes, .pages] {
			window.makeFirstResponder(nil)
			model.show(page, of: session)
			try await wait { window.firstResponder is NSTableView }
		}

		for sheet in [AppModel.Sheet.newCodes(session), .password(session), .page(guest), .registration(Registration(guest: guest))] {
			let sheetWindow = openWindow(NSHostingView(rootView: SheetView(model: model, sheet: sheet)), width: 540, height: 480)

			try await wait { (sheetWindow.firstResponder as? NSTextView)?.isEditable == true }
			sheetWindow.close()
		}

		model.close(session)
	}

	/// The same page of another server shows what that one has, and what the user does there belongs to it.
	func testSamePageOfOtherServer() async throws {
		let model = try makeModel(bookmarks: [])
		let (first, _, _) = try await connect(model, files: [("Apple.txt", 1), ("Apples/", 0)])
		let (second, _, _) = try await connect(model, files: [("Banana.txt", 1), ("Bananas/", 0)])
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)

		func tables(in view: NSView?) -> [FileTableView] {
			view.map { view in (view as? FileTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) } } ?? []
		}

		/// The names in the first column of the first list.
		func names() -> [String] {
			guard let table = tables(in: window.contentView).first else { return [] }

			return (0..<table.numberOfRows).compactMap { row in
				(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
			}
		}

		/// Shows the page of each server twice, the first time perhaps without its files, and selects a file.
		func check(_ page: SessionPage, _ selection: (Session) -> Set<String>, line: UInt = #line) async throws {
			for (session, other, name) in [(first, second, "Apple"), (second, first, "Banana"), (first, second, "Apple"), (second, first, "Banana")] {
				let otherSelection = selection(other)

				model.show(page, of: session)
				try await wait(line: line) { names().contains("\(name).txt") }
				XCTAssertFalse(names().contains(name == "Apple" ? "Banana.txt" : "Apple.txt"), line: line)

				let table = try XCTUnwrap(tables(in: window.contentView).first)
				let row = try XCTUnwrap(names().firstIndex(of: "\(name).txt"))

				table.deselectAll(nil)
				table.selectRowIndexes([row], byExtendingSelection: false)
				XCTAssertEqual(selection(session), ["/\(name).txt"], line: line)
				XCTAssertEqual(selection(other), otherSelection, line: line)
			}
		}

		try await check(.files) { $0.files.selection }
		XCTAssertNotEqual(first.files.listing.version, second.files.listing.version)
		model.settings.filesStyle = .columns
		try await check(.files) { $0.files.selection }

		for (session, text) in [(first, "Apple"), (second, "Banana")] {
			session.search.text = text
			session.search.start()
			try await wait { session.search.results.count == 2 }
		}

		try await check(.search) { $0.search.selection }

		for session in [first, second] {
			model.show(.accounts, of: session)
			try await wait { !session.accounts.list.isEmpty }
		}

		model.close(first)
		model.close(second)
	}

	/// The Return key must not accept a certificate or delete something, and Escape always leaves the question.
	func testKeysOfQuestions() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, _, _) = try await connect(model, files: [])
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)
		var isAccepted = false

		func buttons(in view: NSView?) -> [NSButton] {
			view.map { view in (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) } } ?? []
		}

		/// The titles of the buttons with the keys Return and Escape.
		func keys() async throws -> [String] {
			try await wait { !buttons(in: window.attachedSheet?.contentView).isEmpty }

			let buttons = buttons(in: window.attachedSheet?.contentView)
			// It gets the Return key a moment later.
			let defaultButton = buttons.first { $0.cell === window.attachedSheet?.defaultButtonCell }

			return [defaultButton?.title ?? "", buttons.first { $0.keyEquivalent == "\u{1B}" }?.title ?? ""]
		}

		model.question = .clearNews(session)
		var titles = try await keys()

		XCTAssertEqual(titles, ["", String(localized: "Cancel")])
		model.question = nil
		try await wait { window.attachedSheet == nil }

		// It must not lose changes of an account either.
		model.question = .disconnect(session)
		titles = try await keys()
		XCTAssertEqual(titles, [String(localized: "Disconnect"), String(localized: "Cancel")])
		model.question = nil
		try await wait { window.attachedSheet == nil }
		session.accounts.go(to: .create)
		session.accounts.editor?.id.name = "new"
		XCTAssertTrue(session.accounts.hasChanges)
		model.question = .disconnect(session)
		titles = try await keys()
		XCTAssertEqual(titles, ["", String(localized: "Cancel")])
		model.question = nil
		try await wait { window.attachedSheet == nil }
		XCTAssertEqual(AppDelegate.quitAlert(losesChanges: false).buttons.map(\.keyEquivalent), ["\r", "\u{1B}"])
		XCTAssertEqual(AppDelegate.quitAlert(losesChanges: true).buttons.map(\.keyEquivalent), ["", "\u{1B}"])

		let hint = OtherCopy(url: URL(filePath: "/Applications/Wired Client.app")).alert(reason: AppDelegate.reasonAgainstCopy)

		XCTAssertTrue(hint.messageText.contains("Wired Client"))
		XCTAssertEqual(hint.buttons.map(\.title), [String(localized: "OK"), String(localized: "Show in Finder")])

		let change = CertificateChange(address: ServerAddress(host: "example.com"), knownFingerprint: "1", newFingerprint: "2")

		model.alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) { isAccepted = true }))
		titles = try await keys()
		XCTAssertEqual(titles, ["", String(localized: "Disconnect")])
		XCTAssertFalse(isAccepted)
		model.close(session)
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

	/// On macOS 14, the rows can stay as narrow as they were before the list had a size.
	func testSidebarWidth() async throws {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let model = AppModel(settings: settings, certificates: certificates, passwords: TestPasswords())

		func outlineView(in view: NSView?) -> NSOutlineView? {
			view.flatMap { view in view as? NSOutlineView ?? view.subviews.lazy.compactMap { outlineView(in: $0) }.first }
		}

		func check(_ window: NSWindow) async throws {
			try await wait {
				guard let list = outlineView(in: window.contentView), let row = list.rowView(atRow: list.numberOfRows - 1, makeIfNecessary: false),
					let cell = row.view(atColumn: 0) as? NSView else { return false }

				return list.bounds.width > 150 && cell.frame.width > list.bounds.width - 60
			}
		}

		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1180, height: 760)

		try await check(window)
		_ = try await connect(model, files: [])
		try await check(window)
	}

	/// A folder with thousands of files must not hold up the window.
	func testLargeFolder() async throws {
		let settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID)))
		let model = AppModel(settings: settings, certificates: certificates, passwords: TestPasswords())
		let (session, _, _) = try await connect(model, files: (0..<10_000).map { ("File \($0).txt", 0) })

		model.show(.files, of: session)

		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)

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

		print("20 selections in 10000 files:", duration)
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

	/// The button loads the list and all columns again, without moving what the user looks at, and has room in a narrow window.
	func testReloadingFiles() async throws {
		showAllToAccessibility()

		let model = try makeModel(bookmarks: [])
		let names = (100..<200).map { "File \($0).txt" }
		let (session, server, remote) = try await connect(model, files: [("Shelf/", 0)] + names.map { ("Shelf/\($0)", 1) })
		let files = session.files, hostingView = NSHostingView(rootView: MainView(model: model))

		hostingView.sceneBridgingOptions = .all

		let window = openWindow(hostingView, width: 860, height: 480, styleMask: [.titled, .resizable, .fullSizeContentView])

		func elements(_ element: NSObject) -> [NSObject] { [element] + element.accessibilityElements.flatMap(elements) }
		func button() -> NSObject? {
			elements(window).first { $0.accessibilityText("accessibilityRole", .role) == NSAccessibility.Role.button.rawValue && $0.accessibilityName == "Reload" }
		}
		func table() -> FileTableView? {
			func tables(_ view: NSView) -> [FileTableView] { (view as? FileTableView).map { [$0] } ?? view.subviews.flatMap(tables) }

			return tables(hostingView).first { $0.numberOfRows >= names.count }
		}

		model.show(.files, of: session)
		files.open("/Shelf")

		var last: FileTableView?

		for (number, style) in [FilesStyle.list, .columns].enumerated() {
			model.settings.filesStyle = style
			try await wait { table()?.numberOfRows == names.count + number && table() !== last && button() != nil }

			let toolbar = try XCTUnwrap(window.toolbar), list = try XCTUnwrap(table())

			XCTAssertEqual(toolbar.visibleItems?.count, toolbar.items.count, "\(style)")
			files.selection = ["/Shelf/File 150.txt"]
			try await wait { list.selectedRowIndexes.count == 1 }
			// The selected file is out of sight.
			list.scrollRowToVisible(99)
			try await Task.sleep(for: .milliseconds(100))

			let place = list.visibleRect.minY

			last = list
			XCTAssertGreaterThan(place, 0)
			XCTAssertTrue(FileManager.default.createFile(atPath: remote.appending(path: "Shelf/Before \(number).txt").path, contents: nil))
			_ = button()?.perform(NSSelectorFromString("accessibilityPerformPress"))
			try await wait { list.numberOfRows == names.count + number + 1 }
			try await Task.sleep(for: .milliseconds(100))
			XCTAssertEqual(files.selection, ["/Shelf/File 150.txt"])
			XCTAssertEqual(list.selectedRowIndexes, [50 + number + 1])
			XCTAssertEqual(list.visibleRect.minY, place, accuracy: 1)
		}

		// Without a connection, there is nothing to load.
		server.stop()
		try await wait { !session.isConnected }
		try await wait { button()?.value(forKey: "accessibilityEnabled") as? Bool == false }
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
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		chat.clear()

		// The field has the focus from the beginning.
		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		func type(_ text: String, _ action: Selector? = nil, result: String, line: UInt = #line) async throws {
			field.insertText(text, replacementRange: field.selectedRange())

			if let action {
				field.doCommand(by: action)
			}

			try await wait(line: line) { field.string == result && chat.draft.string == result }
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
		try await wait { field.string == chat.draft.string }
		try await type("", #selector(NSResponder.moveUp), result: "one\ntwo")
		// What was removed with Escape can be brought back.
		try await type("", #selector(NSResponder.moveUp), result: String(repeating: "x", count: 4096))
		try await type("", #selector(NSResponder.moveDown), result: "one\ntwo")
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// An unknown command stays, so that it can be corrected.
		try await type("/whatever", #selector(NSResponder.insertNewline), result: "/whatever")
		XCTAssertNotNil(chat.refusal)
		try await type("s", result: "/whatevers")
		XCTAssertNil(chat.refusal)
		try await type("", #selector(NSResponder.cancelOperation), result: "")

		// A text that is too long is cut where it is pasted.
		chat.draft = FormattedText(String(repeating: "x", count: 4090) + "end")
		try await wait { field.string == chat.draft.string }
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
		try await wait { chat.transcript.entries.count == 2 }
		field.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
		try await wait { chat.transcript.entries.count == 2 }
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

		_ = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)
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

	/// New lines while the user reads older ones, or another page.
	func testUnreadLines() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 }

		let session = model.sessions[0]
		let chat = session.publicChat
		let mira = try await logIn("Mira", to: server)
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)
		let textView = chat.transcriptController.textView

		func say(_ text: String) async throws {
			mira.submit(FormattedText(text), in: mira.publicChat)
			try await wait { textView.string.contains(text) }
		}

		(0..<200).forEach { chat.note("Line \($0)") }
		try await wait { textView.string.contains("Line 199") && textView.window != nil && textView.visibleRect.height > 100 }
		window.layoutIfNeeded()
		model.isWindowActive = true

		// What the user sees at once is not marked.
		try await say("Seen")
		XCTAssertEqual(chat.newLineCount, 0)
		XCTAssertNil(chat.firstUnreadID)

		textView.scrollRangeToVisible(NSRange(location: 0, length: 1))
		XCTAssertFalse(chat.transcriptController.isAtEnd)
		try await say("First")
		try await say("Second")
		XCTAssertEqual(chat.newLineCount, 2)

		let first = try XCTUnwrap(chat.transcript.entries.first { $0.plainText.contains("First") }).id

		XCTAssertEqual(chat.firstUnreadID, first)

		// A window of another size doesn't lose the place.
		window.setContentSize(NSSize(width: 1100, height: 700))
		try await Task.sleep(for: .milliseconds(100))
		window.setContentSize(NSSize(width: 860, height: 480))
		try await Task.sleep(for: .milliseconds(100))
		XCTAssertEqual(chat.newLineCount, 2)
		XCTAssertLessThan(textView.visibleRect.minY, 100)
		chat.transcriptController.scrollToEnd()
		try await wait { chat.newLineCount == 0 && chat.transcriptController.isAtEnd }

		// The line stays until the user goes away, and comes back with what is new then.
		XCTAssertEqual(chat.firstUnreadID, first)
		model.show(.news, of: session)
		try await wait { chat.firstUnreadID == nil && textView.window == nil }
		mira.submit("Third", in: mira.publicChat)
		mira.submit("Fourth", in: mira.publicChat)
		try await wait { chat.unreadCount == 2 }
		model.show(.chat, of: session)
		try await wait { textView.string.contains("Fourth") && textView.window != nil }
		XCTAssertEqual(chat.firstUnreadID, chat.transcript.entries.first { $0.plainText.contains("Third") }?.id)
		XCTAssertEqual(chat.newLineCount, 0)

		// An answer means that it was read.
		session.submit("Yes", in: chat)
		XCTAssertNil(chat.firstUnreadID)
		model.close(session)
	}

	/// The part beside a page has the width that the user has given it, also after another page.
	func testPaneWidths() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, _, _) = try await connect(model, files: [("Notes.txt", 1)])
		let hostingView = NSHostingView(rootView: MainView(model: model))
		let window = openWindow(hostingView, width: 1100, height: 600)

		/// The width of the text beside the list of users.
		func chatWidth() -> CGFloat {
			session.publicChat.transcriptController.textView.enclosingScrollView?.frame.width ?? 0
		}

		try await wait { chatWidth() > 0 && session.publicChat.transcriptController.textView.window != nil }

		let width = chatWidth()

		model.settings.widths["people"] = 320
		try await wait { abs(width - chatWidth() - 40) < 1 }
		XCTAssertEqual(Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))).widths["people"], 320)
		model.show(.news, of: session)
		try await wait { session.publicChat.transcriptController.textView.window == nil }
		model.show(.chat, of: session)
		try await wait { session.publicChat.transcriptController.textView.window != nil && abs(width - chatWidth() - 40) < 1 }

		// The smallest window has room for all parts.
		model.settings.widths["people"] = SidePane.widths.upperBound
		window.setContentSize(NSSize(width: 860, height: 480))
		try await wait { chatWidth() == 260 }
		XCTAssertLessThanOrEqual(hostingView.fittingSize.width, 860)
		model.close(session)
	}

	/// A column keeps its width in another folder, and the size stays visible.
	func testFileColumns() async throws {
		let model = try makeModel(bookmarks: [])
		let (session, _, _) = try await connect(model, files: [("Notes.txt", 1), ("Shelf/", 0)])

		model.show(.files, of: session)

		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1300, height: 600)

		func table(in view: NSView?) -> FileTableView? {
			view.flatMap { view in view as? FileTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first }
		}

		func column(_ column: FileOrder.Column) -> NSTableColumn? {
			table(in: window.contentView)?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue))
		}

		/// The columns are fitted a moment after a change.
		func checkRoom(line: UInt = #line) async throws {
			let list = try XCTUnwrap(table(in: window.contentView)), scrollView = try XCTUnwrap(list.enclosingScrollView)

			try await wait(line: line) { abs(list.frame.width - scrollView.contentSize.width) <= 1 }
		}

		try await wait { column(.kind)?.width == CGFloat(FileOrder.Column.kind.usualWidth) }
		try await checkRoom()
		column(.kind)?.width = 190
		XCTAssertEqual(model.settings.widths["files.kind"], 190)
		try await checkRoom()

		// The divider beside the names changes the next column.
		column(.name)?.width += 20
		XCTAssertEqual(model.settings.widths["files.kind"], 170)
		session.files.open("/Shelf")
		try await wait { column(.kind)?.width == 170 && session.files.listing.isLoading == false }

		window.setContentSize(NSSize(width: 860, height: 480))
		try await wait { column(.kind)?.isHidden == true }
		XCTAssertEqual(column(.size)?.isHidden, false)
		try await checkRoom()
		window.setContentSize(NSSize(width: 1300, height: 600))
		try await wait { column(.kind)?.isHidden == false && column(.kind)?.width == 170 }
		model.close(session)
	}

	/// The keys that close a preview are not taken from its field for finding text.
	func testPreviewKeys() throws {
		func press(_ characters: String, typing isTyping: Bool = false, flags: NSEvent.ModifierFlags = []) throws -> Bool {
			let window = PreviewWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled, .closable],
				backing: .buffered, defer: false)
			let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))

			window.isReleasedWhenClosed = false
			window.alphaValue = 0
			window.contentView?.addSubview(field)
			window.orderBack(nil)
			defer { window.close() }
			window.makeFirstResponder(isTyping ? field : nil)
			window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
				windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
				keyCode: characters == " " ? 49 : 53)))

			return !window.isVisible
		}

		XCTAssertTrue(try press(" "))
		XCTAssertTrue(try press("\u{1B}"))
		XCTAssertFalse(try press(" ", typing: true))
		XCTAssertFalse(try press(" ", flags: .option))
	}

	/// Lines that belong together share a nick, and a new day is named.
	func testChatGroups() throws {
		let noon = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 12)))
		var transcript = Transcript()

		func text(_ change: (inout ChatLook) -> Void = { _ in }) -> String {
			var look = ChatLook(), previous: Transcript.Entry?

			change(&look)

			return transcript.entries.map { entry in
				defer { previous = entry }

				let (text, separatorLength, _) = TranscriptStyle(look).text(for: entry, after: previous)

				XCTAssertEqual(separatorLength == 0, previous == nil)

				return text.string
			}.joined()
		}

		func time(_ seconds: Double) -> String { noon.addingTimeInterval(seconds).timeDescription }

		transcript.append(.said("One", by: "Mira"), date: noon)
		transcript.append(.said("Two", by: "Mira"), date: noon.addingTimeInterval(60))
		transcript.append(.said("Three", by: "Noor"), date: noon.addingTimeInterval(90))
		transcript.append(.event("Okapi has left"), date: noon.addingTimeInterval(100))
		transcript.append(.event("Okapi has joined"), date: noon.addingTimeInterval(110))
		transcript.append(.event("Note"), date: noon.addingTimeInterval(120))
		transcript.append(.said("Four", by: "Noor"), date: noon.addingTimeInterval(1000))
		transcript.append(.said("Five", by: "Noor"), date: noon.addingTimeInterval(1400))

		XCTAssertEqual(text(), """
			Mira  \(time(0))
			One
			Two
			Noor  \(time(90))
			Three
			Okapi has left
			Okapi has joined
			Note
			Noor  \(time(1000))
			Four
			Noor  \(time(1400))
			Five
			""")

		let events = transcript.entries.filter { if case .event = $0.content { true } else { false } }
		let spacing = zip(events, [nil] + events).map { entry, previous in
			let text = TranscriptStyle(ChatLook()).text(for: entry, after: previous).text

			return (text.attribute(.paragraphStyle, at: text.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore
		}

		XCTAssertEqual(spacing, [12, 1, 1])
		XCTAssertTrue(text { $0.options.pauseMinutes = 10 }.contains("Note\n\(time(1000))\nNoor  \(time(1000))\nFour\nNoor"))
		XCTAssertEqual(text { $0.appearance.isCompact = true }, "Mira: One\nMira: Two\nNoor: Three\nOkapi has left\nOkapi has joined\nNote\nNoor: Four\nNoor: Five")

		transcript.append(.said("Six", by: "Noor"), date: noon.addingTimeInterval(12 * 3600 + 60))

		let day = noon.addingTimeInterval(24 * 3600).formatted(.dateTime.weekday(.wide).day().month(.wide))

		XCTAssertTrue(text().hasSuffix("\n\(day), \(time(60 + 12 * 3600))\nNoor  \(time(60 + 12 * 3600))\nSix"), text())
	}

	/// A long chat must not hold up the window.
	func testLongTranscript() async throws {
		let controller = TranscriptController()
		var transcript = Transcript(), look = ChatLook()

		func append(_ count: Int) {
			for number in 0..<count {
				transcript.append(.said("Message \(number) with some words, see http://www.example.com/\(number) for more", by: "Mira"))
			}
		}

		func makeView() -> some View {
			TranscriptView(transcript: transcript, look: look, controller: controller)
		}

		let hostingView = NSHostingView(rootView: makeView())
		let window = openWindow(hostingView, width: 700, height: 500)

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
		// The first line that is left names who speaks.
		XCTAssertTrue(textView.string.hasPrefix("Mira  "), String(textView.string.prefix(60)))

		// And with another look.
		let before = (textView.string as NSString).substring(to: firstVisibleCharacter() + 1)
		let number = try XCTUnwrap(before.matches(of: #/Message \d+ /#).last).output

		look.appearance.isCompact = true
		_ = try await measure {}
		XCTAssertTrue(textView.string.hasPrefix("Mira: "))
		XCTAssertTrue(firstVisibleText().contains(number), "\(firstVisibleText()), not \(number)")

		// The pictures are not part of the text.
		XCTAssertFalse(textView.string.unicodeScalars.contains("\u{FFFC}"))

		_ = try await measure { transcript.clear() }
		XCTAssertEqual(textView.string, "")
	}

	/// A chat with much formatting must not hold up the window.
	func testManyFormattedLines() async throws {
		let controller = TranscriptController()
		let style = "bold:0,4 italic:2,8 color:11,4:red color:16,5:bright-blue code:22,4 link:27,4:https://www.example.com/a quote:0,38"
		var transcript = Transcript()

		func text(isPlain: Bool = false) -> FormattedText {
			FormattedText(received: "Some words with a few formats and link\nand another line", style: isPlain ? "" : style)
		}

		func append(_ count: Int, _ text: FormattedText) {
			for _ in 0..<count {
				transcript.append(.said(text, by: "Mira"))
			}
		}

		XCTAssertEqual(text().styles.count, 7)

		func makeView() -> some View {
			TranscriptView(transcript: transcript, look: ChatLook(), controller: controller)
		}

		let hostingView = NSHostingView(rootView: makeView())

		_ = openWindow(hostingView, width: 700, height: 500)

		func measure(_ change: () -> Void) -> Duration {
			let start = ContinuousClock.now

			change()
			hostingView.rootView = makeView()
			hostingView.layoutSubtreeIfNeeded()
			hostingView.display()

			return ContinuousClock.now - start
		}

		func measureAll(_ change: () -> Void) -> Duration {
			transcript.clear()
			_ = measure {}

			return measure(change)
		}

		/// How long it takes until lines are shown that have just been received.
		func measureReceived(_ count: Int) -> Duration {
			measureAll { for _ in 0..<count { append(1, text()) } }
		}

		// Each line takes as long as in a short chat.
		let few = measureReceived(1000), many = measureReceived(8000)

		// Reading the formatting is left out here, as plain text has nothing like it and a build for tests is very slow at it.
		let plain = measureAll { append(5000, text(isPlain: true)) }
		let formatted = measureAll { append(5000, text()) }
		var next = Duration.zero

		for _ in 0..<20 {
			next += measure { append(1, text()) }
		}

		print("1000 received lines:", few, "8000:", many, "5000 plain ones:", plain, "formatted:", formatted, "one more:", next / 20)
		XCTAssertLessThan(many, few * 16)
		XCTAssertLessThan(formatted, plain * 12)
		XCTAssertLessThan(next / 20, formatted / 20)

		// The most that a server takes, in one text.
		let text = String(repeating: "ab ", count: 21_000)
		let parts = (0..<256).map { "\(["bold", "italic", "strike"][$0 % 3]):\($0 * 200),190" }.joined(separator: " ")
		let largest = measure { transcript.append(.said(FormattedText(received: text, style: parts), by: "Mira")) }

		print("largest text:", largest)
		XCTAssertLessThan(largest, .seconds(2))
	}

	/// Older text comes above what the user reads, and lines between change, without anything that moves or is built again.
	func testStoredTranscript() async throws {
		let controller = TranscriptController()
		var transcript = Transcript()

		func item(_ number: Int, _ text: String? = nil) -> Transcript.Item {
			var item = Transcript.Item(content: .said(FormattedText(text ?? "Message \(number) with some words, see http://www.example.com/\(number) for more"), by: "Mira"),
				date: Date(timeIntervalSinceNow: Double(number - 20_000)))

			item.number = EntryID(number)

			return item
		}

		let hostingView = NSHostingView(rootView: TranscriptView(transcript: transcript, look: ChatLook(), controller: controller))
		let textView = controller.textView

		_ = openWindow(hostingView, width: 700, height: 500)

		func measure(_ change: () -> Void) -> Duration {
			let start = ContinuousClock.now

			change()
			hostingView.rootView = TranscriptView(transcript: transcript, look: ChatLook(), controller: controller)
			hostingView.layoutSubtreeIfNeeded()
			hostingView.display()

			return ContinuousClock.now - start
		}

		func range(of number: Int) -> NSRange {
			(textView.string as NSString).range(of: "Message \(number) ")
		}

		/// How far a line is below the top.
		func offset(of number: Int) throws -> Double {
			let layoutManager = try XCTUnwrap(textView.layoutManager)
			let glyph = layoutManager.glyphIndexForCharacter(at: range(of: number).location)

			return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - textView.visibleRect.minY
		}

		func isVisible(_ number: Int) -> Bool {
			textView.visibleCharacters.map { NSLocationInRange(range(of: number).location, $0) } == true
		}

		/// Makes a change that doesn't move a line that the user sees.
		func measure(keeping number: Int, _ line: UInt = #line, _ change: () -> Void) throws -> Duration {
			XCTAssertTrue(isVisible(number), "\(number)", line: line)

			let before = try offset(of: number)
			let duration = measure(change)

			XCTAssertEqual(try offset(of: number), before, accuracy: 1, line: line)
			XCTAssertTrue(isVisible(number), "\(number)", line: line)

			return duration
		}

		// The user begins in the middle, a little below the top.
		let all = measure { transcript.insert((9001...9200).map { item($0) }) }

		controller.open(at: try XCTUnwrap(transcript.entries.first { $0.number == 9100 }).id)
		_ = measure {}

		XCTAssertTrue(isVisible(9100))
		XCTAssertTrue(isVisible(9099))
		XCTAssertFalse(isVisible(9090))
		XCTAssertFalse(controller.isAtEnd)

		// Older text, up to thousands of lines, while the user stays.
		var pages = Duration.zero

		for page in (25..<45).reversed() {
			pages += try measure(keeping: 9100) { transcript.insert((page * 200 + 1...page * 200 + 200).map { item($0) }) }
		}

		XCTAssertEqual(transcript.entries.count, 4200)
		XCTAssertEqual(textView.string.matches(of: #/Message \d+ /#).count, 4200)
		textView.scrollRangeToVisible(NSRange(location: 0, length: 1))
		_ = measure {}
		XCTAssertTrue(controller.isReading(near: transcript.entries.first?.id))
		// The separator before the first line goes, but not the line.
		_ = try measure(keeping: 5003) { transcript.insert((4801...5000).map { item($0) }) }

		// Changes far away and above the visible part.
		textView.scrollRangeToVisible(range(of: 7000))
		_ = measure {}

		textView.setSelectedRange(range(of: 8000))

		var changes = Duration.zero

		for number in 4900..<4920 {
			changes += try measure(keeping: 7000) {
				var changed = item(number, "Another text,\nwhich has more\nlines")

				changed.isEdited = true
				transcript.change(changed)
				transcript.remove { $0 == EntryID(number + 100) }
				transcript.append(item(number + 6000))
			}
		}

		XCTAssertTrue(textView.string.contains("lines (edited)\n"))
		XCTAssertEqual((textView.string as NSString).substring(with: textView.selectedRange()), "Message 8000 ")

		// The text is the same as if it was built at once.
		var other = Transcript()
		let otherController = TranscriptController()

		transcript.entries.forEach { other.append($0.item) }

		let otherView = NSHostingView(rootView: TranscriptView(transcript: other, look: ChatLook(), controller: otherController))

		let start = ContinuousClock.now

		_ = openWindow(otherView, width: 700, height: 500)
		otherView.layoutSubtreeIfNeeded()
		otherView.display()

		let complete = ContinuousClock.now - start

		XCTAssertEqual(textView.string, otherController.textView.string)
		print("200 messages:", all, "older page:", pages / 20, "change:", changes / 20, "4400 messages:", complete)
		XCTAssertLessThan(changes / 20, complete / 3)
		XCTAssertLessThan(pages / 20, complete)
	}
}

/// The stored chat in the window, as a server for Wired 1.2 sends it.
final class ExtendedViewTests: ViewTestCase {
	override class var serverVersion: TestServer.Version { .extended }

	private func textView(of session: Session) -> NSTextView {
		session.publicChat.transcriptController.textView
	}

	/// The user begins at the first unread line and scrolls up to the oldest one, while others go on.
	func testHistory() async throws {
		let server = try await startServer(.wired)
		let writer = try await logIn("Mira", to: server, login: "admin")

		for number in 1...600 {
			writer.submit("Line \(number).", in: writer.publicChat)
		}

		try await wait { writer.publicChat.transcript.entries.last?.plainText == "Mira: Line 600." }

		let reader = try await logIn("Alex", to: server, login: "admin")

		// The same account, whose lines are never unread.
		try await wait { reader.publicChat.transcript.entries.contains { $0.plainText == "Mira: Line 401." } }
		XCTAssertEqual(reader.publicChat.unreadCount, 0)
		reader.close()

		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.isEmpty == false }

		let session = model.sessions[0], chat = session.publicChat, textView = textView(of: session)

		_ = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)
		model.isWindowActive = true
		try await wait { textView.string.contains("Line 600.") && textView.visibleRect.height > 100 }

		// Guests only get the latest lines.
		XCTAssertEqual(chat.transcript.entries.filter { $0.number != nil }.count, 25)
		XCTAssertNotEqual(session.historyAccess, .all)
		XCTAssertTrue(chat.transcriptController.isAtEnd)
		XCTAssertNil(chat.firstUnreadID)
		model.close(session)
		writer.close()
	}

	func testScrolling() async throws {
		let server = try await startServer(.wired)
		let guest = try await logIn("Mira", to: server)

		for number in 1...600 {
			guest.submit("Line \(number).", in: guest.publicChat)
		}

		try await wait { guest.publicChat.transcript.entries.last?.plainText == "Mira: Line 600." }

		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 2 }

		let session = model.sessions[0], chat = session.publicChat, textView = textView(of: session)

		_ = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		// Everything is unread, so the user begins at the first line, which is some answers away.
		try await wait { chat.firstUnreadID != nil && !chat.transcriptController.isAtEnd && textView.visibleRect.height > 100 }
		model.isWindowActive = true
		XCTAssertEqual(chat.transcript.entries.first { $0.id == chat.firstUnreadID }?.plainText, "Mira: Line 1.")
		try await wait { textView.visibleCharacters.map { NSLocationInRange((textView.string as NSString).range(of: "Line 1.").location, $0) } == true }
		XCTAssertGreaterThan(chat.newLineCount, 0)

		// Lines come meanwhile, and the user goes on.
		guest.submit("Line 601.", in: guest.publicChat)
		try await wait { textView.string.contains("Line 601.") }
		XCTAssertFalse(chat.transcriptController.isAtEnd)
		chat.transcriptController.scrollToEnd()
		try await wait { chat.transcriptController.isAtEnd && chat.newLineCount == 0 }

		// The server knows after a while that all was read.
		try await Task.sleep(for: .seconds(4))
		model.close(session)

		let again = try await logIn("Alex", to: server, login: "admin")

		try await wait { again.publicChat.transcript.entries.contains { $0.plainText == "Mira: Line 402." } }
		XCTAssertEqual(again.publicChat.unreadCount, 0)
		XCTAssertNil(again.publicChat.firstUnreadID)
		XCTAssertFalse(again.publicChat.transcript.entries.contains { $0.plainText == "Mira: Line 401." })

		// Older lines come when they are needed, each of them once.
		let other = try makeModel(bookmarks: [])

		other.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		other.connect()
		try await wait { other.sessions.first?.publicChat.transcript.entries.contains { $0.plainText == "Mira: Line 402." } == true }

		let otherSession = other.sessions[0], otherText = self.textView(of: otherSession)

		_ = openWindow(NSHostingView(rootView: MainView(model: other)), width: 900, height: 500)
		try await wait { otherText.visibleRect.height > 100 && otherText.string.contains("Line 601.") }
		XCTAssertFalse(otherText.string.contains("Line 1."))

		for _ in 0..<200 where !otherText.string.contains("Line 1.") {
			otherSession.publicChat.transcriptController.perform(#selector(NSResponder.scrollPageUp))
			try await Task.sleep(for: .milliseconds(50))
		}

		let lines = otherText.string.matches(of: #/Line (\d+)\./#).compactMap { Int($0.1) }

		XCTAssertEqual(lines, Array(1...601))
		other.close(otherSession)
	}

	/// The keys, menus and the field while a line is changed.
	func testEditing() async throws {
		let server = try await startServer(.wired)
		let guest = try await logIn("Mira", to: server)
		let model = try makeModel(bookmarks: [])

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 2 && model.sessions.first?.privileges.clearNews == true }

		let session = model.sessions[0], chat = session.publicChat, textView = textView(of: session)
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		try await wait { (window.firstResponder as? NSTextView)?.isEditable == true }

		let field = try XCTUnwrap(window.firstResponder as? NSTextView)

		session.submit("Helo", in: chat)
		guest.submit("Bad words", in: guest.publicChat)
		try await wait { textView.string.contains("Helo") && textView.string.contains("Bad words") }

		func menu(at text: String) throws -> NSMenu {
			let layoutManager = try XCTUnwrap(textView.layoutManager)
			let glyphs = layoutManager.glyphRange(forCharacterRange: (textView.string as NSString).range(of: text), actualCharacterRange: nil)
			let frame = layoutManager.boundingRect(forGlyphRange: glyphs, in: try XCTUnwrap(textView.textContainer))
			let point = NSPoint(x: frame.midX + textView.textContainerOrigin.x, y: frame.midY + textView.textContainerOrigin.y)
			let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: textView.convert(point, to: nil), modifierFlags: [], timestamp: 0,
				windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

			return try XCTUnwrap(textView.menu(for: event))
		}

		func choose(_ title: String, at text: String) throws {
			let menu = try menu(at: text)

			menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
		}

		func titles(_ text: String) throws -> [String] {
			try menu(at: text).items.map(\.title).filter { $0.hasPrefix("Edit Line") || $0.hasPrefix("Delete Line") }
		}

		XCTAssertEqual(try titles("Helo"), ["Edit Line", "Delete Line…"])
		XCTAssertEqual(try titles("Bad words"), ["Delete Line…"])

		field.insertText("unfinished", replacementRange: field.selectedRange())
		try await wait { chat.draft == "unfinished" }
		window.makeFirstResponder(textView)
		try choose("Edit Line", at: "Helo")
		try await wait { field.string == "Helo" && window.firstResponder === field }

		// The keys for what was typed before do nothing now.
		field.doCommand(by: #selector(NSResponder.moveUp))
		XCTAssertEqual(chat.draft, "Helo")
		field.doCommand(by: #selector(NSResponder.cancelOperation))
		try await wait { field.string == "unfinished" && chat.editing == nil }
		// The view gets to know a change with the next frame.
		try await Task.sleep(for: .milliseconds(100))

		chat.edit(try XCTUnwrap(session.lastEditableLine(in: chat)))
		try await wait { field.string == "Helo" }
		field.insertText("Hello", replacementRange: NSRange(location: 0, length: 4))
		try await wait { chat.draft == "Hello" }
		field.doCommand(by: #selector(NSResponder.insertNewline))
		try await wait { field.string == "unfinished" && textView.string.contains("Hello (edited)") }

		// Others see it as well, and those with an older client nothing of it.
		try await wait { guest.publicChat.transcript.entries.contains { $0.plainText == "Alex: Hello (edited)" } }

		// The menus of the menu bar work with the selection.
		textView.setSelectedRange((textView.string as NSString).range(of: "words"))
		XCTAssertEqual(chat.selectedLine?.plainText, "Mira: Bad words")
		XCTAssertNil(model.question)
		try choose("Delete Line…", at: "Bad words")

		guard case .deleteLine(let line, _) = model.question else { return XCTFail("no question") }

		model.question = nil
		session.delete(line)
		try await wait { !textView.string.contains("Bad words") && !guest.publicChat.transcript.entries.contains { $0.plainText.contains("Bad words") } }
		XCTAssertNil(chat.selectedLine)
		XCTAssertNil(alerts.current)
		model.close(session)
	}

	/// The same as in `ViewTests`, with the pages that only a server for Wired 1.2 has.
	func testClosedExtendedSessionsAreReleased() async throws {
		struct Closed {
			weak var session: Session?
			weak var chat: Chat?
			weak var boards: Boards?
			weak var codes: InvitationCodes?
			weak var pages: StoredPages?
		}

		let server = try await startBoardServer()
		let model = try makeModel(bookmarks: [])
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)
		var closed: [Closed] = []

		for number in 0..<4 {
			model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
			model.connect()
			try await wait { model.sessions.first?.codes.canList == true && model.sessions.first?.boards.boards.isEmpty == false }

			let session = model.sessions[0]

			closed.append(Closed(session: session, chat: session.publicChat, boards: session.boards, codes: session.codes, pages: session.pages))

			// The last one is closed with another page than the first one.
			for page in [SessionPage.chat, .codes, .pages, .boards].dropLast(number) {
				model.show(page, of: session)
				try await Task.sleep(for: .milliseconds(100))
			}

			model.close(session)
			try await wait { model.sessions.isEmpty }
		}

		try await wait { closed.allSatisfy { $0.session == nil && $0.chat == nil && $0.boards == nil && $0.codes == nil && $0.pages == nil } }
		XCTAssertNotNil(window.contentView)
	}

	/// The same with the pages for profiles, new files and applications.
	func testClosedSessionsWithNewPagesAreReleased() async throws {
		struct Closed {
			weak var session: Session?
			weak var newFiles: NewFiles?
			weak var connects: Connects?
			weak var applications: Applications?
		}

		let server = try await startJoiningServer(.approval, version: .simulated, with: "profiles", "files")
		let model = try makeModel(bookmarks: [])
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 1100, height: 700)
		var closed: [Closed] = []

		try await server.order("file 60 5 /a.txt")

		for number in 0..<4 {
			model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
			model.connect()
			try await wait { model.sessions.first?.applications.canList == true && model.sessions.first?.newFiles.isLoaded == true }

			let session = model.sessions[0]

			closed.append(Closed(session: session, newFiles: session.newFiles, connects: session.connects, applications: session.applications))

			for page in [SessionPage.newFiles, .connects, .applications].dropLast(number) {
				model.show(page, of: session)
				try await Task.sleep(for: .milliseconds(100))
			}

			model.close(session)
			try await wait { model.sessions.isEmpty }
		}

		try await wait { closed.allSatisfy { $0.session == nil && $0.newFiles == nil && $0.connects == nil && $0.applications == nil } }
		XCTAssertNotNil(window.contentView)
	}

	/// The view of the text belongs to the chat and must not keep it.
	func testClosedSessionIsReleased() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(bookmarks: [])

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.people.count == 1 }

		weak let chat = model.sessions[0].publicChat
		weak let session = model.sessions[0]
		let window = openWindow(NSHostingView(rootView: MainView(model: model)), width: 900, height: 500)

		try await wait { chat?.transcriptController.textView.string.isEmpty == false }
		model.close(model.sessions[0])
		window.contentView = nil
		// On macOS 14, the toolbar of the window would stay as it was, with buttons for the chat.
		window.toolbar = nil
		try await wait { session == nil && chat == nil }
	}
}
