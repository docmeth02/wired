import XCTest

@testable import WiredMacKit

/// New accounts, invitation codes, passwords, pages and rights, with a server for Wired 1.2.
class JoiningTests: ServerTestCase {
	private let passwords = TestPasswords()

	private func makeModel() throws -> AppModel {
		let defaults = try XCTUnwrap(UserDefaults(suiteName: applicationID))

		return AppModel(settings: Settings(defaults: defaults), certificates: certificates, passwords: passwords)
	}

	private func user(_ name: String) -> AccountID {
		AccountID(kind: .user, name: name)
	}

	/// An administrator who sees everything.
	private func logInAdmin(to server: TestServer) async throws -> Session {
		let admin = try await logIn("Alex", to: server, login: "admin")

		try await wait { admin.canSeeCodes && admin.codes.canList }

		return admin
	}

	private func createCode(_ admin: Session, note: String = "") async throws -> String {
		let (codes, error) = await admin.codes.create(count: 1, validFor: nil, note: note)

		XCTAssertNil(error)

		return try XCTUnwrap(codes.first?.code)
	}

	private func createAccount(_ name: String, in accounts: Accounts, change: (AccountEditor) -> Void = { _ in }) async throws {
		accounts.go(to: .create)

		let editor = try XCTUnwrap(accounts.editor)

		editor.id = user(name)
		editor.passwordChange = .new("lighthouse")
		change(editor)
		XCTAssertTrue(accounts.canSave)
		accounts.save()
		try await wait { accounts.editor?.isNew == false }
	}

	private func edit(_ id: AccountID, in accounts: Accounts) async throws -> AccountEditor {
		accounts.go(to: .select([id]))
		try await wait { accounts.editor?.id == id && accounts.editor?.privileges != nil }

		return try XCTUnwrap(accounts.editor)
	}

	private func fill(_ registration: Registration, login: String, code: String = "", password: String = "lighthouse") {
		registration.login = login
		registration.password = password
		registration.repeatedPassword = password
		registration.code = code
	}

	private func registration(_ model: AppModel) async throws -> Registration {
		try await wait { !model.isConnecting }

		guard case .registration(let registration) = model.sheet else {
			XCTFail("no form: \(String(describing: model.alerts.failure))")

			throw CancellationError()
		}

		return registration
	}

	// MARK: - New accounts

	func testRegistrationWithCode() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)
		let code = try await createCode(admin)
		let model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort, login: "zoe", savesBookmark: true)
		model.askForRegistration()
		XCTAssertTrue(model.isConnecting)

		let registration = try await registration(model)

		XCTAssertEqual(registration.serverName, "Test Server")
		XCTAssertTrue(registration.needsCode)
		XCTAssertEqual(registration.login, "zoe")
		fill(registration, login: "zoe")
		XCTAssertFalse(registration.canRegister)

		// Nothing that the user has typed is in the error.
		registration.code = "AAAABBBBCCCCDDDD"
		model.register(registration)
		try await wait { !registration.isRunning }
		XCTAssertEqual(registration.failure, RegistrationFailure.refused(ServerError(code: .invalidInvitation, text: "")).failureReason)
		XCTAssertNotNil(model.sheet)

		registration.code = InvitationCode.grouped(code).lowercased()
		registration.login = "ADMIN"
		model.register(registration)
		XCTAssertEqual(registration.failure, "This login is already taken or reserved. Please choose another one.")
		registration.login = "zoe"
		model.register(registration)
		try await wait { model.sessions.count == 1 }
		XCTAssertNil(model.sheet)
		XCTAssertNil(model.alerts.failure)
		XCTAssertEqual(model.sessions[0].login, "zoe")
		try await wait { model.sessions[0].ownPerson?.isMember == true }

		// The new login is saved like that of any other connection.
		let bookmark = try XCTUnwrap(model.settings.bookmarks.first)

		XCTAssertEqual(bookmark.login, "zoe")
		try await wait { self.passwords.passwords[bookmark.id] == "lighthouse" }

		// The code is used, and the administrator sees who has given it away.
		admin.codes.load()
		try await wait { !admin.codes.isLoading }
		XCTAssertEqual(admin.codes.list, [])

		let editor = try await edit(user("zoe"), in: admin.accounts)

		XCTAssertEqual(editor.original?.inviter, "admin")
		XCTAssertEqual(editor.group, "newcomers")

		let other = Registration(address: server.address, offer: RegistrationOffer(serverName: "Harbor", mode: .invite))

		fill(other, login: "mira", code: code)
		other.start(as: Profile(nick: "Mira", status: ""), certificates: certificates) { _ in XCTFail("registered twice") }
		try await wait { !other.isRunning }
		XCTAssertEqual(other.failure, RegistrationFailure.refused(ServerError(code: .invalidInvitation, text: "")).failureReason)
		model.disconnect(from: model.sessions[0])
	}

	// MARK: - Applications

	/// Applies for the account "zoe" like somebody who doesn't know the server yet.
	private func apply(_ model: AppModel, to server: TestServer, password: String = "lighthouse") async throws {
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "zoe", savesBookmark: true)
		model.askForRegistration()

		let form = try await registration(model)

		fill(form, login: "zoe", password: password)
		form.text = "I am a friend of Mira.\n"
		XCTAssertTrue(form.needsApproval)
		XCTAssertFalse(form.needsCode)
		model.register(form)
		try await wait { !form.isRunning }
	}

	private func applicant(_ model: AppModel) throws -> AppModel.Applicant {
		guard case .waiting(let applicant) = model.sheet else {
			XCTFail("not waiting: \(String(describing: model.alerts.failure))")

			throw CancellationError()
		}

		return applicant
	}

	func testApplication() async throws {
		let server = try await startJoiningServer(.approval)
		let admin = try await logInAdmin(to: server), other = try await logIn("Ben", to: server, login: "admin")
		var reports: [String] = []

		admin.report = { kind, text, page in reports.append("\(kind) \(text) \(page)") }
		try await wait { other.canDecideApplications && other.rights != nil && !other.applications.isLoading && !admin.applications.isLoading }
		XCTAssertTrue(admin.has(.applications))
		XCTAssertEqual(admin.unreadCount, 0)

		let model = try makeModel()

		try await apply(model, to: server)

		let new = try applicant(model)

		XCTAssertTrue(new.isNew)
		XCTAssertEqual(new.login, "zoe")
		XCTAssertNil(model.alerts.failure)
		XCTAssertEqual(model.sessions.count, 0)

		// It arrives at once at those who decide.
		try await wait { admin.applications.list.count == 1 && other.applications.list.count == 1 }
		XCTAssertEqual(admin.applications.list[0].text, "I am a friend of Mira.")
		XCTAssertEqual(admin.applications.list[0].address, "127.0.0.1")
		XCTAssertEqual(admin.unreadCount, 1)
		XCTAssertEqual(reports, ["page zoe wants an account. applications"])

		// The bookmark already has the login, and explains what is missing.
		let bookmark = try XCTUnwrap(model.settings.bookmarks.first)

		XCTAssertNotEqual(bookmark.serverName, "")
		try await wait { self.passwords.passwords[bookmark.id] == "lighthouse" }
		model.sheet = nil
		model.connect(to: bookmark)
		try await wait { !model.isConnecting }

		let waiting = try applicant(model)

		XCTAssertFalse(waiting.isNew)

		// Nobody else can take the login, and a guest can come in meanwhile.
		model.connectAsGuest(insteadOf: waiting)
		XCTAssertNil(model.sheet)
		try await wait { model.sessions.first?.ownPerson?.isMember == false }
		XCTAssertEqual(model.settings.bookmarks.count, 1)

		admin.applications.decide(admin.applications.list, isApproved: true)
		try await wait { admin.applications.list.isEmpty && !admin.applications.isLoading }

		// Somebody else has decided already.
		other.applications.decide(other.applications.list, isApproved: false)
		try await wait { other.applications.list.isEmpty && !other.applications.isLoading }
		XCTAssertNil(alerts.current)
		model.connect(to: bookmark)
		try await wait { model.sessions.count == 2 }
		XCTAssertEqual(model.sessions[1].login, "zoe")
		XCTAssertEqual(model.settings.applications, [:])
		model.sessions.forEach(model.close)
	}

	/// The server doesn't know the login any more, which the client can explain.
	func testDeclinedApplication() async throws {
		let server = try await startJoiningServer(.approval)
		let admin = try await logInAdmin(to: server), model = try makeModel()

		try await apply(model, to: server)
		try await wait { admin.applications.list.count == 1 }
		admin.applications.decide(admin.applications.list, isApproved: false)
		try await wait { admin.applications.list.isEmpty && !admin.applications.isLoading }

		let bookmark = try XCTUnwrap(model.settings.bookmarks.first)

		try await wait { self.passwords.passwords[bookmark.id] == "lighthouse" }
		model.sheet = nil
		model.connect(to: bookmark)
		try await wait { !model.isConnecting }
		XCTAssertEqual(model.refusal(of: bookmark), DeclinedApplication().failureReason)

		// Another application is possible, and the bookmark gets its password.
		try await apply(model, to: server, password: "foghorn at night")
		XCTAssertTrue(try applicant(model).isNew)
		XCTAssertEqual(model.settings.bookmarks.count, 1)
		try await wait { self.passwords.passwords[bookmark.id] == "foghorn at night" }

		// So does one with a wrong password, and whoever has none gets one.
		try await passwords.setPassword("wrong", for: bookmark)
		model.sheet = nil
		model.connect(to: bookmark, password: "foghorn at night")
		try await wait { self.passwords.passwords[bookmark.id] == "foghorn at night" }
		model.settings.bookmarks = []
		model.sheet = nil
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "zoe", password: "foghorn at night", savesBookmark: true)
		model.connect()
		try await wait { !model.isConnecting }
		XCTAssertFalse(try applicant(model).isNew)

		let new = try XCTUnwrap(model.settings.bookmarks.first)

		XCTAssertEqual(new.login, "zoe")
		try await wait { self.passwords.passwords[new.id] == "foghorn at night" }
	}

	/// A code makes the account at once, and a wrong one is not an application.
	func testCodeInsteadOfApplication() async throws {
		let server = try await startJoiningServer(.approval)
		let admin = try await logInAdmin(to: server)
		let code = try await createCode(admin)
		let form = Registration(address: server.address, offer: RegistrationOffer(serverName: "Harbor", mode: .approval))
		var logins: [Login] = []

		fill(form, login: "zoe", code: "AAAABBBBCCCCDDDD")
		XCTAssertFalse(form.needsApproval)
		XCTAssertTrue(form.canRegister)
		form.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { _ in XCTFail("no error") }
		try await wait { !form.isRunning }
		XCTAssertEqual(form.failure, RegistrationFailure.refused(ServerError(code: .invalidInvitation, text: "")).failureReason)
		form.code = code
		form.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { result in
			if case .success(let login) = result { logins.append(login) }
		}
		try await wait { logins.count == 1 }
		logins[0].link.close()
		XCTAssertEqual(admin.applications.list, [])
		form.text = String(repeating: "x", count: 1001)
		XCTAssertNil(form.problem)
		form.code = ""
		XCTAssertEqual(form.problem, .text)
	}

	/// A guest stays on the server while the application waits.
	func testApplicationOfGuest() async throws {
		let server = try await startJoiningServer(.approval)
		let model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort, savesBookmark: true)
		model.connect()
		try await wait { model.sessions.first?.canRegister == true }

		let guest = model.sessions[0]
		let form = Registration(guest: guest)

		model.sheet = .registration(form)
		fill(form, login: "zoe")
		model.register(form)
		try await wait { !form.isRunning }
		XCTAssertTrue(try applicant(model).isGuest)
		XCTAssertTrue(guest.isConnected)
		XCTAssertEqual(model.settings.bookmarks.map(\.loginOrGuest), [Credentials.guest, "zoe"])
		model.close(guest)
	}

	/// What the guest has typed is not lost with the new account.
	func testRegistrationWithDraft() async throws {
		let server = try await startJoiningServer(.open)
		let model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort, savesBookmark: true)
		model.connect()
		try await wait { model.sessions.first?.canRegister == true }

		let guest = model.sessions[0], registration = Registration(guest: guest)

		XCTAssertFalse(guest.hasDrafts)
		guest.publicChat.draft = "What I wanted to say"
		fill(registration, login: "zoe")
		model.sheet = .registration(registration)
		model.register(registration)
		try await wait { model.sessions.contains { $0.login == "zoe" && $0.isConnected } }
		XCTAssertEqual(model.sessions.count, 2)
		XCTAssertTrue(guest.isConnected)
		XCTAssertEqual(guest.publicChat.draft, "What I wanted to say")
		// The bookmark is for the new login.
		XCTAssertNil(guest.bookmarkID)
		XCTAssertEqual(model.settings.bookmarks.map(\.login), ["zoe"])
		model.close(guest)
	}

	func testOpenRegistrationOfGuest() async throws {
		let server = try await startJoiningServer(.open)
		let model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort, savesBookmark: true)
		model.connect()
		try await wait { model.sessions.count == 1 }

		let guest = model.sessions[0]

		try await wait { guest.canRegister }

		let registration = Registration(guest: guest)

		XCTAssertFalse(registration.needsCode)
		fill(registration, login: "zoe")
		model.sheet = .registration(registration)
		model.register(registration)
		try await wait { model.sessions.first?.login == "zoe" }

		// The new session takes the place of that of the guest, also in the bookmark.
		XCTAssertEqual(model.sessions.count, 1)
		XCTAssertFalse(guest.isConnected)
		XCTAssertNil(model.sheet)

		let bookmark = try XCTUnwrap(model.settings.bookmarks.first)

		XCTAssertEqual(model.settings.bookmarks.count, 1)
		XCTAssertEqual(bookmark.login, "zoe")
		XCTAssertEqual(model.sessions[0].bookmarkID, bookmark.id)
		try await wait { self.passwords.passwords[bookmark.id] == "lighthouse" }
		try await wait { model.sessions[0].ownPerson?.isMember == true }
		XCTAssertFalse(model.sessions[0].canRegister)
		model.disconnect(from: model.sessions[0])
	}

	/// The mode can change while the form is open.
	func testRegistrationThatIsClosed() async throws {
		let server = try await startJoiningServer()
		let guest = try await logIn("Zoe", to: server)

		try await wait { guest.canRegister }

		let form = Registration(guest: guest)

		fill(form, login: "zoe")
		XCTAssertTrue(form.needsCode)
		try await server.order("open")
		try await wait { !form.needsCode }
		XCTAssertTrue(form.canRegister)
		try await server.order("off")
		try await wait { !guest.canRegister }
		XCTAssertFalse(form.canRegister)

		// This form doesn't know it.
		let late = Registration(address: server.address, offer: RegistrationOffer(serverName: "", mode: .open))

		fill(late, login: "zoe")
		late.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { _ in XCTFail("registered") }
		try await wait { !late.isRunning }
		XCTAssertEqual(late.failure, "The server does not accept registrations.")

		// Nor that a code is needed. Then it asks for one.
		try await server.order("invite")
		try await wait { guest.canRegister }
		XCTAssertFalse(late.needsCode)
		late.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { _ in XCTFail("registered") }
		try await wait { !late.isRunning }
		XCTAssertEqual(late.failure, "The server needs an invitation code now.")
		XCTAssertTrue(late.needsCode)
		XCTAssertFalse(late.canRegister)
		try await server.order("off")
		try await wait { !guest.canRegister }

		let model = try makeModel()

		model.form.address = server.address.hostAndPort
		model.askForRegistration()
		try await wait { !model.isConnecting }
		XCTAssertEqual(model.alerts.failure?.title, "No New Accounts")
		XCTAssertNil(model.sheet)
	}

	func testTooManyRegistrations() async throws {
		let server = try await startJoiningServer(.open)
		var failure: String?

		for number in 1...4 {
			let form = Registration(address: server.address, offer: RegistrationOffer(serverName: "", mode: .open))

			fill(form, login: "zoe\(number)")
			form.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { result in
				(try? result.get())?.link.close()
			}
			try await wait { !form.isRunning }
			failure = form.failure
		}

		XCTAssertEqual(failure?.hasPrefix("The server received too many requests. Please wait: "), true)
	}

	/// Those for Wired 1.2 need not have a group for new accounts. All else is there.
	func testServerWithoutGroupForNewAccounts() async throws {
		let server = try await startServer(.wired, version: .extended)
		let model = try makeModel()

		model.form.address = server.address.hostAndPort
		model.askForRegistration()
		try await wait { !model.isConnecting }
		XCTAssertEqual(model.alerts.failure?.title, "No New Accounts")
		XCTAssertNil(model.sheet)

		let guest = try await logIn("Zoe", to: server)
		let admin = try await logInAdmin(to: server)

		try await wait { guest.canPage && admin.canChangePassword }
		XCTAssertFalse(guest.canRegister || admin.codes.canCreate)
		XCTAssertTrue(admin.canPage && admin.has(.codes) && admin.has(.pages))

		let (codes, error) = await admin.codes.create(count: 1, validFor: nil, note: "")

		XCTAssertEqual(codes, [])
		XCTAssertEqual((error as? ServerError)?.code, .registrationClosed)

		let editor = try await edit(user("guest"), in: admin.accounts)

		XCTAssertTrue(editor.hasRights)
	}

	/// Servers for Wired 1.1 have no accounts for everybody.
	func testOldServer() async throws {
		let server = try await startServer(.wired, version: .plain)
		let model = try makeModel()

		model.form.address = server.address.hostAndPort
		model.askForRegistration()
		try await wait { !model.isConnecting }
		XCTAssertEqual(model.alerts.failure?.title, "No New Accounts")

		let guest = try await logIn("Zoe", to: server)
		let admin = try await logIn("Alex", to: server, login: "admin")

		try await wait { admin.canManageAccounts }
		XCTAssertFalse(guest.canRegister || guest.canPage || admin.canPage || admin.canChangePassword)
		XCTAssertFalse(admin.has(.codes) || admin.has(.pages) || admin.canSeeCodes || admin.canAnswerPages)

		let editor = try await edit(user("guest"), in: admin.accounts)

		XCTAssertFalse(editor.hasRights)
		XCTAssertNil(editor.obstacle(with: admin.power))
		admin.accounts.go(to: .create)
		XCTAssertEqual(admin.accounts.editor?.hasRights, false)
	}

	/// The account exists after the server has said so, whatever happens then.
	func testLoginAfterRegistrationFails() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()
		let form = Registration(address: server.address, offer: RegistrationOffer(serverName: "Harbor", mode: .open))

		fill(form, login: "zoe")
		model.sheet = .registration(form)
		model.register(form)

		while let command = await server.nextCommand() {
			switch command.prefix(while: { $0 != " " }) {
			case "HELLO": try server.send("200 Wired/2.1|1.1|Harbor||")
			case "CLIENT": try server.send("210 x1 draft=1 account=1|protocol=1.2 command=262144 text=65536 register=open")
			case "PING": try server.send("202 Pong")
			case "PASS": try server.send("510 Login Failed")
			default: break
			}

			if command.hasPrefix("@") {
				XCTAssertEqual(command, "@1 REGISTER zoe|\(PasswordHash(password: "lighthouse").string)")
				try server.send("211 1|0")
			}

			if command.hasPrefix("PASS") { break }
		}

		try await wait { model.sheet == nil }
		XCTAssertEqual(model.form.login, "zoe")
		XCTAssertEqual(model.form.password, "lighthouse")
		XCTAssertTrue(try XCTUnwrap(model.alerts.failure?.message).hasPrefix("The account was created, but you are not logged in"))
		XCTAssertEqual(model.sessions.count, 0)
	}

	func testConnectionLostDuringRegistration() async throws {
		let server = try await startServer(.scripted)
		let form = Registration(address: server.address, offer: RegistrationOffer(serverName: "", mode: .open))

		fill(form, login: "zoe")
		form.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { _ in XCTFail("registered") }

		while let command = await server.nextCommand() {
			switch command.prefix(while: { $0 != " " }) {
			case "HELLO": try server.send("200 Wired/2.1|1.1|Harbor||")
			case "CLIENT": try server.send("210 x1 draft=1 account=1|protocol=1.2 command=262144 text=65536 register=open")
			case "PING": try server.send("202 Pong")
			default: break
			}

			if command.hasPrefix("@") { break }
		}

		try server.closeConnection()
		try await wait { !form.isRunning }
		XCTAssertEqual(form.failure, RegistrationFailure.unclear.failureReason)
	}

	/// Nothing is created after the user has given up.
	func testCancelledRegistration() async throws {
		let server = try await startServer(.scripted)
		let form = Registration(address: server.address, offer: RegistrationOffer(serverName: "", mode: .open))
		var commands: [String] = []

		fill(form, login: "zoe")
		form.start(as: Profile(nick: "Zoe", status: ""), certificates: certificates) { _ in XCTFail("registered") }

		let reading = Task {
			while let command = await server.nextCommand() {
				commands.append(command)
			}
		}

		defer { reading.cancel() }

		try await wait { commands.last == "HELLO" }
		try server.send("200 Wired/2.1|1.1|Harbor||")
		try await wait { commands.last == "PING" }
		form.cancel()
		try server.send("210 x1 draft=1 account=1|protocol=1.2 command=262144 text=65536 register=open")
		try server.send("202 Pong")
		try await wait { !form.isRunning }
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(commands.last, "PING")
		XCTAssertNil(form.failure)
	}

	/// The guest keeps the bookmark until the new login works.
	func testBookmarkAfterFailedLogin() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()
		let answers = server.answer(agreement: "x1 draft=1 account=1", parameters: "protocol=1.2 command=262144 text=65536 register=open")
		let bookmark = Bookmark(name: "Harbor", address: server.address, login: "guest")

		model.settings.bookmarks = [bookmark]
		model.connect(to: bookmark)
		try await wait { model.sessions.count == 1 && model.sessions[0].ownPerson != nil }

		let form = Registration(guest: model.sessions[0])

		fill(form, login: "zoe")
		answers.cancel()
		// This server only takes one connection.
		model.finish(form, with: .failure(RegistrationFailure.notLoggedIn(reason: "")))
		XCTAssertEqual(model.settings.bookmarks.map(\.login), ["guest"])
		XCTAssertEqual(model.form.login, "zoe")
		XCTAssertTrue(model.form.savesBookmark)
		model.close(model.sessions[0])
	}

	func testForm() {
		let form = Registration(address: ServerAddress(host: "harbor.example.com"), offer: RegistrationOffer(serverName: "", mode: .invite))

		XCTAssertEqual(form.serverName, "harbor.example.com")
		XCTAssertNil(form.problem)

		for login in ["zoé", "a b", "a/b", String(repeating: "a", count: 33), "ゾーイ", "a\u{663}"] {
			form.login = login
			XCTAssertEqual(form.problem, .login, login)
		}

		form.login = "Zoe.M-1_2"
		XCTAssertNil(form.problem)
		form.password = "short"
		XCTAssertEqual(form.problem, .password(.tooShort))
		form.password = "zoe.m-1_2"
		XCTAssertEqual(form.problem, .password(.sameAsLogin))
		form.password = "lighthouse"
		XCTAssertNil(form.problem)
		form.repeatedPassword = "lighthorse"
		XCTAssertEqual(form.problem, .password(.notRepeated))
		form.repeatedPassword = "lighthouse"
		XCTAssertFalse(form.canRegister)
		form.code = "K7QF"
		XCTAssertEqual(form.problem, .code)
		form.code = "k7qf 2mzx 4rtb 3wna"
		XCTAssertTrue(form.canRegister)
		XCTAssertEqual(PasswordProblem(of: "lighthouse", repeated: "", login: "zoe", old: "lighthouse"), .sameAsBefore)
	}

	// MARK: - Invitations

	private func link(_ code: String, to server: TestServer) throws -> URL {
		try XCTUnwrap(URL(string: Invitation(address: server.address, code: code).link))
	}

	func testInvitation() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)
		let code = try await createCode(admin)
		let model = try makeModel(), link = try link(code, to: server)

		model.open(link)

		let form = try await registration(model)

		// The code is only there, and everything else is left to the user.
		XCTAssertEqual(model.form, AppModel.Form(address: server.address.displayName))
		XCTAssertEqual(form.address, server.address)
		XCTAssertEqual(form.code, InvitationCode.grouped(code))
		XCTAssertEqual([form.login, form.password], ["", ""])
		XCTAssertFalse(form.canRegister)
		XCTAssertTrue(model.sessions.isEmpty)
		fill(form, login: "zoe", code: form.code)
		form.savesBookmark = true
		model.register(form)
		try await wait { model.sessions.count == 1 }
		XCTAssertEqual(model.sessions[0].login, "zoe")
		XCTAssertEqual(model.form, AppModel.Form())
		XCTAssertEqual(model.settings.bookmarks.map(\.address), [server.address])

		// Nobody needs the code any more, so it is nowhere.
		let saved = try XCTUnwrap(UserDefaults(suiteName: applicationID)?.persistentDomain(forName: applicationID))

		XCTAssertFalse(saved.isEmpty)
		XCTAssertFalse(String(describing: saved.mapValues { value in (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? String(describing: value) }).contains(code))
		model.sessions.forEach(model.close)

		// Somebody else is too late.
		model.settings.bookmarks = []
		model.open(link)

		let late = try await registration(model)

		fill(late, login: "noor", code: late.code)
		model.register(late)
		try await wait { !late.isRunning }
		XCTAssertEqual(late.failure, RegistrationFailure.refused(ServerError(code: .invalidInvitation, text: "")).failureReason)
		XCTAssertNotNil(model.sheet)
	}

	/// A link in the field for the address does the same, unless the user has a login.
	func testPastedInvitation() async throws {
		let server = try await startJoiningServer(), model = try makeModel()
		let link = try link("hello", to: server).absoluteString

		for ask in [model.connect, model.askForRegistration] {
			model.form = AppModel.Form(address: link)
			ask()

			let form = try await registration(model)

			// Only a code gets into the field, and the user sees that there is none.
			XCTAssertEqual(form.code, "")
			XCTAssertEqual(form.linkProblem, "The link has no valid invitation code.")
			XCTAssertEqual(model.form.address, server.address.displayName)
			form.code = "K7QF"
			XCTAssertNil(form.linkProblem)
			model.sheet = nil
		}

		model.form = AppModel.Form(address: link, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.count == 1 }
		XCTAssertNil(model.sheet)
		model.sessions.forEach(model.close)
	}

	func testInvitationOfGuest() async throws {
		let server = try await startJoiningServer(), model = try makeModel()

		model.form = AppModel.Form(address: server.address.hostAndPort)
		model.connect()
		try await wait { model.sessions.first?.canRegister == true }
		model.open(try link("K7QF2MZX4RTB3WNA", to: server))

		let form = try await registration(model)

		XCTAssertTrue(form.guest === model.sessions[0])
		XCTAssertEqual(form.code, "K7QF 2MZX 4RTB 3WNA")
		XCTAssertFalse(model.isConnecting)
		model.sheet = nil
		model.sessions.forEach(model.close)
	}

	/// Whoever has an account on the server sees that, and can create another one.
	func testInvitationWithAccount() async throws {
		let server = try await startJoiningServer(), model = try makeModel(), link = try link("K7QF2MZX4RTB3WNA", to: server)

		func createAnother(_ login: String) async throws {
			let question = try XCTUnwrap(model.alerts.accountQuestion)

			XCTAssertEqual(question.login, login)
			XCTAssertEqual(question.address, server.address)
			XCTAssertTrue(question.message.hasSuffix("\n\nAddress: \(server.address.displayName)"), question.message)
			XCTAssertEqual(model.form.address, server.address.displayName)
			XCTAssertNil(model.sheet)
			XCTAssertFalse(model.isConnecting)
			model.alerts.dismiss()
			question.create()

			let form = try await registration(model)

			XCTAssertNil(form.guest)
			XCTAssertEqual(form.code, "K7QF 2MZX 4RTB 3WNA")
			model.sheet = nil
		}

		let bookmark = Bookmark(name: "Harbor", address: server.address, login: "alex")

		model.settings.bookmarks = [Bookmark(name: "Guest", address: server.address, login: ""), bookmark]
		model.open(link)
		XCTAssertEqual(model.page, .bookmark(bookmark.id))
		try await createAnother("alex")

		// Somebody who waits for an account has none yet.
		model.settings.applications = ["alex@\(server.address.key)": .now]
		model.open(link)
		XCTAssertNil(model.alerts.accountQuestion)
		_ = try await registration(model)
		model.sheet = nil

		(model.settings.bookmarks, model.settings.applications) = ([], [:])
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { model.sessions.first?.ownPerson != nil }
		model.show(.start)
		model.open(link)
		XCTAssertEqual(model.page, .session(model.sessions[0].id, .chat))
		try await createAnother("admin")
		model.sessions.forEach(model.close)
	}

	func testInvitationToOtherServers() async throws {
		let code = "K7QF2MZX4RTB3WNA"

		// One where nobody can create an account, and one that doesn't know accounts. The code is of no use there.
		for server in [try await startJoiningServer(.off), try await startServer(.wired)] {
			let model = try makeModel()

			model.open(try link(code, to: server))
			try await wait { model.alerts.failure != nil }
			XCTAssertEqual(model.alerts.failure?.title, "No New Accounts")
			XCTAssertNil(model.sheet)
			XCTAssertEqual(model.form.address, server.address.displayName)
		}

		// One where nobody needs a code.
		let server = try await startJoiningServer(.open), model = try makeModel()

		model.open(try link(code, to: server))

		let form = try await registration(model)

		XCTAssertEqual(form.mode, .open)
		fill(form, login: "zoe", code: form.code)
		model.register(form)
		try await wait { model.sessions.count == 1 }
		model.sessions.forEach(model.close)
	}

	/// The user can try it again as long as the server has not answered.
	func testInvitationWithoutAnswer() async throws {
		let model = try makeModel(), link = "wired://127.0.0.1:1/?invite=K7QF2MZX4RTB3WNA"

		model.open(try XCTUnwrap(URL(string: link)))
		try await wait { model.alerts.failure != nil }
		XCTAssertEqual(model.form.address, link)
	}

	/// A name that looks like another one is shown in both forms, and only the encoded one gets into the form.
	func testAmbiguousLinks() throws {
		let model = try makeModel(), address = ServerAddress(host: "hаrbor.example.com")
		let question = AlertQueue.AccountQuestion(login: "alex", serverName: "Harbor", address: address) {}

		XCTAssertTrue(question.message.contains("hаrbor.example.com (xn--hrbor-4ve.example.com)\n\nThe address has letters"), question.message)
		model.open(try XCTUnwrap(URL(string: "wired://hаrbor.example.com/")))
		XCTAssertEqual(model.form.address, "xn--hrbor-4ve.example.com")
		XCTAssertEqual(ServerAddress(model.form.address), address)
	}

	func testInvitationWithOtherCertificate() async throws {
		let server = try await startJoiningServer(), model = try makeModel()

		try await certificates.add([server.address: "00"])
		model.open(try link("K7QF2MZX4RTB3WNA", to: server))
		try await wait { model.alerts.certificateQuestion != nil }
		XCTAssertNil(model.sheet)

		let question = try XCTUnwrap(model.alerts.certificateQuestion)

		model.alerts.dismiss()
		question.accept()

		let form = try await registration(model)

		XCTAssertEqual(form.code, "K7QF 2MZX 4RTB 3WNA")
	}

	/// The first start asks for the old settings, and what the user has open is not replaced.
	func testInvitationAtStart() async throws {
		let server = try await startJoiningServer()
		let model = AppModel(settings: Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: applicationID))), certificates: certificates, passwords: passwords, connectsAtStart: true)

		model.sheet = .newTracker(address: "")
		model.open(try link("K7QF2MZX4RTB3WNA", to: server))
		await model.connectAtStart()

		guard case .newTracker = model.sheet else { return XCTFail("another sheet") }

		XCTAssertFalse(model.isConnecting)
		model.sheet = nil
		try await wait { model.isConnecting || model.sheet != nil }

		let form = try await registration(model)

		XCTAssertEqual(form.code, "K7QF 2MZX 4RTB 3WNA")
	}

	/// One text for each code that is still known, without the address of the test, which others can't use.
	func testInvitationText() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server), codes = admin.codes
		let (created, _) = await codes.create(count: 2, validFor: nil, note: "")

		try await wait { codes.list.count == 2 && !codes.isLoading }

		let texts = codes.invitations(with: codes.list).components(separatedBy: "\n\n--------------------\n\n")

		XCTAssertEqual(texts.count, 2)

		for (text, code) in zip(texts, created.reversed()) {
			XCTAssertTrue(text.hasPrefix("You are invited to the server “Test Server”."), text)
			XCTAssertTrue(text.contains("[address of the server]\nInvitation code: \(InvitationCode.grouped(try XCTUnwrap(code.code)))\n"), text)
		}

		XCTAssertTrue(codes.hasLocalAddress)

		let other = try await logInAdmin(to: server)

		other.codes.load()
		try await wait { other.codes.list.count == 2 }
		XCTAssertEqual(other.codes.invitations(with: other.codes.list), "")
	}

	// MARK: - Codes

	func testInvitationCodes() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)
		let codes = admin.codes

		XCTAssertTrue(admin.has(.codes) && codes.canCreate)

		let (created, error) = await codes.create(count: 2, validFor: .seconds(24 * 3600), note: "for Zoe")

		XCTAssertNil(error)
		XCTAssertEqual(Set(created.compactMap(\.code)).count, 2)
		XCTAssertEqual(created.map(\.note), ["for Zoe", "for Zoe"])
		XCTAssertEqual(created[0].expires.timeIntervalSinceNow, 24 * 3600, accuracy: 60)
		try await wait { codes.list.count == 2 && !codes.isLoading }
		XCTAssertEqual(codes.list.map(\.id), created.map(\.id).reversed())
		// The server doesn't repeat them, but they are known as long as the session lasts.
		XCTAssertEqual(codes.list.compactMap(\.code), [])
		XCTAssertEqual(codes.secret(of: codes.list[1]), created[0].code)

		codes.selection = [created[0].id]
		XCTAssertTrue(codes.canDelete(codes.selectedCodes))
		codes.delete(codes.selectedCodes)
		try await wait { codes.list.count == 1 }
		XCTAssertEqual(codes.selection, [])

		// Others only see their own, and only with the right.
		try await createAccount("helper", in: admin.accounts) {
			$0.set(.invite, to: .given)
			$0.set(\.getUserInfo, to: true)
			$0.set(\.download, to: true)
		}

		let helper = try await logIn("Helper", to: server, login: "helper", password: "lighthouse")

		try await wait { helper.canSeeCodes }
		helper.codes.load()
		try await wait { !helper.codes.isLoading }
		XCTAssertEqual(helper.codes.list, [])
		XCTAssertFalse(helper.codes.canDelete(codes.list))
		_ = try await createCode(helper, note: "from the helper")
		try await wait { helper.codes.list.map(\.creator) == ["helper"] }
		XCTAssertTrue(helper.codes.canDelete(helper.codes.list))

		try await server.order("off")
		try await wait { !codes.canCreate && !helper.codes.canCreate }
		XCTAssertTrue(codes.canList)
		XCTAssertEqual([codes.obstacle, helper.codes.obstacle], [.registrationIsOff, .registrationIsOff])

		let editor = try await edit(user("helper"), in: admin.accounts)

		editor.set(.invite, to: .denied)
		admin.accounts.save()
		try await wait { !helper.has(.codes) }
		XCTAssertEqual(helper.codes.list, [])

		// They come back with the right.
		try await wait { !admin.accounts.isSaving && admin.accounts.editor?.hasChanges == false }
		try await edit(user("helper"), in: admin.accounts).set(.invite, to: .given)
		admin.accounts.save()
		try await wait { helper.codes.list.count == 1 }
	}

	/// Whoever creates many codes gets those that the server still allows, and is told what is in the way.
	func testTooManyCodes() async throws {
		let server = try await startJoiningServer()
		var admin = try await logInAdmin(to: server)

		for _ in 0..<4 {
			let (codes, error) = await admin.codes.create(count: InvitationCodes.maximumNewCodes, validFor: nil, note: "")

			XCTAssertNil(error)
			XCTAssertEqual(codes.count, InvitationCodes.maximumNewCodes)
		}

		_ = await admin.codes.create(count: 15, validFor: nil, note: "")

		let (rest, limit) = await admin.codes.create(count: 10, validFor: nil, note: "")

		XCTAssertEqual(rest.count, 5)
		XCTAssertEqual((limit as? ServerError)?.code, .tooManyRequests)
		XCTAssertTrue(InvitationCodes.explain(try XCTUnwrap(limit), isPartial: true).contains("Please wait: "))
		try await wait { admin.codes.list.count == 100 && !admin.codes.isLoading }

		// On another day, there are still too many of them.
		admin.close()
		try await server.order("forget")
		admin = try await logInAdmin(to: server)

		let (none, error) = await admin.codes.create(count: 1, validFor: nil, note: "")

		XCTAssertEqual(none, [])
		XCTAssertEqual(InvitationCodes.explain(try XCTUnwrap(error)), "You have too many valid codes. Delete some that nobody needs any more.")
	}

	/// Whoever has less than the new accounts would get can't invite anybody.
	func testInviterWithFewerRights() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("helper", in: admin.accounts) { $0.set(.invite, to: .given) }

		let helper = try await logIn("Helper", to: server, login: "helper", password: "lighthouse")

		try await wait { helper.codes.canCreate }

		let (codes, error) = await helper.codes.create(count: 1, validFor: nil, note: "")

		XCTAssertEqual(codes, [])
		XCTAssertEqual(InvitationCodes.explain(try XCTUnwrap(error)), "New accounts would have more rights than you, so you can't create codes.")

		let editor = try await edit(user("helper"), in: admin.accounts)

		editor.set(\.getUserInfo, to: true)
		editor.set(\.download, to: true)
		admin.accounts.save()
		try await wait { helper.privileges.download }

		let code = try await createCode(helper)

		XCTAssertNotNil(InvitationCode.normalized(code))
	}

	/// The dates are those of the clock of the server.
	func testExpiryByClockOfServer() async throws {
		let server = try await startServer(.scripted)
		let model = try makeModel()
		let time = Date.now.addingTimeInterval(-10 * 24 * 3600)
		var expires: String?
		let answers = server.answer(agreement: "x1 draft=1 account=1 rights=1",
			parameters: "protocol=1.2 command=262144 text=65536 register=invite time=\(time.protocolString)") { command in
			if command.hasPrefix("CREATECODE") {
				expires = command.split(separator: "expires=").last.map(String.init)
			}

			return []
		}

		defer { answers.cancel() }

		model.form.address = server.address.hostAndPort
		model.connect()
		try await wait { model.sessions.first?.privileges.createAccounts == true }
		_ = await model.sessions[0].codes.create(count: 1, validFor: .seconds(24 * 3600), note: "")

		let date = try Date(try XCTUnwrap(expires), strategy: .iso8601)

		XCTAssertEqual(date.timeIntervalSince(time), 24 * 3600, accuracy: 30)
		model.close(model.sessions[0])
	}

	// MARK: - Password

	func testChangePassword() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("zoe", in: admin.accounts)

		let model = try makeModel()
		let bookmarks = [
			Bookmark(name: "Saved", address: server.address, login: "zoe"),
			Bookmark(name: "Asks", address: server.address, login: "zoe"),
			Bookmark(name: "Other", address: server.address, login: "admin"),
		]

		model.settings.bookmarks = bookmarks
		try await passwords.setPassword("lighthouse", for: bookmarks[0])
		try await passwords.setPassword("secret", for: bookmarks[2])
		model.connect(to: bookmarks[0])
		try await wait { model.sessions.first?.canChangePassword == true }

		let session = model.sessions[0]
		let second = try await logIn("Zoe", to: server, login: "zoe", password: "lighthouse")

		do {
			try await session.changePassword(from: "wrong", to: "new lighthouse")
			XCTFail("changed with a wrong password")
		} catch {
			XCTAssertEqual(PasswordProblem.explain(error), "The old password is wrong.")
		}

		XCTAssertEqual(session.credentials.password, "lighthouse")
		try await session.changePassword(from: "lighthouse", to: "new lighthouse")
		try await wait { self.passwords.passwords[bookmarks[0].id] == "new lighthouse" }
		XCTAssertNil(passwords.passwords[bookmarks[1].id])
		XCTAssertEqual(passwords.passwords[bookmarks[2].id], "secret")

		// Other sessions stay, and the new password is the one for the next login.
		XCTAssertTrue(second.isConnected)
		_ = try await logIn("Zoe 2", to: server, login: "zoe", password: "new lighthouse")

		do {
			_ = try await logIn("Zoe 3", to: server, login: "zoe", password: "lighthouse")
			XCTFail("the old password still works")
		} catch {
			XCTAssertEqual((error as? ServerError)?.code, .loginFailed)
		}

		let guest = try await logIn("Guest", to: server)

		try await wait { guest.ownPerson?.isMember == false }
		XCTAssertFalse(guest.canChangePassword)

		// Another way is to edit the account, also one with which this client is logged in as somebody else.
		model.connect(to: bookmarks[2])
		try await wait { model.sessions.count == 2 && model.sessions[1].has(.accounts) }

		let own = model.sessions[1]

		for (name, password) in [("zoe", "third"), ("admin", "own")] {
			let editor = try await edit(user(name), in: own.accounts)

			editor.passwordChange = .new(password)
			own.accounts.save()
			try await wait { !own.accounts.isSaving }
		}

		try await wait { self.passwords.passwords[bookmarks[0].id] == "third" && self.passwords.passwords[bookmarks[2].id] == "own" }
		XCTAssertNil(passwords.passwords[bookmarks[1].id])
		XCTAssertEqual([session, own].map(\.credentials.password), ["third", "own"])

		// An account that this client doesn't use at the moment is none of its business.
		model.close(session)

		let editor = try await edit(user("zoe"), in: own.accounts)

		editor.passwordChange = .new("fourth")
		own.accounts.save()
		try await wait { !own.accounts.isSaving }
		model.close(own)
		XCTAssertEqual(passwords.passwords[bookmarks[0].id], "third")
	}

	// MARK: - Pages

	func testPages() async throws {
		let server = try await startJoiningServer()
		let guest = try await logIn("Zoe", to: server)

		try await wait { guest.canPage }
		XCTAssertFalse(guest.has(.pages))

		// Nobody is there.
		let first = try await guest.page("The printer is on fire.")

		XCTAssertEqual(first, PageDelivery(isStored: true, isActive: false))

		let admin = try await logInAdmin(to: server)
		var reports: [String] = []

		try await wait { admin.has(.pages) && admin.pages.list.count == 1 && !admin.pages.isLoading }
		XCTAssertEqual(admin.pages.list[0].text, "The printer is on fire.")
		XCTAssertEqual(admin.pages.list[0].nick, "Zoe")
		XCTAssertEqual(admin.pages.list[0].isMember, false)
		XCTAssertEqual(admin.pages.unreadCount, 1)
		XCTAssertEqual(admin.unreadCount, 1)
		admin.report = { kind, text, page in reports.append("\(kind) \(page): \(text)") }

		// Now somebody is. It comes as a message, also from a user who is ignored, and is in the list at once.
		let sender = try XCTUnwrap(admin.publicChat.people.first { $0.nick == "Zoe" })

		settings["Alex"]?.ignore(sender)

		let second = try await guest.page("Please help.")

		XCTAssertEqual(second, PageDelivery(isStored: true, isActive: true))
		try await wait { admin.messages.conversations.first?.messages.last?.isPage == true }
		XCTAssertEqual(admin.messages.conversations[0].messages.last?.text.string, "Please help.")
		XCTAssertEqual(reports, ["page pages: Zoe: Please help."])

		let live = admin.pages.list

		XCTAssertEqual(live.map(\.text), ["Please help.", "The printer is on fire."])

		// It is the same that the server has, and counted once.
		admin.pages.load()
		try await wait { !admin.pages.isLoading }
		XCTAssertEqual(admin.pages.list.map(\.id), live.map(\.id))
		XCTAssertEqual(admin.pages.list.map(\.isMember), [false, false])
		XCTAssertEqual(reports.count, 1)
		XCTAssertEqual([admin.pages.unreadCount, admin.messages.unreadCount, admin.unreadCount], [2, 0, 2])

		// Whoever reads the message has seen the page.
		admin.messages.selection = admin.messages.conversations[0].id
		admin.shownPage = .messages
		XCTAssertEqual(admin.pages.list.map(admin.pages.isUnread), [false, true])
		admin.shownPage = .pages
		XCTAssertEqual(admin.unreadCount, 0)
		admin.close()
		try await wait { !guest.publicChat.people.contains { $0.nick == "Alex" } }
		_ = try await guest.page("Is anybody there?")

		// Only this one is new after the next start.
		let next = try await logInAdmin(to: server)

		try await wait { next.pages.list.count == 3 }
		XCTAssertEqual(next.pages.list.map(next.pages.isUnread), [true, false, false])
		try await deletePages(of: next, guest: guest)
	}

	private func deletePages(of admin: Session, guest: Session) async throws {
		admin.pages.delete(admin.pages.list)
		try await wait { admin.pages.list.isEmpty }
		XCTAssertEqual(admin.pages.unreadCount, 0)

		// Three in an hour are enough.
		do {
			_ = try await guest.page("And again.")
			XCTFail("too many pages")
		} catch {
			XCTAssertEqual((error as? ServerError)?.code, .tooManyRequests)
			XCTAssertTrue(StoredPages.explain(error).hasPrefix("The server received too many requests. Please wait: "), StoredPages.explain(error))
		}

		XCTAssertEqual(StoredPages.explain(ServerError(code: .tooManyRequests, text: "")), "Nobody is there, and too many pages are already waiting for an answer.")
	}

	/// All who run the server share the list, and whoever deletes a page does it for the others, too.
	func testPageForSeveral() async throws {
		let server = try await startJoiningServer()
		let (admin, other) = (try await logInAdmin(to: server), try await logInAdmin(to: server))
		let guest = try await logIn("Zoe", to: server)

		try await wait { guest.canPage && [admin, other].allSatisfy { $0.has(.pages) && !$0.pages.isLoading } }
		_ = try await guest.page("Help")
		try await wait { admin.pages.list.count == 1 && other.pages.list.count == 1 }
		XCTAssertEqual(admin.pages.list.map(\.id), other.pages.list.map(\.id))

		let page = admin.pages.list

		admin.pages.delete(page)
		try await wait { admin.pages.list.isEmpty && !admin.pages.isLoading }

		// It is gone already, which is no error.
		other.pages.delete(page)
		try await wait { other.pages.list.isEmpty }
		XCTAssertNil(alerts.failure)
	}

	/// Pages that arrive before the list, are in it already, or have the number of another one from before the server has lost its data.
	func testPagesBesideList() async throws {
		let server = try await startServer(.scripted)
		let old = "380 4|2026-12-24T12:00:00+00:00|Zoe|guest|old|member=0", new = "380 5|2026-12-24T12:00:01+00:00|Zoe|guest|new|member=0"
		let live = "305 8|new|time=2026-12-24T12:00:01+00:00|page=1|id=5"
		var store = "A", lists = [[], [live, old, new], ["380 5|2026-12-25T12:00:00+00:00|Mira|guest|other|member=0"]]
		let work = server.answer(agreement: "x1 draft=1 entries=1 change=1 page=1", parameters: "protocol=1.2 command=262144 text=65536 store=\(store)") { command in
			command == "PAGES" ? lists.removeFirst() : []
		}

		defer { work.cancel() }

		let session = try await logIn("Alex", to: server)
		var reports: [String] = []

		try await wait { session.has(.pages) && !session.pages.isLoading }
		session.report = { kind, text, _ in reports.append("\(kind): \(text)") }
		try server.send("302 1|8|0|0|0|Zoe|guest|127.0.0.1|||")
		try server.send("305 8|Hello")
		try await wait { session.messages.conversations.count == 1 }
		session.messages.selection = session.messages.conversations[0].id
		session.shownPage = .messages
		reports = []

		// Reading the new one doesn't say anything about the old one, which is not known yet.
		session.pages.load()
		try await wait { session.pages.list.map(\.id) == [5, 4] && !session.pages.isLoading }
		XCTAssertEqual(session.pages.list.map(session.pages.isUnread), [false, true])
		XCTAssertEqual(reports, ["page: Zoe: new", "page: Zoe: old"])

		// The message of a page that is in the list.
		try server.send(live)
		try await session.perform([.ping])
		XCTAssertEqual(session.pages.list.count, 2)
		XCTAssertEqual(reports.count, 2)

		store = "B"
		session.shownPage = .chat
		try server.closeConnection()
		try await wait { !session.isConnected }
		session.reconnect()
		try await wait { session.pages.list.map(\.text) == ["other"] }
		session.shownPage = .messages
		XCTAssertEqual(session.pages.unreadCount, 1)
	}

	/// Whoever is idle gets a page at once and only hears about it once. Getting it doesn't make anybody active.
	func testPageForIdleUser() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await wait { admin.has(.pages) && !admin.pages.isLoading }

		var kinds: [EventKind] = []

		admin.report = { kind, _, _ in kinds.append(kind) }

		let guest = try await logIn("Zoe", to: server)

		try await createAccount("helper", in: admin.accounts)

		let helper = try await logIn("Helper", to: server, login: "helper", password: "lighthouse")

		try await server.order("idle Alex")
		try await server.order("idle Helper")
		try await wait { guest.canPage && admin.ownPerson?.isIdle == true && helper.ownPerson?.isIdle == true }

		for text in ["The printer is on fire.", "Now the desk is, too."] {
			let delivery = try await guest.page(text)

			XCTAssertEqual(delivery, PageDelivery(isStored: true, isActive: false))
			try await wait { admin.pages.list.first?.text == text }
		}

		XCTAssertEqual(admin.ownPerson?.isIdle, true)

		// Whoever comes back loads the list, which has the same.
		admin.submit("I am here", in: admin.publicChat)
		try await wait { admin.ownPerson?.isIdle == false && !admin.pages.isLoading }
		XCTAssertEqual(admin.pages.list.count, 2)
		XCTAssertEqual([admin.pages.unreadCount, admin.messages.unreadCount], [2, 0])
		XCTAssertEqual(kinds.filter { $0 == .page }, [.page, .page])

		// Nor does getting the right.
		let editor = try await edit(user("helper"), in: admin.accounts)

		editor.set(.answerPages, to: .given)
		admin.accounts.save()
		try await wait { helper.has(.pages) }
		try await helper.perform([.ping])
		XCTAssertEqual(helper.ownPerson?.isIdle, true)
		XCTAssertEqual(helper.pages.list, [])
		helper.submit("Me, too", in: helper.publicChat)
		try await wait { helper.pages.list.count == 2 }
	}

	// MARK: - Rights

	/// What a session can do follows the rights, also while it is connected.
	func testRightsOfSession() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("zoe", in: admin.accounts)

		let zoe = try await logIn("Zoe", to: server, login: "zoe", password: "lighthouse")

		try await wait { zoe.canPage && zoe.canChangePassword }
		XCTAssertFalse(zoe.has(.codes) || zoe.has(.pages) || zoe.has(.moderate))

		var editor = try await edit(user("zoe"), in: admin.accounts)

		editor.set(.pageSysop, to: .denied)
		editor.set(.changePassword, to: .denied)
		editor.set(.answerPages, to: .given)
		editor.set(.invite, to: .given)
		editor.set(.moderate, to: .given)
		XCTAssertTrue(admin.accounts.canSave)
		admin.accounts.save()
		try await wait { zoe.has(.pages) && zoe.has(.codes) && zoe.has(.moderate) }
		XCTAssertFalse(zoe.canPage || zoe.canChangePassword)
		try await wait { !admin.accounts.isSaving && admin.accounts.editor?.hasChanges == false }

		// They follow the privileges again.
		editor = try await edit(user("zoe"), in: admin.accounts)
		XCTAssertEqual(editor.setting(of: .answerPages), .given)
		XCTAssertEqual(editor.setting(of: .readLatest), .derived)
		editor.set(.answerPages, to: .derived)
		XCTAssertFalse(editor.gives(.answerPages, with: admin.power))
		editor.set(\.kickUsers, to: true)
		XCTAssertTrue(editor.gives(.answerPages, with: admin.power))
		editor.set(\.kickUsers, to: false)
		admin.accounts.save()
		try await wait { !zoe.has(.pages) }
		XCTAssertTrue(zoe.has(.codes))
	}

	/// What the menus offer follows the session, also if the server sends the list of users last.
	func testMenusOfNewSession() async throws {
		@MainActor
		final class Follower {
			private(set) var value = false

			func follow(_ condition: @escaping @MainActor () -> Bool) {
				value = withObservationTracking(condition) {
					Task { @MainActor in self.follow(condition) }
				}
			}
		}

		let server = try await startJoiningServer()
		let model = try makeModel()
		let canRegister = Follower(), canChangePassword = Follower()

		canRegister.follow { model.sessions.first?.canRegister == true }
		canChangePassword.follow { model.sessions.last?.canChangePassword == true }
		model.form = AppModel.Form(address: server.address.hostAndPort)
		model.connect()
		try await wait { canRegister.value }
		model.form = AppModel.Form(address: server.address.hostAndPort, login: "admin", password: "secret")
		model.connect()
		try await wait { canChangePassword.value }
		model.sessions.forEach(model.disconnect)
	}

	/// In a group, only its rights count.
	func testRightsOfGroup() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)
		let group = AccountID(kind: .group, name: "newcomers")
		var editor = try await edit(group, in: admin.accounts)

		XCTAssertTrue(editor.gives(.readHistory, with: admin.power))
		editor.set(.invite, to: .given)
		admin.accounts.save()
		try await wait { !admin.accounts.isSaving && admin.accounts.editor?.hasChanges == false }

		admin.accounts.go(to: .create)
		editor = try XCTUnwrap(admin.accounts.editor)
		editor.id = user("zoe")
		editor.group = "newcomers"
		XCTAssertNil(editor.results(in: .invite, with: admin.power))
		admin.accounts.readGroup()
		try await wait { editor.groupRights != nil }
		XCTAssertEqual(editor.results(in: .invite, with: admin.power), true)
		XCTAssertFalse(editor.gives(.invite, with: admin.power))
		// Without a password this is a guest.
		XCTAssertEqual(editor.results(in: .readHistory, with: admin.power), false)
		editor.passwordChange = .new("lighthouse")
		XCTAssertEqual(editor.results(in: .readHistory, with: admin.power), true)
		admin.accounts.save()
		try await wait { !admin.accounts.isSaving && admin.accounts.editor?.isNew == false }

		let zoe = try await logIn("Zoe", to: server, login: "zoe", password: "lighthouse")

		try await wait { zoe.canSeeCodes }

		// Outside of the group, the account has rights of its own.
		editor = try await edit(user("zoe"), in: admin.accounts)
		XCTAssertEqual(editor.original?.group, "newcomers")
		editor.group = ""
		editor.set(.answerPages, to: .given)
		admin.accounts.save()
		try await wait { !zoe.canSeeCodes && zoe.has(.pages) }
		XCTAssertTrue(zoe.isConnected)
	}

	/// Nobody can hand out what they don't have, and the editor says so before the server refuses it.
	func testLimitedAdministrator() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("helper", in: admin.accounts) {
			$0.set(\.createAccounts, to: true)
			$0.set(\.editAccounts, to: true)
			$0.set(.manageBoards, to: .denied)
			$0.set(.invite, to: .denied)
		}
		try await createAccount("zoe", in: admin.accounts) { $0.set(.pageSysop, to: .denied) }
		try await createAccount("mira", in: admin.accounts) { $0.set(.answerPages, to: .given) }

		let helper = try await logIn("Helper", to: server, login: "helper", password: "lighthouse")
		let accounts = helper.accounts

		try await wait { helper.canManageAccounts && helper.has(.approveAccounts) }

		var editor = try await edit(user("zoe"), in: accounts)
		let power = helper.power

		XCTAssertNil(accounts.obstacle)
		XCTAssertFalse(power.canGive(.answerPages))
		XCTAssertFalse(editor.canChoose(.given, for: .answerPages, with: power))
		XCTAssertTrue(editor.canChoose(.denied, for: .answerPages, with: power))
		XCTAssertTrue(editor.canChoose(.derived, for: .answerPages, with: power))
		XCTAssertTrue(editor.canChoose(.given, for: .pageSysop, with: power))

		// A right that would follow from a new privilege isn't given.
		editor.set(\.editAccounts, to: true)
		XCTAssertFalse(editor.gives(.manageBoards, with: power))
		XCTAssertNil(accounts.obstacle)
		editor.set(.pageSysop, to: .given)
		accounts.save()
		try await wait { !accounts.isSaving && accounts.editor?.hasChanges == false }
		XCTAssertNil(alerts.failure)
		editor = try await edit(user("zoe"), in: accounts)
		XCTAssertEqual(editor.setting(of: .manageBoards), .denied)
		XCTAssertEqual(editor.setting(of: .pageSysop), .given)

		// This account has more than the helper, whatever is changed in it.
		editor = try await edit(user("mira"), in: accounts)
		XCTAssertEqual(accounts.obstacle, .rights([.answerPages]))
		editor.set(.pageSysop, to: .denied)
		XCTAssertFalse(accounts.canSave)
		editor.set(.answerPages, to: .denied)
		XCTAssertNil(accounts.obstacle)
		XCTAssertTrue(accounts.canSave)
		accounts.discard(andGoTo: .select([user("admin")]))
		editor = try await edit(user("admin"), in: accounts)
		XCTAssertEqual(accounts.obstacle, .privileges)

		// The server does refuse it.
		do {
			var account = try XCTUnwrap(editor.original)

			account.id = user("mira")
			account.privileges = Privileges()
			try await helper.perform([.editUser(account.user, rights: [.answerPages: .given])])
			XCTFail("the server gives more than it should")
		} catch {
			XCTAssertEqual((error as? ServerError)?.code, .permissionDenied)
		}
	}

	/// The limits of an account count as well.
	func testLimitedAdministratorWithLimit() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("helper", in: admin.accounts) {
			$0.set(\.editAccounts, to: true)
			$0.set(\.getUserInfo, to: true)
			$0.set(\.download, to: true)
			$0.downloadLimit = "10"
		}
		try await createAccount("zoe", in: admin.accounts)

		let helper = try await logIn("Helper", to: server, login: "helper", password: "lighthouse")

		try await wait { helper.canManageAccounts }

		let editor = try await edit(user("zoe"), in: helper.accounts)

		for (limit, obstacle) in [("", .limits), ("11", .limits), ("10", nil)] as [(String, AccountEditor.Obstacle?)] {
			editor.downloadLimit = limit
			XCTAssertEqual(helper.accounts.obstacle, obstacle)

			do {
				try await helper.perform([.editUser(try XCTUnwrap(editor.result).user, rights: [:])])
				XCTAssertNil(obstacle)
			} catch {
				XCTAssertEqual((error as? ServerError)?.code, .permissionDenied)
				XCTAssertNotNil(obstacle)
			}
		}

		editor.group = "newcomers"
		helper.accounts.readGroup()
		try await wait { helper.accounts.obstacle == .group }
	}

	/// A guest has less in a group than a member, and a member who is online stays one without a password.
	func testLimitedAdministratorAndMembers() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("helper", in: admin.accounts) {
			$0.set(\.createAccounts, to: true)
			$0.set(\.editAccounts, to: true)
			$0.set(\.getUserInfo, to: true)
			$0.set(\.download, to: true)
			$0.set(.readHistory, to: .denied)
		}
		try await createAccount("mira", in: admin.accounts) {
			$0.passwordChange = .unchanged
			$0.group = "newcomers"
		}
		try await createAccount("zoe", in: admin.accounts)

		let helper = try await logIn("Helper", to: server, login: "helper", password: "lighthouse")
		let accounts = helper.accounts

		try await wait { helper.canManageAccounts && !helper.has(.readHistory) }

		// The group only gives this right to members, and this is a guest.
		var editor = try await edit(user("mira"), in: accounts)

		XCTAssertNil(accounts.obstacle)
		editor.set(\.getUserInfo, to: true)
		accounts.save()
		try await wait { !accounts.isSaving && accounts.editor?.hasChanges == false }
		XCTAssertNil(alerts.failure)
		editor = try await edit(user("mira"), in: accounts)
		editor.passwordChange = .new("lighthouse")
		XCTAssertEqual(accounts.obstacle, .group)

		accounts.discard(andGoTo: .select([user("zoe")]))
		editor = try await edit(user("zoe"), in: accounts)
		XCTAssertEqual(accounts.obstacle, .rights([.readHistory]))
		editor.passwordChange = .removed
		XCTAssertNil(accounts.obstacle)

		let zoe = try await logIn("Zoe", to: server, login: "zoe", password: "lighthouse")

		try await wait { accounts.obstacle == .rights([.readHistory]) }

		do {
			try await helper.perform([.editUser(try XCTUnwrap(editor.result).user, rights: [:])])
			XCTFail("the server lets the member keep more than it should")
		} catch {
			XCTAssertEqual((error as? ServerError)?.code, .permissionDenied)
		}

		zoe.close()
		try await wait { accounts.obstacle == nil }
		accounts.save()
		try await wait { !accounts.isSaving && accounts.editor?.hadPassword == false }
		XCTAssertNil(alerts.failure)
	}

	/// Others can change rights at the same time, as only the own changes are sent.
	func testRightsChangedByOthers() async throws {
		let server = try await startJoiningServer()
		let admin = try await logInAdmin(to: server)

		try await createAccount("zoe", in: admin.accounts)

		let editor = try await edit(user("zoe"), in: admin.accounts)
		let other = try await logIn("Sam", to: server, login: "admin")

		try await wait { other.canManageAccounts && other.canSeeCodes }

		var otherEditor = try await edit(user("zoe"), in: other.accounts)

		otherEditor.set(.invite, to: .given)
		other.accounts.save()
		try await wait { !other.accounts.isSaving && other.accounts.editor?.hasChanges == false }

		editor.set(.moderate, to: .given)
		admin.accounts.save()
		try await wait { !admin.accounts.isSaving && admin.accounts.editor?.hasChanges == false }
		XCTAssertNil(admin.accounts.question)

		let saved = try XCTUnwrap(admin.accounts.editor)

		XCTAssertEqual(saved.setting(of: .invite), .given)
		XCTAssertEqual(saved.setting(of: .moderate), .given)

		// Both change the same one.
		otherEditor = try await edit(user("admin"), in: other.accounts)
		otherEditor = try await edit(user("zoe"), in: other.accounts)
		otherEditor.set(.invite, to: .denied)
		other.accounts.save()
		try await wait { !other.accounts.isSaving && other.accounts.editor?.hasChanges == false }
		saved.set(.invite, to: .derived)
		admin.accounts.save()
		try await wait { admin.accounts.question != nil }

		guard case .conflict(let current) = admin.accounts.question else { return XCTFail("no question") }

		XCTAssertEqual(current.rights?.settings[.invite], false)
	}
}

/// The same with the script that other tests use for what the server doesn't know yet, so that both behave the same.
final class SimulatedJoiningTests: JoiningTests {
	override class var serverVersion: TestServer.Version { .simulated }
}
