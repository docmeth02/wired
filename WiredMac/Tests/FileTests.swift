import XCTest

@testable import WiredMacKit

/// Browsing, changing and finding files on a real server.
class FileTests: ServerTestCase {
	private func start(login: String = "admin") async throws -> (session: Session, remote: URL) {
		let server = try await startServer(.proxied)
		let path = await server.nextLine()
		let session = try await logIn("Alex", to: server, login: login)

		try await wait { session.privileges.download }

		return (session, URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory))
	}

	private func names(_ files: Files, in folder: String = "/") -> [String] {
		FileOrder().sort(files.listings[folder]?.files ?? []).map(\.name)
	}

	func testBrowsing() async throws {
		let (session, _) = try await start()
		let files = session.files

		files.loadIfNeeded()
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(names(files), ["Drop Box", "folder", "readme.txt", "Uploads"])
		XCTAssertNotNil(files.listing.available)
		XCTAssertEqual(files.kind(of: "/Uploads"), .uploads)
		XCTAssertEqual(files.kind(of: "/Drop Box"), .dropBox)
		XCTAssertFalse(files.canGoBack)

		files.open("/folder")
		files.open("/folder/deep")
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(names(files, in: "/folder/deep"), ["deeper.txt"])
		XCTAssertEqual(files.columns, ["/", "/folder", "/folder/deep"])

		// The folder that the user comes from is selected.
		files.goBack()
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(files.folder, "/folder")
		XCTAssertEqual(files.selection, ["/folder/deep"])
		files.goForward()
		XCTAssertEqual(files.folder, "/folder/deep")
		XCTAssertFalse(files.canGoForward)
		files.goUp()
		files.open("/")
		XCTAssertFalse(files.canGoForward)

		// In columns, a selected folder is opened.
		session.settings.filesStyle = .columns
		files.select(["/folder"], inColumn: "/")
		XCTAssertEqual(files.folder, "/folder")
		XCTAssertEqual(files.selectedFiles.map(\.name), ["folder"])
		files.select(["/readme.txt"], inColumn: "/")
		XCTAssertEqual(files.folder, "/")
		try await wait { files.details.info != nil }
		XCTAssertEqual(files.details.info?.file.size, 13)
		XCTAssertEqual(files.details.info?.checksum.count, 40)

		files.open("/missing")
		try await wait { self.alerts.failure != nil }
	}

	func testChanges() async throws {
		let (session, remote) = try await start()
		let files = session.files
		let manager = FileManager.default

		files.loadIfNeeded()
		try await wait { !files.listing.isLoading }
		files.createFolder("New Uploads", kind: .uploads, in: "/")
		try await wait { files.selection == ["/New Uploads"] }
		XCTAssertEqual(files.kind(of: "/New Uploads"), .uploads)
		XCTAssertTrue(manager.fileExists(atPath: remote.appending(path: "New Uploads").path))

		try await wait { files.details.info != nil }
		files.change(try XCTUnwrap(files.details.info), name: "Shelf", kind: .folder, comment: "Two\nlines")
		try await wait { files.details.info?.comment == "Two\nlines" && !self.names(files).contains("New Uploads") }
		XCTAssertEqual(files.selection, ["/Shelf"])
		XCTAssertEqual(files.kind(of: "/Shelf"), .folder)

		XCTAssertFalse(files.canMove(["/Shelf"], to: "/Shelf"))
		XCTAssertFalse(files.canMove(["/folder"], to: "/folder/deep"))
		XCTAssertFalse(files.canMove(["/folder"], to: "/"))
		XCTAssertTrue(files.canMove(["/readme.txt"], to: "/Shelf"))
		files.move(["/readme.txt"], to: "/Shelf")
		try await wait { !self.names(files).contains("readme.txt") }
		XCTAssertTrue(manager.fileExists(atPath: remote.appending(path: "Shelf/readme.txt").path))

		// A folder that is open keeps being shown under its new name.
		session.settings.filesStyle = .columns
		files.select(["/Shelf"], inColumn: "/")
		try await wait { files.details.info?.file.name == "Shelf" && !files.listing.isLoading }
		files.change(try XCTUnwrap(files.details.info), name: "Attic", kind: .folder, comment: "Two\nlines")
		try await wait { files.folder == "/Attic" && self.names(files, in: "/Attic") == ["readme.txt"] }

		files.open("/")
		try await wait { self.names(files).contains("Attic") }
		files.delete(files.listing.files.filter { $0.name == "Attic" })
		try await wait { !self.names(files).contains("Attic") }
		XCTAssertFalse(manager.fileExists(atPath: remote.appending(path: "Attic").path))
		XCTAssertNil(alerts.failure)

		// The server refuses what is already there.
		files.createFolder("folder", kind: .folder, in: "/")
		try await wait { self.alerts.failure != nil }
	}

	/// Commands only act on what the user can see.
	func testSelection() async throws {
		let (session, _) = try await start()
		let files = session.files

		for folder in ["/folder", "/folder/deep", "/folder"] {
			files.open(folder)
			try await wait { !files.listing.isLoading }
		}

		// The folder that the user comes from contains this one.
		files.goBack()
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(files.folder, "/folder/deep")
		XCTAssertEqual(files.selectedFiles, [])
		XCTAssertEqual(files.details.files, [])

		// The columns show the folder in its parent, the list doesn't.
		session.settings.filesStyle = .columns
		files.reload()
		try await wait { !files.columns.contains { files.listings[$0]?.isLoading != false } }
		files.select(["/folder"], inColumn: "/")
		XCTAssertEqual(files.selectedFiles.map(\.path), ["/folder"])
		session.settings.filesStyle = .list
		XCTAssertEqual(files.selectedFiles, [])
		files.styleChanged()
		XCTAssertEqual(files.selection, [])
		XCTAssertEqual(files.details.files, [])
	}

	/// Changed details are not lost when something else is selected.
	func testUnsavedDetails() async throws {
		let (session, remote) = try await start()
		let files = session.files
		var questions: [FileDetails.Unsaved] = []

		session.askToSave = { questions.append($0) }
		files.loadIfNeeded()
		try await wait { !files.listing.isLoading }
		files.selection = ["/readme.txt"]
		try await wait { files.details.info != nil }
		XCTAssertFalse(session.hasUnsavedChanges)
		files.details.edit.comment = "A note"
		XCTAssertTrue(session.hasUnsavedChanges)

		// The same file again is no reason to ask.
		files.reload()
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(questions.count, 0)

		files.selection = ["/folder"]
		XCTAssertEqual(questions.count, 1)
		XCTAssertFalse(files.details.hasChanges)

		// Cancel goes back to the changes, also from another folder.
		files.open("/folder")
		try await wait { !files.listing.isLoading }
		questions[0].details.resume(questions[0])
		XCTAssertEqual(files.folder, "/")
		XCTAssertEqual(files.selection, ["/readme.txt"])
		XCTAssertEqual(files.details.edit.comment, "A note")

		// What is saved later doesn't change the new selection.
		files.selection = ["/folder"]
		XCTAssertEqual(questions.count, 2)
		files.save(questions[1])
		try await wait { (try? String(contentsOf: remote.appending(path: ".wired/comments"), encoding: .utf8))?.contains("A note") == true }
		try await session.perform([])
		XCTAssertEqual(files.selection, ["/folder"])

		// Several folders get another type together.
		files.selection = ["/folder", "/Uploads"]
		try await wait { files.details.files.count == 2 }
		files.details.edit.kind = .dropBox
		files.save(files.details.unsaved)
		try await wait { files.kind(of: "/folder") == .dropBox && files.kind(of: "/Uploads") == .dropBox && !files.details.hasChanges }

		// A name that can't be used stays.
		files.details.edit.name = "a/b"
		XCTAssertFalse(files.details.unsaved.canBeSaved)
		XCTAssertNil(alerts.failure)
	}

	/// While the question is open, the list changes.
	func testDeleteAfterChange() async throws {
		let (session, remote) = try await start()
		let files = session.files
		let readme = remote.appending(path: "readme.txt")

		files.loadIfNeeded()
		try await wait { !files.listing.isLoading }

		let selected = files.listing.files.filter { $0.name == "readme.txt" }

		try FileManager.default.removeItem(at: readme)
		try FileManager.default.createDirectory(at: readme, withIntermediateDirectories: false)
		files.reload()
		try await wait { files.listing.files.contains { $0.name == "readme.txt" && $0.isFolder } }
		files.delete(selected)
		try await session.perform([])
		XCTAssertEqual(readme.kind, .folder)

		// The new list has not come yet.
		let folder = files.listing.files.filter { $0.name == "folder" }

		try FileManager.default.removeItem(at: remote.appending(path: "folder"))
		try Data("new".utf8).write(to: remote.appending(path: "folder"))
		files.reload()
		files.delete(folder)
		XCTAssertTrue(files.listing.isLoading)
		try await wait { !files.listing.isLoading }
		try await Task.sleep(for: .milliseconds(100))
		try await session.perform([])
		XCTAssertEqual(remote.appending(path: "folder").kind, .other)
	}

	/// A command that depends on another one must not reach a file that belongs to somebody else.
	func testFailedChanges() async throws {
		let (session, remote) = try await start()
		let files = session.files

		func comment(of path: String) async throws -> String? {
			var result: String?

			try await session.perform([.stat(path: path)]) { message in
				if case .fileInfo(_, _, let comment) = message {
					result = comment
				}
			}

			return result
		}

		try Data("other".utf8).write(to: remote.appending(path: "other.txt"))
		files.loadIfNeeded()
		try await wait { !files.listing.isLoading }
		try await session.perform([.setComment("precious", path: "/other.txt")])
		files.selection = ["/readme.txt"]
		try await wait { files.details.info != nil }
		files.change(try XCTUnwrap(files.details.info), name: "other.txt", kind: .file, comment: "typed")
		try await wait { self.alerts.failure != nil }

		let otherComment = try await comment(of: "/other.txt")
		let readmeComment = try await comment(of: "/readme.txt")

		XCTAssertEqual(otherComment, "precious")
		XCTAssertEqual(readmeComment, "typed")
		alerts.dismiss()

		files.createFolder("folder", kind: .dropBox, in: "/")
		try await wait { self.alerts.failure != nil }
		files.reload()
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(files.kind(of: "/folder"), .folder)

		// What was created may be gone before the list comes, and must not be selected much later.
		files.createFolder("New", kind: .folder, in: "/")
		try await wait { files.selection == ["/New"] }
		files.selection = []
		files.reload()
		try await wait { !files.listing.isLoading }
		XCTAssertEqual(files.selection, [])
	}

	func testPrivileges() async throws {
		let (session, _) = try await start(login: "guest")
		let files = session.files

		XCTAssertFalse(files.canUpload(to: .folder))
		XCTAssertTrue(files.canUpload(to: .uploads))
		XCTAssertTrue(files.canUpload(to: .dropBox))
		XCTAssertFalse(files.canCreateFolders(in: .folder))
		XCTAssertFalse(files.canMove(["/readme.txt"], to: "/folder"))
		XCTAssertFalse(session.canSetFolderKinds)

		let model = AppModel(settings: session.settings, certificates: certificates, passwords: TestPasswords())
		let actions = FileActions(model: model, session: session)
		let file = try file("/readme.txt")

		XCTAssertTrue(actions.canDownload([file]))
		XCTAssertTrue(actions.canOpen([file]))
		XCTAssertFalse(actions.canOpen([file, file]))
		XCTAssertFalse(actions.canDelete([file]))
		XCTAssertFalse(actions.menu(for: [file], isSearch: false).joined().contains { $0.title.hasPrefix("Delete") })
		session.close()
		XCTAssertFalse(actions.canDownload([file]))
		XCTAssertFalse(actions.canOpen([file]))
		XCTAssertFalse(files.canUpload(to: .uploads))
	}

	/// On a new server, guests can only chat, read and download.
	func testGuestOfNewServer() async throws {
		let server = try await startServer(.proxied)
		let path = await server.nextLine()
		let remote = URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory)

		try await server.order("new-guest")

		let session = try await logIn("Alex", to: server)
		let files = session.files
		let model = AppModel(settings: session.settings, certificates: certificates, passwords: TestPasswords())
		let actions = FileActions(model: model, session: session)

		try await wait { session.privileges.download && !session.news.isLoading }
		XCTAssertFalse(session.privileges.postNews)
		XCTAssertFalse(session.canInspect)
		XCTAssertFalse(session.canSendPictures)
		XCTAssertFalse(session.boards.boards.contains { $0.board.canStartTopics })

		session.submit("hello", in: session.publicChat)
		try await wait { session.publicChat.transcript.entries.last?.plainText == "Alex: hello" }

		let source = try makeFolder("Source").appending(path: "dropped.txt")
		let pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		try Data("dropped".utf8).write(to: source)
		pasteboard.writeObjects([source as NSURL])

		for (folder, kind) in [("/", RemoteFile.Kind.folder), ("/Uploads", .uploads), ("/Drop Box", .dropBox)] {
			files.open(folder)
			try await wait { !files.listing.isLoading }
			XCTAssertEqual(files.kind(of: folder), kind)
			XCTAssertFalse(actions.canUpload, folder)
			XCTAssertFalse(actions.canCreateFolder, folder)
			XCTAssertEqual(actions.menu(for: [], isSearch: false).joined().filter(\.isEnabled).count, 1, "only Reload in \(folder)")
			XCTAssertEqual(actions.dropOperation(for: pasteboard, to: folder, kind: kind), [], folder)
		}

		session.settings.downloadFolder = try makeFolder("Downloads")
		session.transfers.download(try file("/readme.txt", size: 13))
		try await wait { session.transfers.transfers.first?.isActive == false }
		XCTAssertEqual(session.transfers.transfers.first?.state, .finished)
		XCTAssertEqual(try Data(contentsOf: XCTUnwrap(session.transfers.transfers.first?.url)), try Data(contentsOf: remote.appending(path: "readme.txt")))
		XCTAssertNil(alerts.failure)
	}

	/// Files from the Finder, and those that are moved on the server.
	func testDrops() async throws {
		let (session, remote) = try await start()
		let model = AppModel(settings: session.settings, certificates: certificates, passwords: TestPasswords())
		let actions = FileActions(model: model, session: session)
		let pasteboard = NSPasteboard.withUniqueName()

		defer { pasteboard.releaseGlobally() }

		let source = try makeFolder("Source").appending(path: "dropped.txt")

		try Data("dropped".utf8).write(to: source)
		pasteboard.writeObjects([source as NSURL])
		XCTAssertEqual(actions.dropOperation(for: pasteboard, to: "/folder", kind: .folder), .copy)
		XCTAssertTrue(actions.drop(pasteboard, to: "/folder", kind: .folder))
		try await wait { session.transfers.transfers.first?.state == .finished }
		XCTAssertTrue(FileManager.default.fileExists(atPath: remote.appending(path: "folder/dropped.txt").path))

		let item = try XCTUnwrap(actions.dragItem(for: try file("/readme.txt")))

		pasteboard.clearContents()
		pasteboard.writeObjects([item])
		XCTAssertEqual(actions.dropOperation(for: pasteboard, to: "/", kind: .folder), [])
		XCTAssertEqual(actions.dropOperation(for: pasteboard, to: "/folder", kind: .folder), .move)
		XCTAssertTrue(actions.drop(pasteboard, to: "/folder", kind: .folder))
		try await wait { FileManager.default.fileExists(atPath: remote.appending(path: "folder/readme.txt").path) }

		// Files of another server can't be moved here.
		let other = NSPasteboardItem()

		other.setData(DraggedFile(session: UUID(), path: "/readme.txt").data, forType: .wiredFile)
		pasteboard.clearContents()
		pasteboard.writeObjects([other])
		XCTAssertEqual(actions.dropOperation(for: pasteboard, to: "/folder", kind: .folder), [])
	}

	func testSearch() async throws {
		let (session, remote) = try await start()
		let search = session.search

		for name in ["deep song.mp3", "Deep.jpg", "deep.mov"] {
			try Data().write(to: remote.appending(path: name))
		}

		search.text = "nothing like this"
		search.start()
		search.text = "deep"
		search.start()
		try await wait { !search.isSearching }
		XCTAssertEqual(search.searchedText, "deep")
		XCTAssertEqual(FileOrder().sort(search.results).map(\.path), ["/folder/deep", "/deep song.mp3", "/Deep.jpg", "/deep.mov", "/folder/deep/deeper.txt"])

		for (kind, path) in [(FileSearch.Kind.folder, "/folder/deep"), (.audio, "/deep song.mp3"), (.image, "/Deep.jpg"), (.movie, "/deep.mov"),
			(.document, "/folder/deep/deeper.txt")] {
			search.kind = kind
			XCTAssertEqual(search.results.map(\.path), [path])
		}
	}

	func testStatistics() async throws {
		let (session, _) = try await start()

		session.submit("/stats", in: session.publicChat)
		try await wait { !session.publicChat.transcript.entries.isEmpty && session.publicChat.transcript.entries.last?.plainText.contains("downloaded") == true }

		let text = try XCTUnwrap(session.publicChat.transcript.entries.last?.plainText)

		XCTAssertTrue(text.contains("0 messages sent"), text)
		session.settings.statistics.addSentMessage()
		session.settings.statistics.saveNow()

		let defaults = try XCTUnwrap(UserDefaults(suiteName: "\(applicationID) Alex"))

		XCTAssertEqual(Settings(defaults: defaults).statistics.values.sentMessages, 1)
	}

	func testOrder() throws {
		let files = [
			try file("/b10", size: 5), try file("/B2", size: 700), try file("/folder", kind: .folder, size: 9000), try file("/a.png", size: 5),
		]

		XCTAssertEqual(FileOrder().sort(files).map(\.name), ["a.png", "B2", "b10", "folder"])
		XCTAssertEqual(FileOrder(column: .name, isAscending: false).sort(files).map(\.name), ["folder", "b10", "B2", "a.png"])
		XCTAssertEqual(FileOrder(column: .size).sort(files).map(\.name), ["folder", "a.png", "b10", "B2"])
		XCTAssertEqual(RemoteFile.Kind(forFolderNamed: "My UPLOADS"), .uploads)
		XCTAssertEqual(RemoteFile.Kind(forFolderNamed: "Drop Box 2"), .dropBox)
	}

	func testPaths() {
		XCTAssertEqual(RemotePath.parent(of: "/a/b"), "/a")
		XCTAssertEqual(RemotePath.parent(of: "/a"), "/")
		XCTAssertEqual(RemotePath.child("b", of: "/"), "/b")
		XCTAssertEqual(RemotePath.names(of: "/a/b/c", below: "/a"), ["b", "c"])
		XCTAssertNil(RemotePath.names(of: "/ab/c", below: "/a"))
		XCTAssertEqual(RemotePath.ancestors(of: "/a/b"), ["/", "/a", "/a/b"])

		// The longest one that macOS allows, and others that don't exist anywhere.
		let long = String(repeating: "/a", count: 512)

		XCTAssertEqual(long.utf8.count, 1024)
		XCTAssertTrue(RemotePath.isValid(long))
		XCTAssertNoThrow(try file(long))
		XCTAssertThrowsError(try file(long + "/a"))
		XCTAssertThrowsError(try file("/" + String(repeating: "é", count: 3000)))
		XCTAssertFalse(RemotePath.isValidName("a/b"))
		XCTAssertFalse(RemotePath.isValidName(".."))
	}
}
