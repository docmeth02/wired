import CryptoKit
import XCTest

@testable import WiredMacKit

/// Downloads and uploads with real and hostile servers.
final class TransferTests: ServerTestCase {
	private struct Fixture {
		var server: TestServer
		var session: Session
		/// The files of the server.
		var remote: URL
		var downloads: URL

		@MainActor var transfers: Transfers { session.transfers }
	}

	private func start(login: String = "admin") async throws -> Fixture {
		let server = try await startServer(.proxied)
		let path = await server.nextLine()
		let remote = URL(filePath: try XCTUnwrap(path), directoryHint: .isDirectory)
		let session = try await logIn("Alex", to: server, login: login)
		let downloads = try makeFolder("Downloads")

		session.settings.downloadFolder = downloads

		return Fixture(server: server, session: session, remote: remote, downloads: downloads)
	}

	private func randomData(_ count: Int) -> Data {
		Data((0..<count / 8).flatMap { _ in withUnsafeBytes(of: UInt64.random(in: 0...(.max)), Array.init) })
	}

	private func names(in folder: URL) throws -> [String] {
		try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
	}

	private func waitForEnd(of transfer: Transfer, line: UInt = #line) async throws {
		try await wait(line: line) { !transfer.isActive }
		XCTAssertEqual(transfer.state, .finished, transfer.failure ?? "", line: line)
	}

	// MARK: - Real server

	func testDownload() async throws {
		let fixture = try await start()
		let content = randomData(3_000_000)

		try content.write(to: fixture.remote.appending(path: "Mixtape 14.m4a"))
		try Data("mine".utf8).write(to: fixture.downloads.appending(path: "Mixtape 14.m4a"))
		fixture.transfers.download(try file("/Mixtape 14.m4a", size: 3_000_000))

		let transfer = fixture.transfers.transfers[0]

		try await waitForEnd(of: transfer)

		// The other file is still there.
		XCTAssertEqual(try names(in: fixture.downloads), ["Mixtape 14 2.m4a", "Mixtape 14.m4a"])

		let url = fixture.downloads.appending(path: "Mixtape 14 2.m4a")

		XCTAssertEqual(transfer.url?.path, url.path)
		XCTAssertEqual(try Data(contentsOf: url), content)
		XCTAssertEqual(transfer.transferred, 3_000_000)
		XCTAssertEqual(try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties?[kLSQuarantineTypeKey as String] as? String,
			kLSQuarantineTypeOtherDownload as String)
		XCTAssertEqual(fixture.session.settings.statistics.values.downloaded, 3_000_000)
		XCTAssertGreaterThan(fixture.session.settings.statistics.values.maximumDownloadSpeed, 0)
	}

	func testDownloadGoesOnAfterCut() async throws {
		let fixture = try await start()
		let content = randomData(4_000_000)

		try content.write(to: fixture.remote.appending(path: "large"))
		try fixture.server.order("cut 2500000")
		// The proxy reads this line before the transfer connects.
		try await Task.sleep(for: .milliseconds(200))
		fixture.transfers.download(try file("/large", size: 4_000_000))

		let transfer = fixture.transfers.transfers[0]

		try await wait { !transfer.isActive }
		XCTAssertEqual(transfer.state, .disconnected)
		XCTAssertNotNil(transfer.failure)
		XCTAssertNotNil(alerts.failure)
		XCTAssertEqual(try names(in: fixture.downloads), ["large.WiredTransfer"])

		let size = try LocalFile(reading: fixture.downloads.appending(path: "large.WiredTransfer")).size

		XCTAssertGreaterThan(size, 2_000_000)
		XCTAssertLessThan(size, 2_600_000)

		fixture.transfers.start(transfer)
		try await waitForEnd(of: transfer)
		XCTAssertEqual(try names(in: fixture.downloads), ["large"])
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "large")), content)
		// Only the rest was loaded.
		XCTAssertLessThan(transfer.movedBytes, 4_000_000 + 100_000)
	}

	/// A partial file that another client has left is continued, but not if it belongs to something else.
	func testPartialFiles() async throws {
		let fixture = try await start()
		let content = randomData(3_000_000)
		let partial = fixture.downloads.appending(path: "file.bin.WiredTransfer")

		try content.write(to: fixture.remote.appending(path: "file.bin"))
		try content.prefix(2_000_000).write(to: partial)
		fixture.transfers.download(try file("/file.bin"))
		try await waitForEnd(of: fixture.transfers.transfers[0])
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "file.bin")), content)
		XCTAssertLessThan(fixture.transfers.transfers[0].movedBytes, 1_100_000)

		try FileManager.default.removeItem(at: fixture.downloads.appending(path: "file.bin"))
		try Data(count: 2_000_000).write(to: partial)
		fixture.transfers.download(try file("/file.bin"))
		try await waitForEnd(of: fixture.transfers.transfers[1])
		XCTAssertEqual(try names(in: fixture.downloads), ["file 2.bin", "file.bin.WiredTransfer"])
		XCTAssertEqual(try Data(contentsOf: partial), Data(count: 2_000_000))
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "file 2.bin")), content)

		// A link is not followed.
		let target = fixture.downloads.appending(path: "target")

		try FileManager.default.removeItem(at: partial)
		try Data("target".utf8).write(to: target)
		try FileManager.default.createSymbolicLink(at: partial, withDestinationURL: target)
		fixture.transfers.download(try file("/file.bin"))
		try await wait { !fixture.transfers.transfers[2].isActive }
		XCTAssertEqual(fixture.transfers.transfers[2].state, .stopped)
		XCTAssertEqual(try Data(contentsOf: target), Data("target".utf8))
	}

	func testFolders() async throws {
		let fixture = try await start()
		let source = try makeFolder("Source/Photos")

		try FileManager.default.createDirectory(at: source.appending(path: "Walk/Empty"), withIntermediateDirectories: true)
		try Data("one".utf8).write(to: source.appending(path: "one.txt"))
		try Data().write(to: source.appending(path: "nothing"))
		try Data("hidden".utf8).write(to: source.appending(path: ".DS_Store"))

		for number in 1...30 {
			try randomData(8 * number).write(to: source.appending(path: "Walk/\(number).jpg"))
		}

		fixture.transfers.upload(source, to: "/")

		let upload = fixture.transfers.transfers[0]

		try await waitForEnd(of: upload)
		XCTAssertEqual(upload.fileCount, 32)

		// Again, nothing is left to do but one new file.
		try Data("two".utf8).write(to: source.appending(path: "two.txt"))
		fixture.transfers.upload(source, to: "/")
		try await waitForEnd(of: fixture.transfers.transfers[1])
		XCTAssertEqual(fixture.transfers.transfers[1].movedBytes, 3)

		fixture.transfers.download(try file("/Photos", kind: .folder))
		try await waitForEnd(of: fixture.transfers.transfers[2])

		let folder = fixture.downloads.appending(path: "Photos")

		XCTAssertEqual(try names(in: folder), try names(in: source).filter { $0 != ".DS_Store" })
		XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Walk/7.jpg")), try Data(contentsOf: source.appending(path: "Walk/7.jpg")))

		// An existing folder is completed.
		try FileManager.default.removeItem(at: folder.appending(path: "one.txt"))
		try Data("changed".utf8).write(to: folder.appending(path: "two.txt"))
		fixture.transfers.download(try file("/Photos", kind: .folder))
		try await waitForEnd(of: fixture.transfers.transfers[3])
		XCTAssertEqual(try String(contentsOf: folder.appending(path: "one.txt"), encoding: .utf8), "one")
		XCTAssertEqual(try String(contentsOf: folder.appending(path: "two.txt"), encoding: .utf8), "changed")
		XCTAssertEqual(try names(in: fixture.downloads).filter { !$0.contains("/") }, ["Photos"])
	}

	/// Who may not look into a drop box can put files there, but no folders.
	func testDropBox() async throws {
		let fixture = try await start(login: "guest")
		let folder = try makeFolder("Source/Pages")
		let file = folder.appending(path: "one.txt")

		try Data("one".utf8).write(to: file)
		fixture.transfers.upload(file, to: "/Drop Box")
		try await waitForEnd(of: fixture.transfers.transfers[0])
		XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.remote.appending(path: "Drop Box/one.txt").path))
		XCTAssertFalse(fixture.session.files.canCreateFolders(in: .dropBox))
		XCTAssertTrue(fixture.session.files.canCreateFolders(in: .uploads))
		fixture.transfers.upload(folder, to: "/Drop Box")
		try await wait { !fixture.transfers.transfers[1].isActive }
		XCTAssertEqual(fixture.transfers.transfers[1].state, .stopped)
	}

	func testUploadGoesOnAfterLostConnection() async throws {
		let fixture = try await start()
		let content = randomData(16_000_000)
		let source = try makeFolder("Source").appending(path: "large")

		try content.write(to: source)
		try fixture.server.order("cut 5000000")
		try await Task.sleep(for: .milliseconds(200))
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await wait { transfer.state == .disconnected }
		XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.remote.appending(path: "large").path))
		try fixture.server.order("drop")
		try await wait { !fixture.session.isConnected }

		// It continues by itself.
		fixture.session.reconnect()
		try await wait { transfer.state == .finished }
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "large")), content)
		// Some of what was sent got lost with the connection, but it did not start again.
		XCTAssertLessThan(transfer.movedBytes, 20_000_000)

		// The server doesn't replace a file.
		fixture.transfers.upload(source, to: "/")

		let other = fixture.transfers.transfers[1]

		try await wait { !other.isActive }
		XCTAssertEqual(other.state, .stopped)
	}

	/// The client has sent everything, but some of it is lost on the way.
	func testUploadIsCutAtTheEnd() async throws {
		let fixture = try await start()
		let content = randomData(400_000)
		let source = try makeFolder("Source").appending(path: "small")

		try content.write(to: source)
		try fixture.server.order("cut 100000")
		try await Task.sleep(for: .milliseconds(200))
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		// Whether the client notices the end depends on what the system has already taken.
		try await wait { !transfer.isActive }

		if transfer.state == .disconnected {
			fixture.transfers.start(transfer)
			try await wait { !transfer.isActive }
		}

		XCTAssertEqual(transfer.state, .finished)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "small")), content)
	}

	func testPauseAndRemove() async throws {
		let fixture = try await start()
		// The proxy does not slow anything down, so there has to be enough.
		let handle = FileManager.default.createFile(atPath: fixture.remote.appending(path: "huge").path, contents: nil)

		XCTAssertTrue(handle)
		truncate(fixture.remote.appending(path: "huge").path, 3_000_000_000)
		fixture.session.settings.queuesTransfers = true
		fixture.transfers.download(try file("/huge"))
		fixture.transfers.download(try file("/readme.txt"))

		let huge = fixture.transfers.transfers[0]
		let small = fixture.transfers.transfers[1]

		try await wait { huge.transferred > 2_000_000 }
		XCTAssertGreaterThan(huge.speed, 0)
		XCTAssertNotNil(huge.remainingTime)
		XCTAssertEqual(small.state, .queued)

		// The next one may start.
		fixture.transfers.pause(huge)
		XCTAssertEqual(huge.state, .paused)
		try await waitForEnd(of: small)

		let transferred = huge.transferred

		fixture.transfers.start(huge)
		try await wait { huge.state == .running && huge.transferred > transferred }

		// Nobody may load the same file twice, not even from another server.
		fixture.transfers.download(try file("/huge"))
		XCTAssertEqual(fixture.transfers.transfers.count, 2)
		XCTAssertNotNil(alerts.failure)

		fixture.transfers.remove(huge)
		await huge.work?.value
		XCTAssertEqual(fixture.transfers.transfers.map(\.name), ["readme.txt"])
		XCTAssertEqual(try names(in: fixture.downloads), ["huge.WiredTransfer", "readme.txt"])
	}

	func testPreviewIsRemoved() async throws {
		let fixture = try await start()
		var shown: (url: URL, kind: PreviewKind)?

		fixture.transfers.showPreview = { shown = ($0, $1) }
		fixture.transfers.preview(try file("/readme.txt"))
		try await wait { shown != nil }

		let url = try XCTUnwrap(shown?.url)

		XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Hello, Wired\n")
		XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)
		XCTAssertTrue(fixture.transfers.transfers.isEmpty)
		XCTAssertEqual(try names(in: fixture.downloads), [])
		Transfers.removePreview(in: url.deletingLastPathComponent())

		XCTAssertNil(PreviewKind(try file("/program.app")))
		XCTAssertNil(PreviewKind(try file("/huge.txt", size: 100_000_000)))
	}

	func testPromise() async throws {
		let fixture = try await start()
		let destination = try makeFolder("Desktop").appending(path: "Other name.txt")
		let hasCome = await fixture.transfers.fulfilPromise(of: try file("/readme.txt"), at: destination)

		XCTAssertTrue(hasCome)
		XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Hello, Wired\n")
	}

	// MARK: - Hostile server

	func testHostileNames() async throws {
		let server = try await startServer(.hostile)
		let session = try await logIn("Alex", to: server)
		let root = try makeFolder("Root")
		let downloads = try makeFolder("Root/Downloads")
		let outside = try makeFolder("Outside")

		session.settings.downloadFolder = downloads
		try FileManager.default.createDirectory(at: downloads.appending(path: "folder"), withIntermediateDirectories: true)
		try FileManager.default.createSymbolicLink(at: downloads.appending(path: "folder/link"), withDestinationURL: outside)
		session.transfers.download(try file("/folder", kind: .folder))

		let transfer = session.transfers.transfers[0]

		try await waitForEnd(of: transfer)
		XCTAssertEqual(try names(in: root), ["Downloads", "Downloads/folder", "Downloads/folder/a\u{FFFD}b", "Downloads/folder/fine",
			"Downloads/folder/link", "Downloads/folder/sub", "Downloads/folder/sub/deep", "Downloads/folder/sub/deep/fine"])
		XCTAssertEqual(try names(in: outside), [])
		XCTAssertEqual(transfer.skippedFileCount, 6)
	}

	func testHostileReplies() async throws {
		let server = try await startServer(.hostile)
		let session = try await logIn("Alex", to: server)
		let downloads = try makeFolder("Downloads")

		session.settings.downloadFolder = downloads

		for name in ["far", "endless", "short", "refused", "queued"] {
			session.transfers.download(try file("/\(name)"))
		}

		let transfers = session.transfers.transfers

		try await wait { transfers.count(where: \.isActive) == 1 }
		XCTAssertEqual(transfers.map(\.state), [.stopped, .finished, .disconnected, .stopped, .queuedByServer(position: 3)])
		XCTAssertEqual(try Data(contentsOf: downloads.appending(path: "endless")).count, 7000)
		XCTAssertEqual(try names(in: downloads), ["endless", "short.WiredTransfer"])

		// Names that are not in the folder are left out.
		session.files.loadIfNeeded()
		try await wait { session.files.listing.version > 0 }
		XCTAssertEqual(Set(session.files.listing.files.map(\.name)), ["fine", "far", "endless", "short", "refused", "queued", "a\u{FFFD}b", "folder"])

		let source = try makeFolder("Source").appending(path: "far")

		try Data("content".utf8).write(to: source)
		session.transfers.removeFinished()
		session.transfers.transfers.forEach(session.transfers.remove)
		session.transfers.upload(source, to: "/")
		try await wait { session.transfers.transfers[0].state == .stopped }
	}

	/// The key of a transfer is not given to a server with another certificate, which the server checks.
	func testImpostor() async throws {
		let server = try await startServer(.impostor)
		let session = try await logIn("Alex", to: server)

		session.settings.downloadFolder = try makeFolder("Downloads")
		session.transfers.download(try file("/fine"))

		let transfer = session.transfers.transfers[0]

		try await wait { !transfer.isActive }
		XCTAssertEqual(transfer.state, .stopped)
		XCTAssertEqual(alerts.failure?.title, "fine: Certificate Changed")
	}
}
