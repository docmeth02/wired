import XCTest

@testable import WiredMacKit

/// Keeps passwords in memory, so that the tests don't touch the keychain of the user.
@MainActor
final class TestPasswords: PasswordStore {
	private(set) var passwords: [Bookmark.ID: String] = [:]
	private var owners: [Bookmark.ID: String] = [:]
	var error: KeychainError?
	/// Whether the user has not answered a question of the keychain yet.
	var isAsking = false

	func password(for bookmark: Bookmark) throws -> String {
		if let error { throw error }

		return owners[bookmark.id] == bookmark.passwordOwner ? passwords[bookmark.id] ?? "" : ""
	}

	func setPassword(_ password: String, for bookmark: Bookmark) async throws {
		while isAsking {
			try await Task.sleep(for: .milliseconds(10))
		}

		if let error { throw error }

		passwords[bookmark.id] = password.isEmpty ? nil : password
		owners[bookmark.id] = bookmark.passwordOwner
	}
}

final class AppModelTests: ServerTestCase {
	private let passwords = TestPasswords()

	private func makeModel(connectsAtStart: Bool = false) throws -> AppModel {
		let defaults = try XCTUnwrap(UserDefaults(suiteName: applicationID))

		return AppModel(settings: Settings(defaults: defaults), certificates: certificates, passwords: passwords,
			connectsAtStart: connectsAtStart)
	}

	/// The settings may still save a password that was being typed when the bookmark was removed.
	func testPasswordOfRemovedBookmark() async throws {
		let model = try makeModel()
		let bookmark = Bookmark(name: "Harbor", address: ServerAddress(host: "harbor.example.com"), login: "alex")

		model.settings.bookmarks = [bookmark]
		model.save("typed", for: bookmark)
		model.remove(bookmark)
		model.save("late", for: bookmark)

		let hasPassword = await model.hasPassword(for: bookmark)

		XCTAssertFalse(hasPassword)
	}

	func testConnectAndSaveBookmark() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret", savesBookmark: true)
		model.connect()
		XCTAssertTrue(model.isConnecting)
		try await wait { !model.isConnecting }

		XCTAssertNil(model.alerts.failure)
		XCTAssertEqual(model.form, AppModel.Form())

		let bookmark = try XCTUnwrap(model.settings.bookmarks.first)

		XCTAssertEqual(bookmark.name, "")
		XCTAssertEqual(bookmark.label, "Test Server")
		XCTAssertEqual(bookmark.login, "admin")
		XCTAssertEqual(model.sessions.map(\.name), ["Test Server"])
		XCTAssertEqual(model.availableBookmarks, [])

		model.disconnect(from: model.sessions[0])

		guard case .disconnect(let session) = model.question else { return XCTFail("no question") }

		model.close(session)
		XCTAssertEqual(model.sessions.count, 0)
		XCTAssertEqual(model.page, .start)
		XCTAssertNil(model.alerts.failure)
		XCTAssertEqual(model.availableBookmarks, [bookmark])

		// As after a new start of the application.
		let nextModel = try makeModel()

		XCTAssertEqual(nextModel.availableBookmarks, [bookmark])
		nextModel.form.address = "typed"
		nextModel.connect(to: bookmark)
		try await wait { !nextModel.isConnecting }
		XCTAssertEqual(nextModel.form.address, "typed")
		XCTAssertEqual(nextModel.sessions.count, 1)
		nextModel.close(nextModel.sessions[0])

		nextModel.remove(bookmark)
		XCTAssertEqual(try makeModel().settings.bookmarks, [])
		try await wait { self.passwords.passwords.isEmpty }
	}

	func testWrongPassword() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "wrong", savesBookmark: true)

		let form = model.form

		model.connect()
		try await wait { !model.isConnecting }

		XCTAssertEqual(model.alerts.failure?.title, "Login Failed")
		XCTAssertEqual(model.sessions.count, 0)
		XCTAssertEqual(model.settings.bookmarks, [])
		XCTAssertEqual(model.form, form)
	}

	/// Refuses the next login, and returns what the client has sent for it.
	private func refuseLogin(at server: TestServer) async throws -> (user: String?, password: String?) {
		while let command = await server.nextCommand(), command != "HELLO" {}

		try server.send("200 a|1.1|Scripted")

		var user: String?

		while let command = await server.nextCommand() {
			if command.hasPrefix("USER ") {
				user = String(command.dropFirst(5))
			} else if command.hasPrefix("PASS") {
				try server.send("510 Login Failed")

				// Without a password, there is nothing after the name of the command.
				return (user, String(command.dropFirst(5)))
			}
		}

		return (user, nil)
	}

	/// A server could use the password at the one that it belongs to.
	func testPasswordStaysWithServer() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()
		let (secret, nothing) = (PasswordHash(password: "secret").string, PasswordHash(password: "").string)
		var bookmark = Bookmark(name: "Harbor", address: server.address, login: "alex")

		func connect() async throws -> (user: String?, password: String?) {
			model.settings.bookmarks = [bookmark]
			model.connect(to: bookmark)

			let sent = try await refuseLogin(at: server)

			try await wait { !model.isConnecting }
			XCTAssertNil(model.alerts.failure)
			XCTAssertEqual(model.page, .bookmark(bookmark.id))

			return sent
		}

		model.settings.bookmarks = [bookmark]
		model.save("secret", for: bookmark)

		let first = try await connect()

		XCTAssertEqual(first.password, secret)
		XCTAssertEqual(model.refusal(of: bookmark)?.contains("rejected"), true)

		// It is for another server now, which has the same address only for this test.
		var other = bookmark

		other.address.host = "other.example.com"
		model.save("other", for: other)

		let second = try await connect()

		XCTAssertEqual(second.password, nothing)
		XCTAssertEqual(model.refusal(of: bookmark), "The bookmark “Harbor” has no password for this server and login.")

		let hasPassword = await model.hasPassword(for: bookmark), otherHasPassword = await model.hasPassword(for: other)

		XCTAssertFalse(hasPassword)
		XCTAssertTrue(otherHasPassword)

		model.save("secret", for: bookmark)
		bookmark.login = "mira"

		let third = try await connect()

		XCTAssertEqual(third.user, "mira")
		XCTAssertEqual(third.password, nothing)
		bookmark.login = "alex"

		let fourth = try await connect()

		XCTAssertEqual(fourth.password, secret)

		// Without a login, it is that of a guest.
		bookmark.login = " "

		let fifth = try await connect()

		XCTAssertEqual(fifth.user, "guest")
	}

	/// The page of the bookmark, or the banner of a lost connection, asks for the password that was missing.
	func testPasswordIsCorrected() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()
		let bookmark = Bookmark(name: "Harbor", address: server.address, login: "admin")

		model.settings.bookmarks = [bookmark]
		model.connect(to: bookmark)
		XCTAssertEqual(model.connectingBookmark, bookmark.id)
		try await wait { !model.isConnecting }
		XCTAssertNil(model.connectingBookmark)
		XCTAssertNotNil(model.refusal(of: bookmark))

		model.connect(to: bookmark, password: "wrong")
		try await wait { !model.isConnecting }
		XCTAssertEqual(model.refusal(of: bookmark)?.contains("rejected"), true)
		XCTAssertEqual(passwords.passwords, [:])

		var other = bookmark

		other.login = "mira"
		XCTAssertNil(model.refusal(of: other))

		model.connect(to: bookmark, password: "secret")
		try await wait { model.sessions.count == 1 && !self.passwords.passwords.isEmpty }
		XCTAssertNil(model.refusal(of: bookmark))
		XCTAssertEqual(passwords.passwords[bookmark.id], "secret")
		model.close(model.sessions[0])
	}

	func testPasswordAfterLostConnection() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()
		let bookmark = Bookmark(name: "Harbor", address: server.address, login: "alex")

		model.settings.bookmarks = [bookmark]
		model.save("old", for: bookmark)
		model.connect(to: bookmark)
		try server.answerLogin(await server.nextCommand())
		try server.send("201 7")
		try await wait { model.sessions.count == 1 }

		let session = model.sessions[0]

		try server.closeConnection()
		try await wait { !session.isConnected }
		XCTAssertEqual(session.lossReason, "The server has unexpectedly disconnected.")
		XCTAssertFalse(session.isLoginRefused)
		session.reconnect()
		_ = try await refuseLogin(at: server)
		try await wait { session.status == .lost }
		XCTAssertTrue(session.isLoginRefused)
		XCTAssertTrue(session.lossReason.contains("rejected"))

		model.reconnect(session, password: "new")
		while let command = await server.nextCommand(), command != "HELLO" {}
		try server.answerLogin("HELLO")
		try server.send("201 7")
		try await wait { session.isConnected && self.passwords.passwords[bookmark.id] == "new" }
		XCTAssertFalse(session.isLoginRefused)
		XCTAssertEqual(session.lossReason, "")
		XCTAssertEqual(model.settings.bookmarks.count, 1)
		model.close(session)
	}

	/// The names of servers in the sidebar, with and without bookmarks.
	func testNamesOfServers() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()
		let address = server.address.displayName

		func connect(_ login: String) async throws -> Session {
			let count = model.sessions.count

			model.form = AppModel.Form(address: address, login: login, password: login == "admin" ? "secret" : "")
			model.connect()
			try await wait { model.sessions.count == count + 1 }

			return model.sessions[count]
		}

		let admin = try await connect("admin")

		XCTAssertEqual(admin.name, "Test Server")
		XCTAssertNil(model.distinction(of: admin))

		let guest = try await connect("guest")

		XCTAssertEqual(model.distinction(of: admin), "admin")
		XCTAssertEqual(model.distinction(of: guest), "guest")
		model.settings.bookmarks = [Bookmark(name: "Test Server", address: ServerAddress(host: "other.example.com"), login: "")]
		XCTAssertEqual(model.distinction(of: model.settings.bookmarks[0]), "other.example.com")

		// The choice moves to the bookmark, and a new name counts at once.
		admin.display.name = admin.names.next
		XCTAssertEqual(admin.name, address)
		XCTAssertTrue(model.canAddShownBookmark)
		model.show(.files, of: admin)
		model.addShownBookmark()
		XCTAssertFalse(model.canAddShownBookmark)
		XCTAssertEqual(admin.name, address)
		model.rename(admin, to: "Home")
		XCTAssertEqual(admin.name, "Home")
		XCTAssertEqual(model.settings.bookmarks.map(\.name), ["Test Server", "Home"])
		model.rename(admin, to: "")
		XCTAssertEqual(admin.name, "Test Server")
		XCTAssertEqual(model.settings.bookmarks.count, 2)

		model.rename(guest, to: "")
		XCTAssertNil(guest.bookmark)
		model.rename(guest, to: "Visitor")
		XCTAssertEqual(guest.bookmark?.label, "Visitor")

		// Showing a page opens the server in the sidebar.
		admin.display.isCollapsed = true
		XCTAssertEqual(admin.bookmark?.display.isCollapsed, true)
		model.show(.news, of: guest)
		XCTAssertTrue(admin.display.isCollapsed)
		model.open(try XCTUnwrap(admin.bookmark))
		XCTAssertEqual(model.page, .session(admin.id, .chat))
		XCTAssertFalse(admin.display.isCollapsed)

		model.settings.confirmsDisconnect = false
		model.disconnect(from: guest)
		XCTAssertNil(model.question)
		XCTAssertEqual(model.sessions.count, 1)
		model.open(try XCTUnwrap(model.settings.bookmarks.last))
		try await wait { model.sessions.count == 2 }
		model.sessions.forEach(model.close)
	}

	/// Transfers are never stopped without a question.
	func testDisconnectWithTransfers() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()

		model.settings.confirmsDisconnect = false
		model.settings.downloadFolder = try makeFolder("Downloads")

		let answers = server.answer { _ in [] }

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.publicChat.isLoading == false }

		let session = model.sessions[0]

		XCTAssertFalse(model.mustConfirmEnd(of: model.sessions))

		// Pictures that were chosen are also something to lose.
		let pictures = session.publicChat.pictures

		pictures.add([.data(try TestPicture.photo(.png), name: "Harbor.png")], maximumCount: 1)
		XCTAssertTrue(model.mustConfirmEnd(of: model.sessions))
		try await wait { pictures.items.count == 1 }
		XCTAssertTrue(model.mustConfirmEnd(of: model.sessions))
		pictures.removeAll()
		XCTAssertFalse(model.mustConfirmEnd(of: model.sessions))

		let alert = AppDelegate.quitAlert(losesChanges: false, losesPictures: true, transferCount: 1)

		XCTAssertTrue(alert.informativeText.contains("The pictures that you have not sent will be lost. 1 transfer"))
		XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["", "\u{1B}"])
		session.transfers.download(try file("/large", size: 1000))
		try await wait { model.runningTransferCount == 1 }
		model.disconnect(from: session)

		guard case .disconnect = model.question else { return XCTFail("no question") }

		XCTAssertTrue(AppDelegate.quitAlert(losesChanges: false, transferCount: 1).informativeText.hasSuffix("1 transfer is running and will be stopped."))
		model.question = nil
		model.close(session)
		answers.cancel()
	}

	/// Connecting again uses what the bookmark has by now.
	func testReconnectWithNewPassword() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()
		let bookmark = Bookmark(name: "Harbor", address: server.address, login: "alex")

		model.settings.bookmarks = [bookmark]
		model.save("first", for: bookmark)
		model.connect(to: bookmark)
		try server.answerLogin(await server.nextCommand())
		try server.send("201 7")
		try await wait { model.sessions.count == 1 }

		let session = model.sessions[0]

		try server.closeConnection()
		try await wait { !session.isConnected }
		model.save("second", for: bookmark)
		session.reconnect()

		let second = try await refuseLogin(at: server)

		XCTAssertEqual(second.password, PasswordHash(password: "second").string)
		try await wait { session.status == .lost }

		// What was typed for the session counts until the server refuses it.
		session.reconnect(with: Credentials(login: "alex", password: "typed"))

		let typed = try await refuseLogin(at: server)

		XCTAssertEqual(typed.password, PasswordHash(password: "typed").string)
		try await wait { session.status == .lost }

		// The user can't be asked by the keychain now.
		passwords.error = KeychainError(status: errSecInteractionNotAllowed)
		model.settings.bookmarks[0].reconnectsAutomatically = true
		session.reconnect()
		try await wait { model.alerts.failure?.title.contains("Keychain") == true }
		XCTAssertEqual(session.status, .lost)
		XCTAssertEqual(model.sessions.count, 1)
		passwords.error = nil

		// The bookmark is for another server now, so its password is, too.
		model.settings.bookmarks[0].address.host = "other.example.com"
		model.save("other", for: model.settings.bookmarks[0])
		session.reconnect()

		let last = try await refuseLogin(at: server)

		XCTAssertEqual(last.password, PasswordHash(password: "typed").string)
		model.close(session)
	}

	/// The application ends when the passwords are saved, but doesn't wait for ever.
	func testPasswordsBeforeTheEnd() async throws {
		let model = try makeModel()
		let bookmark = Bookmark(name: "Harbor", address: ServerAddress(host: "harbor.example.com"), login: "alex")

		model.settings.bookmarks = [bookmark]
		XCTAssertFalse(model.isSavingPasswords)
		passwords.isAsking = true
		model.save("secret", for: bookmark)
		XCTAssertTrue(model.isSavingPasswords)

		let timeout = await model.finishSavingPasswords(within: .milliseconds(100)).value

		XCTAssertTrue(timeout is KeychainTimeout)
		XCTAssertTrue(model.isSavingPasswords)
		passwords.isAsking = false

		let end = await model.finishSavingPasswords(within: .seconds(20)).value

		XCTAssertNil(end)
		XCTAssertFalse(model.isSavingPasswords)
		XCTAssertEqual(passwords.passwords[bookmark.id], "secret")

		passwords.error = KeychainError(status: errSecUserCanceled)
		model.save("other", for: bookmark)

		let refusal = await model.finishSavingPasswords(within: .seconds(20)).value

		XCTAssertTrue(refusal is KeychainError)
		XCTAssertNil(model.alerts.failure)

		// One that is added while the application waits counts as well.
		passwords.error = nil
		passwords.isAsking = true
		model.save("third", for: bookmark)

		let finishing = model.finishSavingPasswords(within: .seconds(20))

		model.save("fourth", for: bookmark)
		try await Task.sleep(for: .milliseconds(100))
		model.save("fifth", for: bookmark)
		passwords.isAsking = false

		let last = await finishing.value

		XCTAssertNil(last)
		XCTAssertFalse(model.isSavingPasswords)
		XCTAssertEqual(passwords.passwords[bookmark.id], "fifth")
		XCTAssertEqual(AppDelegate.passwordAlert(KeychainTimeout()).buttons.map(\.keyEquivalent), ["", "\u{1B}"])
	}

	/// Cancel ends all attempts, but a server that is not there only its own.
	func testConnectAtStart() async throws {
		let missing = try await TestServer(.silent)
		let servers = [try await startServer(.silent), try await startServer(.scripted)]
		let model = try makeModel()

		missing.stop()
		model.settings.bookmarks = ([missing] + servers).map { server in
			Bookmark(name: "Harbor", address: server.address, login: "guest", connectsAtStart: true)
		}

		let start = Task { await model.connectAtStart() }

		// The first one has failed.
		try await wait { model.alerts.failure != nil && model.isConnecting }
		model.cancel()
		await start.value
		XCTAssertFalse(model.isConnecting)
		XCTAssertEqual(model.sessions.count, 0)
	}

	func testInvalidAddress() throws {
		let model = try makeModel()

		model.form.address = "a:b"
		model.connect()

		XCTAssertFalse(model.isConnecting)
		XCTAssertEqual(model.alerts.failure?.title, "Invalid Address")
	}

	func testCancel() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()

		model.form.address = server.address.hostAndPort
		model.connect()

		let command = await server.nextCommand()

		XCTAssertEqual(command, "HELLO")
		model.cancel()
		XCTAssertFalse(model.isConnecting)
		try server.send("200 a|1.1|b")
		try await Task.sleep(for: .milliseconds(200))

		XCTAssertNil(model.alerts.failure)
		XCTAssertEqual(model.sessions.count, 0)
	}

	/// The login is only sent after the new certificate has been accepted.
	func testCertificateQuestion() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()

		CFPreferencesSetAppValue("CertificateFingerprints" as CFString, [server.address.hostAndPort: "00"] as CFDictionary,
			applicationID as CFString)

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { !model.isConnecting }

		XCTAssertNil(model.alerts.failure)

		let question = try XCTUnwrap(model.alerts.certificateQuestion)

		XCTAssertEqual(question.change.knownFingerprint, "00")
		model.alerts.dismiss()
		question.accept()
		try server.answerLogin(await server.nextCommand())

		for command in ["NICK \(NSUserName())", "STATUS "] {
			let received = await server.nextCommand()

			XCTAssertEqual(received?.trimmingCharacters(in: .whitespaces), command.trimmingCharacters(in: .whitespaces))
		}

		let client = await server.nextCommand()
		let user = await server.nextCommand()

		XCTAssertEqual(client?.hasPrefix("CLIENT Wired Classic/"), true)
		XCTAssertEqual(user, "USER guest")
	}

	/// A server may say hello and then nothing useful.
	func testLoginWithoutAnswer() async throws {
		let server = try await startServer(.scripted)
		let certificates = certificates

		func logIn(timeLimit: Duration, answer: [String]) async throws -> any Error {
			async let login = Login(to: server.address, with: Credentials(login: "guest", password: ""),
				as: Profile(nick: "Alex", status: ""), certificates: certificates, timeLimit: timeLimit)

			while let command = await server.nextCommand(), command != "HELLO" {}

			for message in answer {
				// The reply to a ping that wasn't sent yet would be ignored.
				if message.hasPrefix("202 ") {
					while let command = await server.nextCommand(), command != "PING" {}
				}

				try server.send(message)
			}

			do {
				_ = try await login
			} catch {
				return error
			}

			throw CancellationError()
		}

		let hello = "200 a|1.1|Scripted"
		let silence = try await logIn(timeLimit: .milliseconds(500), answer: [hello, "503 Syntax Error"])

		XCTAssertEqual(silence as? LinkError, .loginNotAnswered)

		let ending = try await logIn(timeLimit: .seconds(30), answer: [hello, "503 Syntax Error", "500 Command Failed", "202 Pong"])

		XCTAssertEqual(ending as? ServerError, ServerError(code: .commandFailed, text: "Command Failed"))

		let refusal = try await logIn(timeLimit: .seconds(30), answer: ["500 Command Failed"])

		XCTAssertEqual(refusal as? ServerError, ServerError(code: .commandFailed, text: "Command Failed"))
	}

	/// Several connections can end at once.
	func testAlertsWaitForEachOther() async throws {
		let alerts = AlertQueue()
		let change = CertificateChange(address: ServerAddress(host: "a"), knownFingerprint: "0", newFingerprint: "1")

		alerts.show(LinkError.closedByServer, of: "A")
		alerts.show(.certificate(AlertQueue.CertificateQuestion(change: change) {}))
		alerts.show(LinkError.closedByServer, of: "B")

		XCTAssertEqual(alerts.failure?.title, "A: Connection Lost")
		XCTAssertNil(alerts.certificateQuestion)

		alerts.dismiss()
		XCTAssertNil(alerts.current)
		try await wait { alerts.certificateQuestion != nil }

		alerts.dismiss()
		try await wait { alerts.failure?.title == "B: Connection Lost" }

		alerts.dismiss()
		try await Task.sleep(for: .milliseconds(50))
		XCTAssertNil(alerts.current)
	}

	/// Many transfers that fail at once are not many alerts.
	func testTransferFailuresShareAlert() async throws {
		let alerts = AlertQueue()

		for number in 1...100 {
			alerts.showTransferFailure(TransferError.fileChanged("\(number)"), of: "\(number)")
		}

		XCTAssertEqual(alerts.failure?.title, "1: Transfer Failed")
		alerts.dismiss()
		try await wait { alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.title, "99 Transfers Failed")
		alerts.dismiss()
		try await Task.sleep(for: .milliseconds(50))
		XCTAssertNil(alerts.current)
	}

	func testLostConnection() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()

		model.form.address = server.address.hostAndPort
		model.connect()
		try server.answerLogin(await server.nextCommand())
		try server.send("201 7")
		try await wait { model.sessions.count == 1 }

		try server.send("200 a|1.1|Renamed")
		try await wait { model.sessions.first?.name == "Renamed" }

		try server.closeConnection()

		let session = model.sessions[0]

		try await wait { !session.isConnected }
		XCTAssertNil(model.alerts.current)
		XCTAssertEqual(session.publicChat.transcript.entries.last?.plainText, "Lost connection to Renamed")

		// Connecting to the same server uses the same session.
		model.form.address = server.address.hostAndPort
		model.form.savesBookmark = true
		model.connect()
		XCTAssertFalse(model.isConnecting)
		XCTAssertEqual(session.status, .reconnecting)
		XCTAssertEqual(model.shownSession?.session.id, session.id)
		XCTAssertEqual(model.form.address, "")

		// The bookmark that was asked for comes after the login.
		XCTAssertEqual(model.settings.bookmarks, [])
		while let command = await server.nextCommand(), !command.hasPrefix("HELLO") {}
		try server.answerLogin("HELLO")
		try server.send("201 7")
		try await wait { session.isConnected }
		XCTAssertEqual(model.settings.bookmarks.map(\.address), [server.address])
		XCTAssertEqual(session.bookmarkID, model.settings.bookmarks[0].id)
		model.close(session)
	}

	/// The commands of the menu that go to another server or page.
	func testMovingBetweenServers() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel()

		for (index, login) in ["admin", "guest"].enumerated() {
			model.form = AppModel.Form(address: server.address.hostAndPort, login: login, password: login == "admin" ? "secret" : "")
			model.connect()
			try await wait { model.sessions.count == index + 1 && !model.sessions[index].publicChat.isLoading }
		}

		let (first, second) = (model.sessions[0], model.sessions[1])

		var openCount = 0

		try await wait { first.canManageAccounts }
		model.openWindow = { openCount += 1 }
		model.show(.files, of: first)
		XCTAssertTrue(model.canReload)
		model.reload()
		try await wait { !first.files.listing.files.isEmpty }
		model.showOtherSession(forward: true)
		XCTAssertEqual(model.page, .session(second.id, .files))
		model.showOtherSession(forward: true)
		XCTAssertEqual(model.page, .session(first.id, .files))

		// The other server doesn't have this page.
		model.show(.accounts, of: first)
		model.showOtherSession(forward: false)
		XCTAssertEqual(model.page, .session(second.id, .chat))
		XCTAssertFalse(model.canReload)
		model.showTrackers()
		XCTAssertEqual(model.page, .localServers)
		model.showOtherSession(forward: true)
		XCTAssertEqual(model.page, .session(first.id, .chat))

		// All of this can only be seen in the window, which may be closed.
		XCTAssertEqual(openCount, 7)
		model.question = .clearNews(first)
		model.sheet = .kick(first.publicChat.people[0], first)
		first.showConversation(with: first.publicChat.people[0])
		FileActions(model: model, session: first).showInFiles("/readme.txt")
		XCTAssertEqual(openCount, 11)
		model.question = nil
		model.sheet = nil
		XCTAssertEqual(openCount, 11)
		model.close(first)
		model.close(second)
	}

	/// The next server is the next one in the sidebar, where those without a connection come last.
	func testOrderOfServers() async throws {
		let model = try makeModel()
		let servers = [try await startServer(.wired), try await startServer(.wired), try await startServer(.wired)]

		for (index, server) in servers.enumerated() {
			model.form.address = server.address.hostAndPort
			model.connect()
			try await wait { model.sessions.count == index + 1 }
		}

		let sessions = model.sessions

		servers[1].stop()
		try await wait { !sessions[1].isConnected }
		model.show(.files, of: sessions[0])

		for session in [sessions[2], sessions[1], sessions[0]] {
			model.showOtherSession(forward: true)
			XCTAssertEqual(model.page, .session(session.id, .files))
		}

		model.showOtherSession(forward: false)
		XCTAssertEqual(model.page, .session(sessions[1].id, .files))
		sessions.forEach(model.close)
	}

	func testWiredLink() throws {
		let model = try makeModel()

		model.open(try XCTUnwrap(URL(string: "WIRED://harbor.example.com:2010/")))

		XCTAssertEqual(model.form, AppModel.Form(address: "harbor.example.com:2010"))
		XCTAssertFalse(model.isConnecting)

		model.open(try XCTUnwrap(URL(string: "wired://sam:p%40ss@[2001:db8::1]:2010/")))
		XCTAssertEqual(model.form, AppModel.Form(address: "[2001:db8::1]:2010", login: "sam", password: "p@ss"))
		model.open(try XCTUnwrap(URL(string: "wired://sam:secret@harbor.example.com:99999/")))
		XCTAssertFalse(model.form.address.contains("secret"))
		XCTAssertFalse(model.isConnecting)
	}

	/// The attempt doesn't lose what the user has entered, and the last link comes after it.
	func testLinkWhileConnecting() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()

		model.form.address = server.address.hostAndPort
		model.connect()
		model.open(try XCTUnwrap(URL(string: "wired://first.example.com/")))
		model.open(try XCTUnwrap(URL(string: "wired://second.example.com/")))
		XCTAssertEqual(model.form.address, server.address.hostAndPort)
		model.cancel()
		try await wait { model.form.address == "second.example.com" }
		XCTAssertFalse(model.isConnecting)
	}

	/// The servers of the bookmarks don't cover the link that has started the application.
	func testLinkAtStart() async throws {
		let server = try await startServer(.wired)
		let model = try makeModel(connectsAtStart: true)

		model.settings.bookmarks = [Bookmark(name: "Harbor", address: server.address, login: "guest", connectsAtStart: true)]
		model.open(try XCTUnwrap(URL(string: "wired://link.example.com/")))
		await model.connectAtStart()

		XCTAssertEqual(model.sessions.count, 1)
		XCTAssertEqual(model.page, .start)
		XCTAssertEqual(model.form.address, "link.example.com")
		model.sessions.forEach(model.close)
	}
}

private extension TestServer {
	func answerLogin(_ command: String?) throws {
		XCTAssertEqual(command, "HELLO")
		try send("200 a|1.1|Scripted")
	}
}
