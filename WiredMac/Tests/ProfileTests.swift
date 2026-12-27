import AppKit
import XCTest

@testable import WiredMacKit

/// Profiles of members and the last logins, with a server for Wired 1.2.
class ProfileTests: ServerTestCase {
	fileprivate func logInAdmin(to server: TestServer) async throws -> Session {
		let admin = try await logIn("Alex", to: server, login: "admin")

		try await wait { admin.canSeeConnects && admin.connects.canList }

		return admin
	}

	fileprivate func createMember(_ admin: Session, _ change: (AccountEditor) -> Void = { _ in }) async throws {
		admin.accounts.go(to: .create)

		let editor = try XCTUnwrap(admin.accounts.editor)

		editor.id = AccountID(kind: .user, name: "mira")
		editor.passwordChange = .new("secret")
		change(editor)
		admin.accounts.save()
		try await wait { admin.accounts.editor?.isNew == false }
	}

	private func logInMember(to server: TestServer) async throws -> Session {
		let member = try await logIn("Mira", to: server, login: "mira")

		try await wait { member.rights != nil }

		return member
	}

	/// A picture of one color as the user could choose it.
	private func makePicture(_ size: Int) throws -> URL {
		let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
			isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
		let url = try makeFolder("Pictures").appending(path: "\(size).png")

		try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)

		return url
	}

	private func error(of action: () async throws -> Void) async -> ServerError.Code? {
		do {
			try await action()

			return nil
		} catch {
			return (error as? ServerError)?.code
		}
	}

	// MARK: - Profiles

	func testProfile() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let mira = try await logInMember(to: server), guest = try await logIn("Noor", to: server)

		XCTAssertTrue(mira.canEditProfile)
		XCTAssertFalse(guest.canEditProfile)
		XCTAssertTrue(guest.hasProfile(isMember: true))
		XCTAssertFalse(guest.hasProfile(isMember: false))

		var empty = MemberProfile(login: "mira")
		let first = try await admin.profile(of: "mira")

		// The simulated server doesn't know since when.
		empty.since = first.since
		XCTAssertEqual(first, empty)
		empty.isHidden = false

		let own = try await mira.profile(of: "mira")

		XCTAssertEqual(own, empty)

		// Only what has changed is sent, and the rest stays.
		var draft = ProfileDraft(own)
		let picture = await Icon.profileData(from: try makePicture(900), maximumBytes: 48 * 1024)

		XCTAssertEqual(draft.changes(from: own, onlyHidden: false), ProfileChanges())
		draft.text = FormattedText(received: "I record harbors.\nMostly at night.", style: "bold:2,6")
		draft.image = try XCTUnwrap(picture)
		draft.links = [ProfileDraft.Link(name: "Recordings", address: "example.org/harbors"), ProfileDraft.Link(), ProfileDraft.Link(address: "wired://example.org/")]
		XCTAssertNil(draft.problem(in: mira))
		try await mira.perform([.setProfile(draft.changes(from: own, onlyHidden: false))])

		let changed = try await guest.profile(of: "mira")

		XCTAssertEqual(changed.text, draft.text)
		XCTAssertEqual(changed.image, picture)
		XCTAssertEqual(Icon.ofProfile(try XCTUnwrap(changed.image))?.image.width, 256)
		XCTAssertEqual(changed.links, [ProfileLink(name: "Recordings", address: try XCTUnwrap(LinkAddress("https://example.org/harbors"))),
			ProfileLink(name: "wired://example.org/", address: try XCTUnwrap(LinkAddress("wired://example.org/")))])
		XCTAssertNil(changed.isHidden)

		var next = ProfileDraft(changed)

		next.image = nil
		next.links = []
		XCTAssertEqual(next.changes(from: changed, onlyHidden: false), ProfileChanges(image: Data(), links: []))
		try await mira.perform([.setProfile(next.changes(from: changed, onlyHidden: false))])

		let last = try await guest.profile(of: "mira")

		XCTAssertEqual(last.text, draft.text)
		XCTAssertNil(last.image)
		XCTAssertEqual(last.links, [])

		// Guests and unknown accounts have none.
		for login in ["guest", "nobody"] {
			let error = await error { _ = try await admin.profile(of: login) }

			XCTAssertEqual(error, .notFound)
		}
	}

	/// When somebody was there says as much as the last logins, and needs the same right.
	func testSeen() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let mira = try await logInMember(to: server), guest = try await logIn("Noor", to: server)
		let online = try await admin.profile(of: "mira")

		XCTAssertNil(online.seen)
		mira.close()
		try await wait { !admin.publicChat.people.contains { $0.login == "mira" } }

		let gone = try await admin.profile(of: "mira"), forGuest = try await guest.profile(of: "mira")

		XCTAssertNotNil(gone.seen)
		XCTAssertNil(forGuest.seen)
		XCTAssertFalse(guest.canSeeConnects)
	}

	/// A text that was written with formatting can still be sent after the right to use it is gone.
	func testWithoutFormatting() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)

		try await createMember(admin) { $0.set(.styleText, to: .denied) }

		let mira = try await logInMember(to: server), own = try await mira.profile(of: "mira")
		var draft = ProfileDraft(own)

		XCTAssertFalse(mira.takesFormatting)
		draft.text = FormattedText(received: "I record harbors.", style: "bold:2,6")
		XCTAssertEqual(draft.changes(from: own, in: mira), ProfileChanges(text: "I record harbors."))
		try await mira.perform([.setProfile(draft.changes(from: own, in: mira))])

		let changed = try await mira.profile(of: "mira")

		XCTAssertEqual(changed.text, "I record harbors.")
	}

	/// Members without the right can still hide themselves.
	func testWithoutRight() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)

		try await createMember(admin) { $0.set(.editProfile, to: .denied) }

		let mira = try await logInMember(to: server)
		let own = try await mira.profile(of: "mira")
		var draft = ProfileDraft(own)

		XCTAssertFalse(mira.canEditProfile)
		draft.text = "Hello"
		draft.isHidden = true

		let error = await error { try await mira.perform([.setProfile(draft.changes(from: own, onlyHidden: false))]) }

		XCTAssertEqual(error, .permissionDenied)

		let changes = draft.changes(from: own, onlyHidden: true)

		XCTAssertEqual(changes, ProfileChanges(isHidden: true))
		try await mira.perform([.setProfile(changes)])

		let hidden = try await mira.profile(of: "mira")

		XCTAssertEqual(hidden.isHidden, true)
		XCTAssertTrue(hidden.text.isEmpty)
	}

	func testDraft() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)
		var draft = ProfileDraft(MemberProfile(login: "admin"))

		draft.links = [ProfileDraft.Link(name: "Mail", address: "mailto:mira@example.org")]
		XCTAssertNotNil(draft.problem(in: admin))
		draft.links = [ProfileDraft.Link(name: "Only a name")]
		XCTAssertNotNil(draft.problem(in: admin))
		draft.links = [ProfileDraft.Link(name: String(repeating: "ä", count: 101), address: "example.org")]
		XCTAssertNotNil(draft.problem(in: admin))
		draft.links = [ProfileDraft.Link(name: "  ", address: " ")]
		XCTAssertNil(draft.problem(in: admin))
		draft.text = FormattedText(String(repeating: "ä", count: 4097))
		XCTAssertNotNil(draft.problem(in: admin))
		draft.text = FormattedText(String(repeating: "ä", count: 4096))
		XCTAssertNil(draft.problem(in: admin))

		// Without a name, a long address gets one that the server takes. Spaces around a name don't count.
		draft.links = [ProfileDraft.Link(address: "https://example.org/" + String(repeating: "ä", count: 220)),
			ProfileDraft.Link(name: String(repeating: " ", count: 150) + String(repeating: "x", count: 200), address: "example.org")]
		XCTAssertNil(draft.problem(in: admin))
		try await admin.perform([.setProfile(draft.changes(from: MemberProfile(login: "admin"), onlyHidden: false))])

		let links = try await admin.profile(of: "admin").links

		XCTAssertEqual(links.count, 2)
		XCTAssertTrue(links[0].name.hasPrefix("https://example.org/"))
		XCTAssertEqual(links[1].name, String(repeating: "x", count: 200))
	}

	func testPicture() async throws {
		let small = await Icon.profileData(from: try makePicture(40), maximumBytes: 48 * 1024)
		let nothing = await Icon.profileData(from: try makePicture(300), maximumBytes: 10)
		let text = try makeFolder("Texts").appending(path: "a.png")

		XCTAssertEqual(Icon.ofProfile(try XCTUnwrap(small))?.image.width, 40)
		XCTAssertNil(nothing)
		try Data("no picture".utf8).write(to: text)

		let unreadable = await Icon.profileData(from: text, maximumBytes: 48 * 1024)

		XCTAssertNil(unreadable)
		XCTAssertNil(Icon.ofProfile(Data("no picture".utf8)))
	}

	// MARK: - Last connects

	func testConnects() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)

		try await createMember(admin)

		let mira = try await logInMember(to: server), guest = try await logIn("Noor", to: server)

		XCTAssertTrue(mira.has(.connects))
		XCTAssertFalse(guest.has(.connects))
		admin.connects.load()
		try await wait { !admin.connects.isLoading }

		// The latest is the first.
		XCTAssertEqual(admin.connects.list.map(\.connect.nick), ["Noor", "Mira", "Alex"])
		XCTAssertEqual(admin.connects.list.map(\.connect.login), ["guest", "mira", "admin"])
		XCTAssertEqual(admin.connects.list.map(\.connect.isMember), [false, true, true])
		XCTAssertEqual(admin.connects.list.map(\.id), [0, 1, 2])

		// The search looks at nicks and logins.
		admin.connects.searchText = " ADM "
		XCTAssertEqual(admin.connects.found.map(\.connect.nick), ["Alex"])
		admin.connects.searchText = "zoe"
		XCTAssertTrue(admin.connects.found.isEmpty)
		admin.connects.searchText = ""
		admin.connects.selection = 1
		XCTAssertEqual(admin.connects.selected?.login, "mira")

		// Whoever hides is not in the list at all.
		try await mira.perform([.setProfile(ProfileChanges(isHidden: true))])
		admin.connects.load()
		try await wait { !admin.connects.isLoading }
		XCTAssertEqual(admin.connects.list.map(\.connect.nick), ["Noor", "Alex"])
		XCTAssertNil(admin.connects.selection)

		// The right can go, and the list with it.
		mira.connects.load()
		try await wait { mira.connects.list.count == 2 }
		try XCTUnwrap(admin.accounts.editor).set(.readConnects, to: .denied)
		admin.accounts.save()
		try await wait { !mira.has(.connects) }
		XCTAssertTrue(mira.connects.list.isEmpty)
		mira.connects.load()
		XCTAssertFalse(mira.connects.isLoading)
		XCTAssertNil(alerts.current)
	}

	/// The right to be hidden is no power. Everybody who edits accounts can give it, and the user is told about it.
	func testHiddenByServer() async throws {
		let server = try await startJoiningServer(with: "profiles")
		let admin = try await logInAdmin(to: server)

		func save(in accounts: Accounts) async throws {
			XCTAssertTrue(accounts.canSave)
			accounts.save()
			try await wait { !accounts.isSaving && accounts.editor?.isNew == false && accounts.editor?.hasChanges == false }
		}

		func edit(_ name: String, in accounts: Accounts) async throws -> AccountEditor {
			let id = AccountID(kind: .user, name: name)

			accounts.go(to: .select([id]))
			try await wait { accounts.editor?.id == id && accounts.editor?.privileges != nil }

			return try XCTUnwrap(accounts.editor)
		}

		func listed() async throws -> Set<String> {
			admin.connects.load()
			try await wait { !admin.connects.isLoading }

			return Set(admin.connects.list.map(\.connect.login))
		}

		// Nobody has it as long as it is not set.
		XCTAssertFalse(admin.isHiddenByServer)
		XCTAssertTrue(admin.power.knownRights.contains(.hideActivity))
		try await createMember(admin) {
			XCTAssertFalse($0.gives(.hideActivity, with: admin.power))
			$0.set(.invite, to: .given)
			$0.set(.pageSysop, to: .denied)
		}

		let settings = [Right.invite: true, .pageSysop: false]
		let mira = try await logInMember(to: server), own = try await mira.profile(of: "mira")
		var draft = ProfileDraft(own)
		var accounts = try await listed()

		XCTAssertFalse(mira.isHiddenByServer)
		XCTAssertTrue(accounts.contains("mira"))
		draft.isHidden = true
		XCTAssertEqual(draft.changes(from: own, in: mira), ProfileChanges(isHidden: true))

		// This administrator doesn't have the right, and has more rights than those that are given here.
		admin.accounts.go(to: .create)

		var editor = try XCTUnwrap(admin.accounts.editor)

		editor.id = AccountID(kind: .user, name: "helper")
		editor.passwordChange = .new("secret")
		editor.set(\.createAccounts, to: true)
		editor.set(\.editAccounts, to: true)
		try await save(in: admin.accounts)

		let helper = try await logIn("Helper", to: server, login: "helper")

		try await wait { helper.canManageAccounts && helper.has(.manageBoards) }
		XCTAssertFalse(helper.has(.hideActivity))
		editor = try await edit("mira", in: helper.accounts)
		XCTAssertFalse(helper.power.canGive(.answerPages))
		XCTAssertTrue(RightSetting.allCases.allSatisfy { editor.canChoose($0, for: .hideActivity, with: helper.power) })
		editor.set(.hideActivity, to: .given)
		XCTAssertNil(helper.accounts.obstacle)
		try await save(in: helper.accounts)
		try await wait { mira.isHiddenByServer }
		editor = try await edit("mira", in: admin.accounts)
		XCTAssertEqual(editor.original?.rights?.settings, settings.merging([.hideActivity: true]) { $1 })

		// The own choice stays, whatever is shown.
		accounts = try await listed()
		XCTAssertFalse(accounts.contains("mira"))
		XCTAssertTrue(draft.changes(from: own, in: mira).isEmpty)
		draft.text = "Hello"
		XCTAssertEqual(draft.changes(from: own, in: mira), ProfileChanges(text: "Hello"))

		let hidden = try await mira.profile(of: "mira")

		XCTAssertEqual(hidden.isHidden, false)

		// Another change of the account keeps all rights, also by somebody who doesn't have them.
		editor = try await edit("mira", in: helper.accounts)
		editor.set(\.createAccounts, to: true)
		XCTAssertNil(helper.accounts.obstacle)
		try await save(in: helper.accounts)
		editor = try await edit("mira", in: helper.accounts)
		XCTAssertEqual(editor.original?.rights?.settings, settings.merging([.hideActivity: true]) { $1 })
		editor.set(.hideActivity, to: .derived)
		try await save(in: helper.accounts)
		try await wait { !mira.isHiddenByServer }
		editor = try await edit("mira", in: helper.accounts)
		XCTAssertEqual(editor.original?.rights?.settings, settings)
		accounts = try await listed()
		XCTAssertTrue(accounts.contains("mira"))

		// A group hides all of its accounts.
		admin.accounts.go(to: .create)
		editor = try XCTUnwrap(admin.accounts.editor)
		editor.id = AccountID(kind: .group, name: "quiet")
		editor.set(.hideActivity, to: .given)
		try await save(in: admin.accounts)
		editor = try await edit("mira", in: helper.accounts)
		editor.group = "quiet"
		helper.accounts.readGroup()
		try await wait { editor.groupRights != nil }
		XCTAssertEqual(editor.results(in: .hideActivity, with: helper.power), true)
		XCTAssertFalse(editor.gives(.hideActivity, with: helper.power))
		XCTAssertNil(helper.accounts.obstacle)
		try await save(in: helper.accounts)
		try await wait { mira.isHiddenByServer }
		accounts = try await listed()
		XCTAssertFalse(accounts.contains("mira"))
		XCTAssertNil(alerts.current)
	}

	/// Nothing of this is there on other servers.
	func testServerWithoutProfiles() async throws {
		let server = try await startJoiningServer(version: .simulated)
		let admin = try await logIn("Alex", to: server, login: "admin")

		try await wait { admin.rights != nil }
		XCTAssertFalse(admin.hasProfiles)
		XCTAssertFalse(admin.isHiddenByServer)
		XCTAssertFalse(admin.power.knownRights.contains(.hideActivity))
		XCTAssertFalse(admin.canSeeConnects)
		XCTAssertFalse(admin.canEditProfile)
		XCTAssertFalse(admin.has(.connects))
		XCTAssertFalse(admin.hasProfile(isMember: true))
	}
}

/// The same with the script that other tests use, so that both behave the same.
final class SimulatedProfileTests: ProfileTests {
	override class var serverVersion: TestServer.Version { .simulated }

	/// A server from before the right to be hidden ignores it. All else is saved, and the user gets to know it.
	func testServerWithoutHiding() async throws {
		let server = try await startJoiningServer(with: "profiles", "no-hiding")
		let admin = try await logInAdmin(to: server)

		XCTAssertTrue(admin.power.knownRights.contains(.hideActivity))
		try await createMember(admin) { $0.set(.pageSysop, to: .denied) }
		XCTAssertTrue(admin.power.knownRights.contains(.hideActivity))
		XCTAssertNil(alerts.current)
		try await wait { admin.accounts.editor?.privileges != nil && !admin.accounts.isSaving }

		let editor = try XCTUnwrap(admin.accounts.editor)

		editor.set(.hideActivity, to: .given)
		editor.set(.invite, to: .given)
		admin.accounts.save()
		try await wait { !admin.accounts.isSaving && admin.accounts.editor?.hasChanges == false }
		XCTAssertNotNil(alerts.failure)
		XCTAssertFalse(admin.power.knownRights.contains(.hideActivity))
		XCTAssertEqual(admin.accounts.editor?.original?.rights?.settings, [.invite: true, .pageSysop: false])
	}
}
