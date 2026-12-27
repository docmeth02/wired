import XCTest

@testable import WiredMacKit

/// The files that are new since the last visit, with a server for Wired 1.2.
class NewFilesTests: ServerTestCase {
	override class var serverVersion: TestServer.Version { .simulated }

	private func newFile(_ number: UInt64, _ path: String, isFolder: Bool = false) throws -> NewFile {
		NewFile(number: number, found: Date(timeIntervalSince1970: Double(number)), file: try file(path, kind: isFolder ? .folder : .file, size: 10))
	}

	/// The rows as text, with the number of files in groups.
	private func summary(_ rows: [NewFiles.Row]) -> [String] {
		rows.map { row in
			switch row.content {
			case .file: (row.group == nil ? "" : "- ") + row.id
			case .group(let group): "\(group.path) \(group.files.count)\(group.folder == nil ? "" : " new")"
			}
		}
	}

	func testGroups() throws {
		XCTAssertEqual(NewFiles.groups(of: []), [])

		// Few files stay on their own, and many of a folder are together where the latest one would be.
		let few = try (1...4).map { try newFile($0, "/Audio/\($0)") } + [newFile(5, "/a")]

		XCTAssertEqual(summary(NewFiles.groups(of: few.reversed())), ["/a", "/Audio/4", "/Audio/3", "/Audio/2", "/Audio/1"])

		let many = try few + [newFile(6, "/Audio/6"), newFile(7, "/b")]

		XCTAssertEqual(summary(NewFiles.groups(of: many.reversed())), ["/b", "/Audio 5", "/a"])

		// The contents of a new folder belong to it, also those of folders in it, however few they are.
		let folder = try [newFile(1, "/New", isFolder: true), newFile(2, "/New/Inner", isFolder: true), newFile(3, "/New/Inner/x"), newFile(4, "/Newer"),
			newFile(5, "/Empty", isFolder: true), newFile(6, "/New/y")]

		XCTAssertEqual(summary(NewFiles.groups(of: folder.reversed())), ["/New 3 new", "/Empty", "/Newer"])

		// The root is a folder like the others.
		XCTAssertEqual(summary(NewFiles.groups(of: try (1...5).map { try newFile($0, "/\($0)") }.reversed())), ["/ 5"])
	}

	func testVisit() async throws {
		let server = try await startJoiningServer(with: "profiles", "files")

		try await server.order("connected 120 Alex admin")
		try await server.order("file 200 5 /Audio/old.wav")

		for number in 1...5 {
			try await server.order("file 60 100 /Audio/Harbor \(number).wav")
		}

		try await server.order("file 40 1 /Walks/")
		try await server.order("file 40 7 /Walks/map.pdf")
		try await server.order("file 30 9 /notes.txt")

		let admin = try await logIn("Alex", to: server, login: "admin")
		let newFiles = admin.newFiles

		XCTAssertTrue(admin.has(.newFiles))
		XCTAssertEqual(newFiles.period, .visit)
		try await wait { !newFiles.isLoading }
		XCTAssertEqual(try XCTUnwrap(newFiles.lastVisit).timeIntervalSinceNow, -7200, accuracy: 60)
		XCTAssertEqual(summary(newFiles.rows), ["/notes.txt", "/Walks 1 new", "/Audio 5"])
		XCTAssertEqual(newFiles.unseenCount, 7)
		XCTAssertEqual(newFiles.newCount, 7)
		XCTAssertTrue(newFiles.newPaths.contains("/Audio/Harbor 3.wav"))
		XCTAssertFalse(newFiles.newPaths.contains("/Audio/old.wav"))
		// It is only a remark, which is not counted with what is unread.
		XCTAssertEqual(admin.unreadCount, 0)

		// The number goes away with a look at the page, and the marks stay.
		newFiles.see()
		XCTAssertEqual(newFiles.unseenCount, 0)
		XCTAssertEqual(newFiles.newPaths.count, 8)
		try await server.order("file 0 3 /late.txt")
		newFiles.load()
		try await wait { !newFiles.isLoading }
		XCTAssertEqual(newFiles.unseenCount, 1)
		XCTAssertEqual(newFiles.rows.first?.id, "/late.txt")

		// A new folder is downloaded as a whole, and of the others only what is new.
		newFiles.toggle("/Audio")
		XCTAssertEqual(newFiles.rows.count, 9)
		newFiles.selection = ["/Walks", "/Audio", "/Audio/Harbor 2.wav"]
		XCTAssertEqual(newFiles.files(of: newFiles.selection).map(\.path), ["/Walks"] + (1...5).reversed().map { "/Audio/Harbor \($0).wav" })
		newFiles.toggle("/Audio")
		XCTAssertEqual(newFiles.selection, ["/Walks", "/Audio"])

		// More than the last visit.
		newFiles.period = .month
		try await wait { !newFiles.isLoading }
		XCTAssertEqual(summary(newFiles.rows), ["/late.txt", "/notes.txt", "/Walks 1 new", "/Audio 6"])
		XCTAssertEqual(newFiles.newCount, 8)
		newFiles.period = .visit
		XCTAssertEqual(newFiles.shownFiles.count, 9)
		XCTAssertNil(alerts.current)
	}

	/// What is not known is not called empty, and without a connection nothing is seen.
	func testUnknownFiles() async throws {
		let server = try await startJoiningServer(with: "profiles", "files")

		try await server.order("connected 120 Alex admin")
		try await server.order("file 60 5 /a.txt")

		let admin = try await logIn("Alex", to: server, login: "admin")
		let newFiles = admin.newFiles

		try await wait { !newFiles.isLoading }
		XCTAssertTrue(newFiles.isLoaded)
		newFiles.period = .month
		XCTAssertFalse(newFiles.isLoaded)
		admin.close()
		try await wait { !newFiles.isLoading }
		XCTAssertFalse(newFiles.isLoaded)
		newFiles.see()
		XCTAssertEqual(newFiles.unseenCount, 1)
	}

	/// Guests have no last visit for the server, so the client remembers it. At the first one, nothing is called new.
	func testGuest() async throws {
		let server = try await startJoiningServer(with: "files")

		try await server.order("file 60 5 /a.txt")

		let guest = try await logIn("Noor", to: server)

		XCTAssertNil(guest.newFiles.lastVisit)
		XCTAssertEqual(guest.newFiles.period, .month)
		try await wait { !guest.newFiles.isLoading }
		XCTAssertEqual(summary(guest.newFiles.rows), ["/a.txt"])
		XCTAssertEqual(guest.newFiles.unseenCount, 0)
		XCTAssertEqual(guest.newFiles.newPaths, [])
		guest.close()
		try await Task.sleep(for: .seconds(1.1))
		try await server.order("file 0 5 /b.txt")

		let again = try await logIn("Noor", to: server)

		XCTAssertEqual(again.newFiles.period, .visit)
		try await wait { !again.newFiles.isLoading }
		XCTAssertEqual(summary(again.newFiles.rows), ["/b.txt"])
		XCTAssertEqual(again.newFiles.unseenCount, 1)
	}

	/// The list comes in parts.
	func testManyFiles() async throws {
		let server = try await startJoiningServer(with: "profiles", "files")

		try await server.order("connected 120 Alex admin")
		try await server.order("files 2500")

		let admin = try await logIn("Alex", to: server, login: "admin")

		try await wait { !admin.newFiles.isLoading }
		XCTAssertEqual(summary(admin.newFiles.rows), ["/Samples 2500"])
		XCTAssertEqual(Set(admin.newFiles.shownFiles.map(\.number)).count, 2500)
		try await server.order("files 4000")
		admin.newFiles.load()
		try await wait { !admin.newFiles.isLoading }
		XCTAssertEqual(admin.newFiles.shownFiles.count, 5000)
	}

	func testServerWithoutNewFiles() async throws {
		let server = try await startJoiningServer()
		let guest = try await logIn("Noor", to: server)

		XCTAssertFalse(guest.has(.newFiles))
		guest.newFiles.load()
		XCTAssertFalse(guest.newFiles.isLoading)
		XCTAssertEqual(guest.newFiles.unseenCount, 0)
	}
}
