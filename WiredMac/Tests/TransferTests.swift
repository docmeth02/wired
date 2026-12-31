import CryptoKit
import XCTest

@testable import WiredMacKit

/// Downloads and uploads with real and hostile servers.
class TransferTests: ServerTestCase {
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
		fixture.transfers.recoveryDelays = []
		try await fixture.server.order("cut 2500000")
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

	/// No name leads to the partial file of another download.
	func testNamesOfPartialFiles() async throws {
		let fixture = try await start()
		let content = randomData(3_000_000), other = randomData(8000)

		try content.write(to: fixture.remote.appending(path: "a"))
		try other.write(to: fixture.remote.appending(path: "a.WiredTransfer.wiredtransfer"))
		try await fixture.server.order("hold 1500000")
		fixture.transfers.download(try file("/a"))

		let (first, partial) = (fixture.transfers.transfers[0], fixture.downloads.appending(path: "a.WiredTransfer"))

		try await wait { first.transferred > 1_000_000 }
		fixture.transfers.download(try file("/a.WiredTransfer.wiredtransfer"))
		try await waitForEnd(of: fixture.transfers.transfers[1])
		XCTAssertEqual(try names(in: fixture.downloads), ["a 2", "a.WiredTransfer"])
		XCTAssertGreaterThan(try LocalFile(reading: partial).size, 1_000_000)
		try await fixture.server.order("release")
		try await waitForEnd(of: first)
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "a")), content)
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "a 2")), other)

		let folder = fixture.downloads

		// Volumes also take the long s for the usual one.
		for name in ["b.WiredTransfer", "b.WIREDTRANSFER.wiredtransfer", "b.WiredTran\u{17F}fer"] {
			XCTAssertEqual(try DownloadLocation(name, in: folder).url.lastPathComponent, "b", name)
			XCTAssertFalse(UploadPlan.isUsableName(name), name)
		}

		for name in [".WiredTransfer", ".WiredTransfer.WiredTransfer", "...WiredTransfer"] {
			XCTAssertThrowsError(try DownloadLocation(name, in: folder), name)
		}

		// A folder would be in the way of the partial file.
		let plan = try DownloadPlan([file("/x/c.WiredTransfer", kind: .folder), file("/x/c")], of: "/x", into: folder)

		XCTAssertEqual(plan.items.map(\.remotePath), ["/x/c"])
		XCTAssertEqual(plan.skippedCount, 1)
	}

	/// What a volume does that can't rename without replacing.
	func testNameIsReserved() throws {
		let folder = try makeFolder("Folder")
		let location = try DownloadLocation("file", in: folder)

		try Data("new".utf8).write(to: location.partialURL)
		try Data("mine".utf8).write(to: location.url)
		XCTAssertFalse(try location.reserveAndRename(to: location.url))
		XCTAssertEqual(try Data(contentsOf: location.url), Data("mine".utf8))
		XCTAssertTrue(try location.reserveAndRename(to: folder.appending(path: "file 2")))
		XCTAssertEqual(try names(in: folder), ["file", "file 2"])
		XCTAssertEqual(try Data(contentsOf: folder.appending(path: "file 2")), Data("new".utf8))

		// Nothing is left of an attempt that fails.
		XCTAssertThrowsError(try location.reserveAndRename(to: folder.appending(path: "file 3")))
		XCTAssertEqual(try names(in: folder), ["file", "file 2"])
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
		// The server has it, but doesn't let anybody check that. Only one for Wired 1.2 tells it by itself.
		XCTAssertEqual(fixture.transfers.transfers[0].unconfirmedFileCount, Self.usesExtendedServers ? 0 : 1)
		XCTAssertEqual(fixture.transfers.transfers[0].statusDescription.contains("sent but not visible"), !Self.usesExtendedServers)
		XCTAssertFalse(fixture.session.files.canCreateFolders(in: .dropBox))
		XCTAssertTrue(fixture.session.files.canCreateFolders(in: .uploads))
		fixture.transfers.upload(folder, to: "/Drop Box")
		try await wait { !fixture.transfers.transfers[1].isActive }
		XCTAssertEqual(fixture.transfers.transfers[1].state, .stopped)
	}

	func testResourceForks() async throws {
		let fixture = try await start()
		let folder = try makeFolder("Source/Old")
		let fork = Data("fork".utf8)

		for name in ["one", "two", "three", "plain"] {
			let url = folder.appending(path: name)

			try Data("data".utf8).write(to: url)

			if name != "plain" {
				XCTAssertEqual(fork.withUnsafeBytes { setxattr(url.path, XATTR_RESOURCEFORK_NAME, $0.baseAddress, $0.count, 0, 0) }, 0)
			}
		}

		fixture.transfers.upload(folder.appending(path: "plain"), to: "/")
		try await waitForEnd(of: fixture.transfers.transfers[0])
		XCTAssertNil(alerts.failure)

		// The files are sent nevertheless. What comes while an alert is shown shares the next one.
		fixture.transfers.upload(folder.appending(path: "one"), to: "/")
		try await waitForEnd(of: fixture.transfers.transfers[1])
		XCTAssertTrue(try XCTUnwrap(alerts.failure).message.contains("“one”"))
		fixture.transfers.upload(folder.appending(path: "two"), to: "/")
		fixture.transfers.upload(folder, to: "/")
		try await waitForEnd(of: fixture.transfers.transfers[2])
		try await waitForEnd(of: fixture.transfers.transfers[3])
		alerts.dismiss()
		try await wait { self.alerts.failure != nil }
		XCTAssertEqual(alerts.failure?.resourceForkCount, 4)
		XCTAssertTrue(try XCTUnwrap(alerts.failure).message.contains("4 files"))
		alerts.dismiss()
		await Task.yield()
		XCTAssertNil(alerts.failure)

		fixture.session.settings.checksResourceForks = false
		fixture.transfers.upload(folder.appending(path: "three"), to: "/")
		try await waitForEnd(of: fixture.transfers.transfers[4])
		XCTAssertNil(alerts.failure)
	}

	func testUploadGoesOnAfterLostConnection() async throws {
		let fixture = try await start()
		let content = randomData(16_000_000)
		let source = try makeFolder("Source").appending(path: "large")

		try content.write(to: source)
		fixture.transfers.recoveryDelays = []
		try await fixture.server.order("cut 5000000")
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await wait { transfer.state == .disconnected }
		XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.remote.appending(path: "large").path))
		try await fixture.server.order("drop")
		try await wait { !fixture.session.isConnected }

		let movedBytes = transfer.movedBytes
		let partialSize = try LocalFile(reading: fixture.remote.appending(path: "large.WiredTransfer")).size

		XCTAssertGreaterThan(partialSize, 0)

		// It continues by itself.
		fixture.session.reconnect()
		try await wait { transfer.state == .finished }
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "large")), content)
		// Some of what was sent may have got lost with the connection, but it did not start again.
		XCTAssertLessThanOrEqual(transfer.movedBytes, movedBytes + 16_000_000 - partialSize)

		// The server doesn't replace a file.
		fixture.transfers.upload(source, to: "/")

		let other = fixture.transfers.transfers[1]

		try await wait { !other.isActive }
		XCTAssertEqual(other.state, .stopped)
	}

	/// The client has sent everything, but some of it is lost on the way. The rest is sent again.
	func testUploadIsCutAtTheEnd() async throws {
		let fixture = try await start()
		let content = randomData(400_000)
		let source = try makeFolder("Source").appending(path: "small")

		try content.write(to: source)
		try await fixture.server.order("swallow 200000")
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await waitForEnd(of: transfer)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "small")), content)
		XCTAssertGreaterThan(transfer.movedBytes, 500_000)
		XCTAssertLessThan(transfer.movedBytes, 800_000)
		XCTAssertEqual(transfer.unconfirmedFileCount, 0)
	}

	/// Something on the server moves each file away as soon as it is complete.
	func testUploadIsMovedAway() async throws {
		let fixture = try await start()
		let source = try makeFolder("Source").appending(path: "song.bin")
		let target = fixture.remote.appending(path: "song.bin").path

		try Data(count: 5_000_000).write(to: source)

		let mover = Task.detached {
			while !Task.isCancelled, rename(target, "\(target).sorted") != 0 {
				usleep(100)
			}
		}

		defer { mover.cancel() }
		fixture.session.settings.removesFinishedTransfers = true
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await waitForEnd(of: transfer)
		XCTAssertEqual(transfer.movedBytes, 5_000_000)
		await mover.value

		// The answer may have come before the file was moved.
		if transfer.unconfirmedFileCount == 1 {
			XCTAssertTrue(transfer.statusDescription.contains("not visible"))
			XCTAssertEqual(fixture.transfers.transfers.count, 1)
		}

		XCTAssertFalse(try names(in: fixture.remote).contains("song.bin.WiredTransfer"))
	}

	func testUploadWhoseNameIsTaken() async throws {
		let fixture = try await start()
		let source = try makeFolder("Source").appending(path: "song.bin")

		try randomData(3_000_000).write(to: source)
		try await fixture.server.order("hold 500000")
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await wait { transfer.state == .running }
		try Data("someone else".utf8).write(to: fixture.remote.appending(path: "song.bin"))
		try await fixture.server.order("release")
		try await wait { !transfer.isActive }
		XCTAssertEqual(transfer.state, .stopped)
		XCTAssertTrue(transfer.failure?.contains("another file") == true)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "song.bin")), Data("someone else".utf8))
	}

	func testPauseAndRemove() async throws {
		let fixture = try await start()
		let content = randomData(4_000_000)

		try content.write(to: fixture.remote.appending(path: "large"))
		fixture.session.settings.queuesTransfers = true
		try await fixture.server.order("hold 2000000")
		fixture.transfers.download(try file("/large"))
		fixture.transfers.download(try file("/readme.txt"))

		let large = fixture.transfers.transfers[0]
		let small = fixture.transfers.transfers[1]

		try await wait { large.transferred > 1_500_000 && large.speed > 0 }
		XCTAssertNotNil(large.remainingTime)
		XCTAssertEqual(small.state, .queued)

		// The next one may start.
		fixture.transfers.pause(large)
		XCTAssertEqual(large.state, .paused)
		try await waitForEnd(of: small)

		let transferred = large.transferred

		try await fixture.server.order("hold 1000000")
		fixture.transfers.start(large)
		try await wait { large.state == .running && large.transferred > transferred }

		// Nobody may load the same file twice, not even from another server.
		fixture.transfers.download(try file("/large"))
		XCTAssertEqual(fixture.transfers.transfers.count, 2)
		XCTAssertNotNil(alerts.failure)

		fixture.transfers.remove(large)
		XCTAssertEqual(fixture.transfers.transfers.map(\.name), ["readme.txt"])

		// The next one waits until the last one has let go of the file, and continues it.
		fixture.transfers.download(try file("/large"))
		try await waitForEnd(of: fixture.transfers.transfers[1])
		XCTAssertEqual(try names(in: fixture.downloads), ["large", "readme.txt"])
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "large")), content)
		XCTAssertLessThan(fixture.transfers.transfers[1].movedBytes, 2_500_000)
	}

	/// A download goes on in its own partial file, whatever happens to the others.
	func testResumeWithOtherName() async throws {
		let fixture = try await start()
		let contents = ["a": randomData(3_000_000), "b": randomData(3_000_000)]

		for (folder, content) in contents {
			try FileManager.default.createDirectory(at: fixture.remote.appending(path: folder), withIntermediateDirectories: true)
			try content.write(to: fixture.remote.appending(path: "\(folder)/file"))
		}

		for (index, folder) in ["a", "b"].enumerated() {
			try await fixture.server.order("hold 2000000")
			fixture.transfers.download(try file("/\(folder)/file"))
			try await wait { fixture.transfers.transfers[index].transferred > 1_500_000 }
		}

		let first = fixture.transfers.transfers[0]
		let second = fixture.transfers.transfers[1]

		fixture.transfers.pause(second)
		fixture.transfers.remove(first)
		await first.work?.value
		XCTAssertEqual(try names(in: fixture.downloads), ["file 2.WiredTransfer", "file.WiredTransfer"])
		try FileManager.default.removeItem(at: fixture.downloads.appending(path: "file.WiredTransfer"))

		fixture.transfers.start(second)
		try await waitForEnd(of: second)
		XCTAssertEqual(try names(in: fixture.downloads), ["file 2"])
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "file 2")), contents["b"])
		XCTAssertLessThan(second.movedBytes, 3_500_000)
	}

	/// A partial file that is longer than the file must belong to another one.
	func testLongPartialFile() async throws {
		let fixture = try await start()

		try Data(count: 1_500_000).write(to: fixture.remote.appending(path: "file"))
		try Data(count: 2_000_000).write(to: fixture.downloads.appending(path: "file.WiredTransfer"))
		fixture.transfers.download(try file("/file"))
		try await waitForEnd(of: fixture.transfers.transfers[0])
		XCTAssertEqual(try names(in: fixture.downloads), ["file 2", "file.WiredTransfer"])
	}

	func testManyTransfers() async throws {
		let fixture = try await start()

		for number in 0..<150 {
			try Data(count: 1000).write(to: fixture.remote.appending(path: "\(number)"))
		}

		for number in 0..<150 {
			fixture.transfers.download(try file("/\(number)"))
		}

		XCTAssertEqual(fixture.transfers.transfers.count(where: \.isActive), 10)
		try await wait { fixture.transfers.unfinished.isEmpty }
		XCTAssertNil(alerts.failure)
		XCTAssertEqual(try names(in: fixture.downloads).count, 150)
		XCTAssertEqual(fixture.session.settings.statistics.values.downloaded, 150_000)
	}

	/// Several transfers are lost together with the connection, and all of them continue.
	func testReconnect() async throws {
		let fixture = try await start()
		let content = randomData(3_000_000)
		let source = try makeFolder("Source").appending(path: "up")

		try content.write(to: source)
		try content.write(to: fixture.remote.appending(path: "down"))
		try await fixture.server.order("hold 1500000")
		fixture.transfers.download(try file("/down"))
		try await wait { fixture.transfers.transfers[0].transferred > 1_000_000 }
		try await fixture.server.order("hold 1500000")
		fixture.transfers.upload(source, to: "/")
		try await wait { fixture.transfers.transfers[1].state == .running }
		try await fixture.server.order("drop")
		try await wait { !fixture.session.isConnected && !fixture.transfers.transfers.contains(where: \.isActive) }
		XCTAssertEqual(fixture.transfers.transfers.map(\.state), [.disconnected, .disconnected])

		fixture.session.reconnect()
		try await wait { fixture.transfers.unfinished.isEmpty }
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "down")), content)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "up")), content)
	}

	/// The transfers notice that the connection is lost before the session does. As they go on, nobody has to know.
	func testTransfersAreLostBeforeSession() async throws {
		let fixture = try await start()
		let content = randomData(20_000_000)
		let source = try makeFolder("Source").appending(path: "up")

		try content.write(to: source)
		try content.write(to: fixture.remote.appending(path: "down"))
		try await fixture.server.order("hold 1500000")
		fixture.transfers.download(try file("/down"))
		try await wait { fixture.transfers.transfers[0].transferred > 1_000_000 }
		try await fixture.server.order("hold 1500000")
		fixture.transfers.upload(source, to: "/")
		try await wait { fixture.transfers.transfers[1].transferred > 1_000_000 }

		try await fixture.server.order("lose")
		try await Task.sleep(for: .milliseconds(500))
		XCTAssertTrue(fixture.session.isConnected)
		XCTAssertEqual(fixture.transfers.transfers.map(\.failure), [nil, nil])
		XCTAssertNil(alerts.failure)

		try await fixture.server.order("drop")
		try await wait { !fixture.session.isConnected && !fixture.transfers.transfers.contains(where: \.isActive) }
		XCTAssertEqual(fixture.transfers.transfers.map(\.state), [.disconnected, .disconnected])

		fixture.session.reconnect()
		try await wait { fixture.transfers.unfinished.isEmpty }
		XCTAssertNil(alerts.failure)
		XCTAssertEqual(try Data(contentsOf: fixture.downloads.appending(path: "down")), content)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "up")), content)
	}

	/// The connection is lost when the client has sent everything, but the server has stored nothing.
	private func checkReconnectBeforeUploadArrives(_ fixture: Fixture, folder: String) async throws -> Transfer {
		let content = randomData(200_000)
		let source = try makeFolder("Source").appending(path: "up")
		let target = fixture.remote.appending(path: folder).appending(path: "up")
		let partial = target.appendingPathExtension("WiredTransfer")

		try content.write(to: source)
		// The handshake and the request get through, but no whole block of the content.
		try await fixture.server.order("hold 5000")
		fixture.transfers.upload(source, to: folder)

		let transfer = fixture.transfers.transfers[0]

		try await wait { transfer.transferred == 200_000 }
		try await fixture.server.order("drop")
		try await wait { !fixture.session.isConnected && !transfer.isActive }
		XCTAssertEqual(transfer.state, .disconnected)
		XCTAssertEqual(try LocalFile(reading: partial).size, 0)

		fixture.session.reconnect()
		try await wait { fixture.session.isConnected && !transfer.isActive && transfer.state != .queued }
		XCTAssertEqual(transfer.state, .finished, transfer.failure ?? "")
		XCTAssertNil(alerts.failure)
		XCTAssertEqual(try Data(contentsOf: target), content)
		XCTAssertNil(partial.kind)
		XCTAssertEqual(transfer.movedBytes, 400_000)

		return transfer
	}

	func testReconnectBeforeUploadArrives() async throws {
		let transfer = try await checkReconnectBeforeUploadArrives(try await start(), folder: "/")

		XCTAssertEqual(transfer.unconfirmedFileCount, 0)
	}

	/// The user can't see that nothing has arrived. Later, only servers of Wired 1.2 tell that it has.
	func testReconnectBeforeUploadArrivesInDropBox() async throws {
		let transfer = try await checkReconnectBeforeUploadArrives(try await start(login: "guest"), folder: "/Drop Box")

		XCTAssertEqual(transfer.unconfirmedFileCount, Self.usesExtendedServers ? 0 : 1)
	}

	/// Only the connection of the upload is lost before anything has arrived. The user starts it again at once.
	///
	/// A server of Wired 1.2 tells that the upload has failed. So nothing of it comes late, and a file that is there then is
	/// another one.
	func testUploadIsStartedAgain() async throws {
		let fixture = try await start()
		let content = randomData(200_000)
		let folder = try makeFolder("Source")

		fixture.transfers.recoveryDelays = []

		for (index, name) in ["never", "late"].enumerated() {
			let source = folder.appending(path: name)
			let target = fixture.remote.appending(path: name)
			let partial = target.appendingPathExtension("WiredTransfer")

			try content.write(to: source)
			try await fixture.server.order("swallow 5000")
			fixture.transfers.upload(source, to: "/")

			let transfer = fixture.transfers.transfers[index]

			try await wait { !transfer.isActive }
			XCTAssertEqual(transfer.state, .disconnected)
			XCTAssertEqual(transfer.failure?.contains("Connection Lost"), true)
			XCTAssertEqual(try LocalFile(reading: partial).size, 0)

			if name == "late" {
				try FileManager.default.removeItem(at: partial)
				try content.write(to: target)
			}

			fixture.transfers.start(transfer)
			try await wait { !transfer.isActive }

			if name == "late", Self.usesExtendedServers {
				XCTAssertEqual(transfer.state, .stopped)
				XCTAssertEqual(transfer.failure?.contains("File or Folder Exists"), true)
			} else {
				XCTAssertEqual(transfer.state, .finished, transfer.failure ?? "")
			}

			XCTAssertEqual(transfer.unconfirmedFileCount, 0)
			XCTAssertEqual(transfer.movedBytes, name == "late" ? 200_000 : 400_000)
			XCTAssertEqual(try Data(contentsOf: target), content)
		}
	}

	/// Uploads a file until its connection breaks, when the server has half of it.
	private func loseUpload(of source: URL, to folder: String, _ fixture: Fixture) async throws -> Transfer {
		try await fixture.server.order("cut 2000000")
		fixture.transfers.upload(source, to: folder)

		let transfer = try XCTUnwrap(fixture.transfers.transfers.last)

		try await wait { transfer.state == .disconnected || transfer.state == .recovering }
		alerts.dismiss()

		return transfer
	}

	/// Changes a file behind the part that servers compare.
	private func changeEnd(of file: URL) throws {
		let handle = try FileHandle(forWritingTo: file)

		try handle.seek(toOffset: 3_000_000)
		try handle.write(contentsOf: Data("changed".utf8))
		try handle.close()
	}

	private func checkIsOutdated(_ transfer: Transfer, partial: URL, of content: Data, line: UInt = #line) throws {
		XCTAssertEqual(transfer.state, .stopped, line: line)
		XCTAssertEqual(transfer.failure?.contains("changed after its upload had begun"), true, transfer.failure ?? "", line: line)
		XCTAssertEqual(transfer.failure?.contains("“\(partial.lastPathComponent)”"), true, transfer.failure ?? "", line: line)

		let part = try Data(contentsOf: partial)

		XCTAssertGreaterThan(part.count, LocalFile.checksumLength, line: line)
		XCTAssertTrue(content.starts(with: part), "the part on the server was changed", line: line)
		XCTAssertFalse(FileManager.default.fileExists(atPath: partial.deletingPathExtension().path), line: line)
	}

	/// The part on the server belongs to what the file was before. Without it, the user can send all of the new one.
	func testChangedUploadIsNotContinued() async throws {
		let fixture = try await start()
		let content = randomData(4_000_000)
		let folder = try makeFolder("Source")
		let changes: [(name: String, change: (URL) throws -> Void)] = [
			("date", { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: $0.path) }),
			("longer", { try (content + Data("more".utf8)).write(to: $0) }),
			("shorter", { try content.prefix(1_200_000).write(to: $0) }),
			("beginning", { try Data(content.reversed()).write(to: $0) }),
			("end", changeEnd),
		]

		fixture.transfers.recoveryDelays = []

		for (name, change) in changes {
			let source = folder.appending(path: name)
			let partial = fixture.remote.appending(path: "\(name).WiredTransfer")

			try content.write(to: source)

			let transfer = try await loseUpload(of: source, to: "/", fixture)

			try change(source)
			// As if all of it had been sent before.
			transfer.hasSentItem = name == "end"
			fixture.transfers.start(transfer)
			try await wait { !transfer.isActive }
			try checkIsOutdated(transfer, partial: partial, of: content)

			// It doesn't matter how often the user tries it.
			fixture.transfers.start(transfer)
			try await wait { !transfer.isActive }
			try checkIsOutdated(transfer, partial: partial, of: content)

			try await fixture.session.perform([.delete(path: "/\(name).WiredTransfer")])
			fixture.transfers.start(transfer)
			try await waitForEnd(of: transfer)
			XCTAssertEqual(transfer.unconfirmedFileCount, 0)
			XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: name)), try Data(contentsOf: source))
		}
	}

	/// The user doesn't have to do anything for the transfer to go on, so nobody would notice.
	func testChangedUploadDoesNotGoOnByItself() async throws {
		let fixture = try await start()
		let content = randomData(4_000_000)
		let folder = try makeFolder("Source")

		for name in Self.usesExtendedServers ? ["login", "recovery"] : ["login"] {
			let source = folder.appending(path: name)

			try content.write(to: source)
			fixture.transfers.recoveryDelays = name == "recovery" ? [.seconds(3)] : []

			let transfer = try await loseUpload(of: source, to: "/", fixture)

			try changeEnd(of: source)

			if name == "login" {
				try await fixture.server.order("drop")
				try await wait { !fixture.session.isConnected }
				fixture.session.reconnect()
			}

			try await wait { transfer.state == .stopped || transfer.state == .finished }
			try checkIsOutdated(transfer, partial: fixture.remote.appending(path: "\(name).WiredTransfer"), of: content)
			XCTAssertNotNil(alerts.failure)
			alerts.dismiss()
		}
	}

	/// The other files of the folder are not concerned, and follow when the user has decided.
	func testFileOfFolderChanges() async throws {
		let fixture = try await start()
		let content = randomData(4_000_000)
		let folder = try makeFolder("Source/Pages")

		for name in ["one", "three", "two"] {
			try content.write(to: folder.appending(path: name))
		}

		fixture.transfers.recoveryDelays = []
		try await fixture.server.order("cut 100000000 2000000")
		fixture.transfers.upload(folder, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await wait { !transfer.isActive }
		XCTAssertEqual(transfer.finishedFileCount, 1)

		// Only one of them has begun.
		for name in ["one", "three", "two"] {
			try changeEnd(of: folder.appending(path: name))
		}

		fixture.transfers.start(transfer)
		try await wait { !transfer.isActive }
		try checkIsOutdated(transfer, partial: fixture.remote.appending(path: "Pages/three.WiredTransfer"), of: content)
		XCTAssertEqual(try names(in: fixture.remote.appending(path: "Pages")), ["one", "three.WiredTransfer"])

		try await fixture.session.perform([.delete(path: "/Pages/three.WiredTransfer")])
		fixture.transfers.start(transfer)
		try await waitForEnd(of: transfer)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "Pages/one")), content)

		for name in ["three", "two"] {
			XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "Pages/\(name)")), try Data(contentsOf: folder.appending(path: name)))
		}
	}

	/// The user can't see there what the server has.
	func testChangedUploadInDropBox() async throws {
		let fixture = try await start(login: "guest")
		let content = randomData(4_000_000)
		let folder = try makeFolder("Source")

		fixture.transfers.recoveryDelays = []

		for name in ["beginning", "end"] {
			let source = folder.appending(path: name)

			try content.write(to: source)

			let transfer = try await loseUpload(of: source, to: "/Drop Box", fixture)

			if name == "beginning" {
				try Data(content.reversed()).write(to: source)
			} else {
				try changeEnd(of: source)
			}

			fixture.transfers.start(transfer)
			try await wait { !transfer.isActive }
			try checkIsOutdated(transfer, partial: fixture.remote.appending(path: "Drop Box/\(name).WiredTransfer"), of: content)
		}
	}

	/// The upload would continue what another one has left, but has to wait for hours.
	func testUploadChangesInQueue() async throws {
		let fixture = try await start()
		let folder = try makeFolder("Source")
		let content = randomData(4_000_000)

		try await limitUploads(fixture)

		for name in ["one", "two"] {
			try content.write(to: folder.appending(path: name))
		}

		try content.prefix(2_000_000).write(to: fixture.remote.appending(path: "two.WiredTransfer"))
		try await fixture.server.order("hold 500000")
		fixture.transfers.upload(folder.appending(path: "one"), to: "/")
		try await wait { fixture.transfers.transfers[0].state == .running }
		fixture.transfers.upload(folder.appending(path: "two"), to: "/")

		let second = fixture.transfers.transfers[1]

		try await wait { second.state == .queuedByServer(position: 1) }
		try changeEnd(of: folder.appending(path: "two"))
		try await fixture.server.order("release")
		try await wait { fixture.transfers.transfers.allSatisfy { !$0.isActive } }
		XCTAssertEqual(fixture.transfers.transfers[0].state, .finished)
		try checkIsOutdated(second, partial: fixture.remote.appending(path: "two.WiredTransfer"), of: content)
	}

	/// All of the file had arrived before it was changed, but the client doesn't know that yet.
	func testUploadChangesAfterItsEnd() async throws {
		// A server for Wired 1.2 tells that it has not arrived.
		guard !Self.usesExtendedServers else { return }

		let fixture = try await start()
		let content = randomData(200_000)
		let source = try makeFolder("Source").appending(path: "file")

		try content.write(to: source)
		fixture.transfers.recoveryDelays = []
		try await fixture.server.order("swallow 5000")
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		try await wait { !transfer.isActive }
		XCTAssertEqual(transfer.state, .disconnected)
		try FileManager.default.removeItem(at: fixture.remote.appending(path: "file.WiredTransfer"))
		try content.write(to: fixture.remote.appending(path: "file"))
		try randomData(100_000).write(to: source)
		fixture.transfers.start(transfer)
		try await waitForEnd(of: transfer)
		XCTAssertEqual(transfer.unconfirmedFileCount, 0)
		XCTAssertEqual(transfer.movedBytes, 200_000)
	}

	/// Only the connection of a transfer breaks, again and again. As long as it comes further, it goes on by itself. Less than
	/// 1 MB can't be continued.
	func testTransfersGoOnByThemselves() async throws {
		let fixture = try await start()
		let content = randomData(6_000_000)
		let source = try makeFolder("Source").appending(path: "up")

		try content.write(to: source)
		try content.write(to: fixture.remote.appending(path: "down"))
		fixture.transfers.recoveryDelays = [.seconds(1)]

		for direction in [Transfer.Direction.download, .upload] {
			// At first nothing arrives.
			try await fixture.server.order("cut 5000 1500000 1500000 1500000")

			switch direction {
			case .download: fixture.transfers.download(try file("/down", size: 6_000_000))
			case .upload: fixture.transfers.upload(source, to: "/")
			}

			let transfer = try XCTUnwrap(fixture.transfers.transfers.last)

			// A server for Wired 1.1 may have refused the rest.
			if direction == .upload, !Self.usesExtendedServers {
				try await wait { !transfer.isActive || transfer.state == .recovering }
				XCTAssertEqual(transfer.state, .disconnected)
				XCTAssertNotNil(alerts.failure)

				continue
			}

			try await wait { transfer.state == .recovering }
			XCTAssertTrue(transfer.statusDescription.hasPrefix("Connection Lost · "), transfer.statusDescription)
			try await waitForEnd(of: transfer)
			XCTAssertNil(alerts.failure)

			let result = direction == .download ? fixture.downloads.appending(path: "down") : fixture.remote.appending(path: "up")

			XCTAssertEqual(try Data(contentsOf: result), content)
		}
	}

	/// The connection breaks each time before anything has arrived. After some attempts, the user has to decide.
	func testTransfersGiveUp() async throws {
		let fixture = try await start()
		let content = randomData(200_000)
		let source = try makeFolder("Source").appending(path: "up")

		try content.write(to: source)
		try content.write(to: fixture.remote.appending(path: "down"))
		fixture.transfers.recoveryDelays = [.seconds(1), .seconds(1)]

		for direction in Self.usesExtendedServers ? [Transfer.Direction.download, .upload] : [.download] {
			// The client can send all of the upload.
			try await fixture.server.order("swallow 5000 5000 5000")

			switch direction {
			case .download: fixture.transfers.download(try file("/down", size: 200_000))
			case .upload: fixture.transfers.upload(source, to: "/")
			}

			let transfer = try XCTUnwrap(fixture.transfers.transfers.last)

			for count in 1...2 {
				try await wait { transfer.state == .recovering && transfer.lossCount == count }
				XCTAssertNil(alerts.failure)
			}

			try await wait { !transfer.isActive }
			XCTAssertEqual(transfer.state, .disconnected)
			XCTAssertEqual(alerts.failure?.title, "\(transfer.name): Connection Lost")
			alerts.dismiss()

			fixture.transfers.start(transfer)
			try await waitForEnd(of: transfer)

			let result = direction == .download ? fixture.downloads.appending(path: "down") : fixture.remote.appending(path: "up")

			XCTAssertEqual(try Data(contentsOf: result), content)
		}
	}

	/// Before a transfer goes on by itself, the user can stop it, and the connection of the user can end as well.
	func testRecoveryIsInterrupted() async throws {
		let fixture = try await start()
		let content = randomData(200_000)

		try content.write(to: fixture.remote.appending(path: "down"))
		fixture.transfers.recoveryDelays = [.seconds(600)]

		func lose() async throws -> Transfer {
			try await fixture.server.order("cut 100000")
			fixture.transfers.download(try file("/down", size: 200_000))

			let transfer = try XCTUnwrap(fixture.transfers.transfers.last)

			try await wait { transfer.state == .recovering }

			return transfer
		}

		let removed = try await lose()

		fixture.transfers.remove(removed)
		await removed.work?.value
		XCTAssertEqual(removed.state, .stopped)

		let transfer = try await lose()

		XCTAssertTrue(transfer.canPause)
		fixture.transfers.pause(transfer)
		await transfer.work?.value
		XCTAssertEqual(transfer.state, .paused)

		try await fixture.server.order("cut 5000")
		fixture.transfers.start(transfer)
		try await wait { transfer.state == .recovering }
		try await fixture.server.order("drop")
		try await wait { !fixture.session.isConnected && !transfer.isActive }
		XCTAssertEqual(transfer.state, .disconnected)

		fixture.session.reconnect()
		try await wait { transfer.state == .finished }
		XCTAssertNil(alerts.failure)
		XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(transfer.url)), content)
	}

	/// The server ends the connection itself, during the upload or after all of it was sent. That is no lost connection.
	func testFullDiskOfServer() async throws {
		try await checkFullDiskOfServer(isReset: false)
	}

	/// The same if the client only gets a reset and not what the server has said before. It looks like a lost connection then, so
	/// there is one more attempt.
	func testFullDiskOfServerWithReset() async throws {
		try await checkFullDiskOfServer(isReset: true)
	}

	private func checkFullDiskOfServer(isReset: Bool) async throws {
		let fixture = try await start()
		let volume = fixture.remote.appending(path: "Small")
		let folder = try makeFolder("Source")

		try mountSmallVolume(at: volume)
		try Data(count: 7_000_000).write(to: volume.appending(path: "filler"))
		// It would stay in the second one.
		fixture.transfers.recoveryDelays = isReset ? [.seconds(1), .seconds(600)] : [.seconds(600)]

		for (index, size) in [40_000_000, 1_500_000].enumerated() {
			let source = folder.appending(path: "up \(index)")
			let target = volume.appending(path: "up \(index)")

			try randomData(size).write(to: source)

			if isReset {
				try await fixture.server.order("reset 5000")
			}

			fixture.transfers.upload(source, to: "/Small")

			let transfer = fixture.transfers.transfers[index]
			var movedBytes: UInt64 = 0

			// A server for Wired 1.1 may have refused it.
			if isReset, Self.usesExtendedServers {
				try await wait { !transfer.isActive || transfer.state == .recovering }
				XCTAssertEqual(transfer.state, .recovering, "\(size)")
				XCTAssertNil(alerts.failure)
				movedBytes = transfer.movedBytes
				try await wait { transfer.state != .recovering }
			}

			try await wait { !transfer.isActive || transfer.state == .recovering }
			XCTAssertTrue([.stopped, .disconnected].contains(transfer.state), "\(size): \(transfer.state)")
			XCTAssertNotNil(alerts.failure)
			XCTAssertGreaterThan(transfer.movedBytes, movedBytes)
			XCTAssertNil(target.kind)
			alerts.dismiss()
			try? FileManager.default.removeItem(at: target.appendingPathExtension("WiredTransfer"))
		}
	}

	/// The rest of an upload is lost as well, and then somebody deletes the part that has arrived.
	func testPartOfUploadIsDeleted() async throws {
		let fixture = try await start()
		let content = randomData(40_000_000)
		let source = try makeFolder("Source").appending(path: "up")
		let partial = fixture.remote.appending(path: "up.WiredTransfer")

		try content.write(to: source)
		try content.prefix(2_000_000).write(to: partial)
		try await fixture.server.order("hold 1000000")
		fixture.transfers.upload(source, to: "/")

		let transfer = fixture.transfers.transfers[0]

		// As if all of it had been sent before.
		transfer.hasSentItem = true
		try await wait { transfer.transferred > 2_000_000 }
		try await fixture.server.order("drop")
		try await wait { !fixture.session.isConnected && !transfer.isActive }
		XCTAssertEqual(transfer.state, .disconnected)
		try FileManager.default.removeItem(at: partial)

		fixture.session.reconnect()
		try await wait { fixture.session.isConnected && !transfer.isActive && transfer.state != .queued }
		XCTAssertEqual(transfer.state, .finished, transfer.failure ?? "")
		XCTAssertEqual(transfer.unconfirmedFileCount, 0)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "up")), content)
	}

	/// The connection is lost before anything has arrived, or when only its end is missing.
	func testReconnectAtTheEndsOfDownload() async throws {
		let fixture = try await start()
		let content = randomData(200_000)

		try content.write(to: fixture.remote.appending(path: "down"))

		for (index, limit) in [5000, 200_000].enumerated() {
			try await fixture.server.order("hold \(limit)")
			fixture.transfers.download(try file("/down", size: 200_000))

			let transfer = fixture.transfers.transfers[index]

			try await wait { transfer.state == .running && transfer.transferred >= UInt64(max(limit - 40_000, 0)) }
			try await fixture.server.order("drop")
			try await wait { !fixture.session.isConnected && !transfer.isActive }
			XCTAssertEqual(transfer.state, .disconnected)

			fixture.session.reconnect()
			try await wait { fixture.session.isConnected && !transfer.isActive && transfer.state != .queued }
			XCTAssertEqual(transfer.state, .finished, transfer.failure ?? "")
			XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(transfer.url)), content)
		}

		XCTAssertNil(alerts.failure)
		XCTAssertEqual(try names(in: fixture.downloads), ["down", "down 2"])
	}

	func testCloseDuringTransfer() async throws {
		let fixture = try await start()

		try Data(count: 3_000_000).write(to: fixture.remote.appending(path: "file"))
		try await fixture.server.order("hold 1500000")
		fixture.transfers.download(try file("/file"))

		let transfer = fixture.transfers.transfers[0]

		try await wait { transfer.transferred > 1_000_000 }
		fixture.session.close()
		await transfer.work?.value
		XCTAssertEqual(transfer.state, .stopped)
		XCTAssertTrue(fixture.transfers.transfers.isEmpty)
		XCTAssertEqual(try names(in: fixture.downloads), ["file.WiredTransfer"])
		XCTAssertNil(alerts.failure)
	}

	/// Creates a volume for 8 MB, which goes away after the test.
	private func mountSmallVolume(at url: URL) throws {
		let image = try makeFolder("Image").appending(path: "disk.dmg")

		func run(_ arguments: String...) throws {
			let process = Process()

			process.executableURL = URL(filePath: "/usr/bin/hdiutil")
			process.arguments = arguments + ["-quiet"]
			try process.run()
			process.waitUntilExit()

			if process.terminationStatus != 0 {
				throw XCTSkip("hdiutil \(arguments[0]) failed")
			}
		}

		try run("create", "-size", "8m", "-fs", "HFS+", "-volname", "WiredMacTest", image.path)
		try run("attach", image.path, "-nobrowse", "-noautoopen", "-mountpoint", url.path)
		addTeardownBlock { try? run("detach", url.path, "-force") }
	}

	func testFullDisk() async throws {
		let fixture = try await start()
		let volume = try makeFolder("Disk").appending(path: "volume")

		try mountSmallVolume(at: volume)

		let filler = volume.appending(path: "filler")

		try Data(count: 5_000_000).write(to: filler)
		try Data(count: 4_000_000).write(to: fixture.remote.appending(path: "file"))
		fixture.session.settings.downloadFolder = volume
		fixture.transfers.download(try file("/file"))

		let transfer = fixture.transfers.transfers[0]

		try await wait { !transfer.isActive }
		XCTAssertEqual(transfer.state, .stopped)
		XCTAssertEqual(alerts.failure?.title, "file: File Not Accessible")

		try FileManager.default.removeItem(at: filler)
		fixture.transfers.start(transfer)
		try await waitForEnd(of: transfer)
		XCTAssertEqual(try Data(contentsOf: volume.appending(path: "file")).count, 4_000_000)
	}

	/// What a server would take for a part of an upload stays here.
	func testNamesOfUploads() async throws {
		let fixture = try await start()
		let folder = try makeFolder("Source/Album")

		for name in ["a.txt", "Icon\r", "b\u{7}", "c.WiredTransfer", "z.txt"] {
			try Data(name.utf8).write(to: folder.appending(path: name))
		}

		fixture.transfers.upload(folder.appending(path: "c.WiredTransfer"), to: "/")
		XCTAssertTrue(fixture.transfers.transfers.isEmpty)
		XCTAssertTrue(alerts.failure?.message.contains("not complete") == true)

		fixture.transfers.upload(folder, to: "/")
		try await waitForEnd(of: fixture.transfers.transfers[0])
		XCTAssertEqual(try names(in: fixture.remote.appending(path: "Album")), ["a.txt", "z.txt"])
		XCTAssertEqual(fixture.transfers.transfers[0].skippedFileCount, 2)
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

	/// Nothing is left of a preview that can't be shown.
	func testPreviewFails() async throws {
		let fixture = try await start()

		// The file is larger than the list has said.
		truncate(fixture.remote.appending(path: "readme.txt").path, 300_000_000)
		fixture.transfers.showPreview = { _, _ in XCTFail("this is too large") }
		fixture.transfers.preview(try file("/readme.txt", size: 13))

		let folder = try XCTUnwrap(fixture.transfers.transfers[0].destination?.deletingLastPathComponent())

		XCTAssertEqual(folder.kind, .folder)
		try await wait { self.alerts.failure != nil && folder.kind == nil }
		XCTAssertTrue(alerts.failure?.message.contains("too large") == true)
		XCTAssertTrue(fixture.transfers.transfers.isEmpty)

		// The application ends while a preview is loaded.
		try await fixture.server.order("hold 1000")
		try Data(count: 100_000).write(to: fixture.remote.appending(path: "other.txt"))
		fixture.transfers.preview(try file("/other.txt"))

		let other = fixture.transfers.transfers[0]
		let otherFolder = try XCTUnwrap(other.destination?.deletingLastPathComponent())

		try await wait { other.state == .running }
		fixture.transfers.removePreviews()
		XCTAssertNil(otherFolder.kind)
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
		session.transfers.recoveryDelays = [.milliseconds(10)]

		for name in ["far", "endless", "short", "refused", "queued"] {
			session.transfers.download(try file("/\(name)"))
		}

		let transfers = session.transfers.transfers

		try await wait { transfers.count(where: \.isActive) == 1 }
		XCTAssertEqual(transfers.map(\.state), [.stopped, .stopped, .disconnected, .stopped, .queuedByServer(position: 3)])
		XCTAssertEqual(try Data(contentsOf: downloads.appending(path: "endless.WiredTransfer")).count, 7000)
		XCTAssertEqual(try names(in: downloads), ["endless.WiredTransfer", "short.WiredTransfer"])

		// Names that are not in the folder are left out.
		session.files.loadIfNeeded()
		try await wait { session.files.listing.version != nil }
		XCTAssertEqual(Set(session.files.listing.files.map(\.name)), ["fine", "far", "endless", "short", "refused", "queued", "a\u{FFFD}b", "folder"])

		let source = try makeFolder("Source").appending(path: "far")

		try Data("content".utf8).write(to: source)
		session.transfers.removeFinished()
		session.transfers.transfers.forEach(session.transfers.remove)
		session.transfers.upload(source, to: "/")
		try await wait { session.transfers.transfers[0].state == .stopped }
	}

	/// The file has grown, but its server doesn't send the rest in time and doesn't close the connection either.
	func testLateContent() async throws {
		let session = try await logIn("Alex", to: try await startServer(.hostile))
		let downloads = try makeFolder("Downloads")

		session.settings.downloadFolder = downloads
		session.transfers.download(try file("/late"))
		try await wait { session.transfers.unfinished.isEmpty }
		XCTAssertEqual(try Data(contentsOf: downloads.appending(path: "late")).count, 14_000)
	}

	/// What the server says about its queue at the wrong moment.
	func testQueueOfServer() async throws {
		let server = try await startServer(.hostile)
		let session = try await logIn("Alex", to: server)
		let downloads = try makeFolder("Downloads")
		let transfers = session.transfers

		session.settings.downloadFolder = downloads

		// Those that the server refuses try it again when others have ended.
		transfers.download(try file("/slow"))
		transfers.download(try file("/full"))
		try await wait { transfers.transfers[1].state == .queued }
		XCTAssertEqual(transfers.transfers[0].isActive, true)
		try await wait { transfers.unfinished.isEmpty }

		// An error without a name can mean what the server had in its queue.
		transfers.download(try file("/failing"))
		try await wait { transfers.transfers[2].state == .queuedByServer(position: 1) }
		try await wait { transfers.unfinished.isEmpty }
		XCTAssertNil(alerts.failure)

		// The file is larger than it was at first.
		transfers.download(try file("/growing"))
		try await wait { transfers.unfinished.isEmpty }
		XCTAssertEqual(try Data(contentsOf: downloads.appending(path: "growing")).count, 14_000)
		XCTAssertEqual(transfers.transfers[3].size, 14_000)

		// Errors that answer other commands don't cost a transfer its place. It would be refused the second time.
		transfers.download(try file("/patient"))

		let patient = transfers.transfers[4]

		try await wait { patient.state == .queuedByServer(position: 1) }
		session.submit("Hello", in: session.publicChat)
		try await wait { self.alerts.failure != nil }
		alerts.dismiss()

		do {
			try await session.perform([.setComment("", path: "/fine")])
			XCTFail("no error")
		} catch let error as ServerError {
			XCTAssertEqual(error.code, .commandFailed)
		}

		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(patient.state, .queuedByServer(position: 1))
		transfers.remove(patient)

		// The connection ends just after the server has put the second file of the folder into its queue.
		transfers.download(try file("/pair", kind: .folder))

		let folder = transfers.transfers[4]

		try await wait { !session.isConnected }
		XCTAssertEqual(folder.state, .disconnected)
		try await Task.sleep(for: .milliseconds(600))
		XCTAssertEqual(folder.state, .disconnected)
		session.reconnect()

		// The third file leaves the queue at once, so its position must not be shown later.
		try await wait { folder.finishedFileCount == 2 && folder.state == .running && folder.transferred > 14_000 }
		try await Task.sleep(for: .milliseconds(700))
		XCTAssertEqual(folder.state, .running)
		try await waitForEnd(of: folder)
	}

	/// Lets the server put all uploads but one into its queue.
	private func limitUploads(_ fixture: Fixture) async throws {
		var account: UserAccount?

		try await fixture.session.perform([.readUser("admin")]) { message in
			if case .userAccount(let user) = message { account = user }
		}

		account?.privileges.uploadLimit = 1
		try await fixture.session.perform([.editUser(try XCTUnwrap(account))])
	}

	/// An error without a name that comes with the answers to other commands. The upload may be lost or not.
	func testDoubtfulFailures() async throws {
		let server = try await startServer(.scripted)
		var putReplies = ["401 /file|2"]
		var putCount = 0
		var hasPartialFile = true

		let answers = server.answer { command in
			switch command.prefix(while: { $0 != " " }) {
			case "PUT":
				putCount += 1

				return [putReplies.isEmpty ? "500 Command Failed" : putReplies.removeFirst()]
			case "STAT" where hasPartialFile: return ["402 /file.WiredTransfer|0|0|||x|"]
			case "STAT": return ["520 File Not Found"]
			case "MOVE", "NICK": return ["500 Command Failed"]
			default: return []
			}
		}

		defer { answers.cancel() }

		let session = try await logIn("Alex", to: server)
		let source = try makeFolder("Source").appending(path: "file")

		func move() async {
			do {
				try await session.perform([.move(from: "/a", to: "/b")])
				XCTFail("no error")
			} catch {
				XCTAssertEqual((error as? ServerError)?.code, .commandFailed)
			}
		}

		try await wait { session.privileges.viewDropBoxes }
		try Data("content".utf8).write(to: source)
		session.transfers.checkDelay = .milliseconds(300)
		session.transfers.upload(source, to: "/")

		let transfer = session.transfers.transfers[0]

		try await wait { transfer.state == .queuedByServer(position: 2) }

		// The server still has it, which it is asked again until it says something about the upload.
		await move()
		try await wait { putCount == 3 }
		XCTAssertEqual(transfer.state, .queuedByServer(position: 2))
		putReplies = ["401 /file|1"]
		try await wait { transfer.state == .queuedByServer(position: 1) }

		let count = putCount

		try await Task.sleep(for: .milliseconds(600))
		XCTAssertEqual(putCount, count)

		// It was lost, and gets a new place.
		putReplies = ["401 /file|5"]
		await move()
		try await wait { transfer.state == .queuedByServer(position: 5) }

		// A nick never fails like this, so the error is only about the upload.
		alerts.dismiss()
		putReplies = ["401 /file|4"]
		session.submit("/nick Lex", in: session.publicChat)
		try await wait { transfer.state == .queuedByServer(position: 4) }
		XCTAssertNil(alerts.failure)

		// It can't be done any more.
		hasPartialFile = false
		await move()
		try await wait { transfer.state == .stopped }
		XCTAssertTrue(transfer.canStart)
	}

	/// The same with a real server, which keeps the place in its queue.
	func testQueuedUploadKeepsItsPlace() async throws {
		let fixture = try await start()
		let session = fixture.session

		try await limitUploads(fixture)

		let folder = try makeFolder("Source")
		let content = randomData(3_000_000)

		for name in ["one", "two"] {
			try content.write(to: folder.appending(path: name))
		}

		try await fixture.server.order("hold 500000")
		fixture.transfers.upload(folder.appending(path: "one"), to: "/")
		try await wait { fixture.transfers.transfers[0].state == .running }
		fixture.transfers.checkDelay = .milliseconds(200)
		fixture.transfers.upload(folder.appending(path: "two"), to: "/")

		let second = fixture.transfers.transfers[1]

		try await wait { second.state == .queuedByServer(position: 1) }

		do {
			try await session.perform([.say(Chat.publicID, FormattedText(String(repeating: "x", count: 100_000)))])
			XCTFail("no error")
		} catch {
			XCTAssertEqual((error as? ServerError)?.code, Self.usesExtendedServers ? .contentRefused : .commandFailed)
		}

		// Longer than some checks take.
		try await Task.sleep(for: .seconds(3))
		XCTAssertEqual(second.state, .queuedByServer(position: 1))
		try await fixture.server.order("release")
		try await waitForEnd(of: second)
		XCTAssertEqual(try Data(contentsOf: fixture.remote.appending(path: "two")), content)
		XCTAssertNil(alerts.failure)
	}

	/// The connection ends at any moment while the files are being looked at.
	func testLostConnectionWhileListing() async throws {
		let fixture = try await start()
		let folder = try makeFolder("Source/Many")

		for index in 0..<3000 {
			XCTAssertTrue(FileManager.default.createFile(atPath: folder.appending(path: "\(index)").path, contents: nil))
		}

		for delay in stride(from: 0, to: 200, by: 5) {
			fixture.transfers.upload(folder, to: "/")

			let transfer = fixture.transfers.transfers[0]

			try await Task.sleep(for: .milliseconds(delay))

			// From here on files are moving, which may still come to its end.
			if transfer.isListed {
				fixture.transfers.remove(transfer)
				break
			}

			fixture.transfers.connectionEnded()
			await transfer.work?.value
			XCTAssertTrue(transfer.state == .disconnected, "\(delay) ms: \(transfer.state)")
			fixture.transfers.remove(transfer)
		}

		// Whatever still arrives must not wake it up.
		let transfer = Transfer(upload: folder, to: "/Many")

		transfer.change(to: .requested)
		transfer.change(to: .disconnected)
		transfer.finishListing(TransferListing(items: []))
		transfer.change(to: .queuedByServer(position: 1))
		transfer.begin(size: 1, offset: 0, progress: TransferProgress())
		XCTAssertEqual(transfer.state, .disconnected)
		XCTAssertFalse(transfer.isListed)
	}

	/// The connection ends when everything is known about the files, but the transfer has not heard about it.
	func testLostConnectionAfterListing() async throws {
		let fixture = try await start()
		let last = "folder \(String(repeating: "z", count: 20))"

		for index in 0..<500 {
			try FileManager.default.createDirectory(at: fixture.remote.appending(path: "many/\(index)"), withIntermediateDirectories: true)
		}

		try FileManager.default.createDirectory(at: fixture.remote.appending(path: "many/\(last)"), withIntermediateDirectories: true)
		try Data("content".utf8).write(to: fixture.remote.appending(path: "many/file"))
		fixture.transfers.download(try file("/many", kind: .folder))

		let transfer = fixture.transfers.transfers[0]
		let folder = fixture.downloads.appending(path: "many")

		while folder.kind == nil {
			await Task.yield()
		}

		// The transfer can't go on before this function waits for something.
		while try names(in: folder).count < 501 {}

		usleep(200_000)
		XCTAssertEqual(transfer.state, .listing)
		fixture.transfers.connectionEnded()
		await transfer.work?.value
		XCTAssertEqual(transfer.state, .disconnected)
		XCTAssertFalse(transfer.isListed)

		fixture.transfers.connectionBegan()
		try await waitForEnd(of: transfer)
		XCTAssertEqual(try Data(contentsOf: folder.appending(path: "file")), Data("content".utf8))
	}

	/// The same with a single file, at each step of the work.
	func testLostConnectionBeforeUpload() async throws {
		let server = try await startServer(.scripted)
		// It never gives a ticket.
		let answers = server.answer { _ in [] }

		defer { answers.cancel() }

		let session = try await logIn("Alex", to: server)
		let source = try makeFolder("Source").appending(path: "source")

		try Data("content".utf8).write(to: source)
		session.settings.checksResourceForks = false

		for count in 0..<20 {
			session.transfers.upload(source, to: "/")

			let upload = session.transfers.transfers[0]

			for _ in 0..<count {
				await Task.yield()
			}

			// The work in the other thread ends meanwhile, but nothing else can go on.
			usleep(10_000)
			session.transfers.connectionEnded()
			await upload.work?.value
			XCTAssertEqual(upload.state, .disconnected, "\(count)")
			session.transfers.remove(upload)
		}
	}

	/// A transfer that is removed while it waits for its own last attempt doesn't stop the others.
	func testRemoveAfterPause() async throws {
		let fixture = try await start()

		try Data(count: 3_000_000).write(to: fixture.remote.appending(path: "file"))
		try await fixture.server.order("hold 1500000")
		fixture.transfers.download(try file("/file"))

		let transfer = fixture.transfers.transfers[0]

		try await wait { transfer.transferred > 1_000_000 }
		fixture.transfers.pause(transfer)
		fixture.transfers.start(transfer)
		fixture.transfers.remove(transfer)
		fixture.transfers.download(try file("/file"))
		try await waitForEnd(of: fixture.transfers.transfers[0])
		XCTAssertEqual(try names(in: fixture.downloads), ["file"])
	}

	/// The server never answers the first question.
	func testRemoveWithoutAnswer() async throws {
		let server = try await startServer(.scripted)
		let answers = server.answer { _ in [] }
		let session = try await logIn("Alex", to: server)

		try await wait { !session.news.isLoading }
		answers.cancel()
		// The task that answers is still waiting for a command.
		session.submit("last", in: session.publicChat)
		_ = await answers.result
		session.settings.downloadFolder = try makeFolder("Downloads")
		session.transfers.download(try file("/first"))
		while let command = await server.nextCommand(), command != "STAT /first" {}
		session.transfers.remove(session.transfers.transfers[0])
		session.transfers.download(try file("/second"))
		while let command = await server.nextCommand(), command != "STAT /second" {}
	}

	// MARK: - Plans

	/// Files with the same name from two servers would be written to the same partial file.
	func testReservedPaths() throws {
		let paths = ReservedPaths()
		let first = Transfer(download: try file("/same.bin")), second = Transfer(download: try file("/folder", kind: .folder))
		let third = Transfer(download: try file("/same.bin"))

		XCTAssertTrue(paths.reserve(URL(filePath: "/Downloads/same.bin"), for: first))
		XCTAssertFalse(paths.reserve(URL(filePath: "/Downloads/SAME.bin"), for: third))
		XCTAssertTrue(paths.reserve(URL(filePath: "/Downloads/folder"), for: second))
		XCTAssertFalse(paths.reserve(URL(filePath: "/Downloads/folder/sub/data.bin"), for: third))
		paths.release(second)
		XCTAssertTrue(paths.reserve(URL(filePath: "/Downloads/folder/sub/data.bin"), for: third))
		XCTAssertFalse(paths.reserve(URL(filePath: "/Downloads/folder"), for: second))
	}

	func testOrderOfQueue() async throws {
		let fixture = try await start()
		let transfers = fixture.transfers

		fixture.session.settings.queuesTransfers = true

		// None of them exists, and an error does not start the next one before the test looks.
		for name in ["a", "b", "c"] {
			transfers.download(try file("/\(name)", size: 1))
		}

		let names = { transfers.transfers.map(\.name) }
		let last = transfers.transfers[2]

		XCTAssertFalse(transfers.canMove(last, up: false))
		transfers.move(last, up: false)
		XCTAssertEqual(names(), ["a", "b", "c"])
		transfers.move(last, up: true)
		XCTAssertEqual(names(), ["a", "c", "b"])
		transfers.move(last, up: true)
		XCTAssertEqual(names(), ["c", "a", "b"])
		XCTAssertFalse(transfers.canMove(last, up: true))
		transfers.move(last, up: false)
		XCTAssertEqual(names(), ["a", "c", "b"])
		transfers.selection = last.id
		XCTAssertTrue(transfers.selected === last)
		transfers.remove(transfers.transfers[0])
		XCTAssertEqual(transfers.selection, last.id)
		transfers.remove(last)
		XCTAssertNil(transfers.selection)
	}

	func testPlans() async throws {
		let folder = try makeFolder("Folder")
		let long = String(repeating: "a", count: 250)
		let files = try [
			file("/x/one", size: .max), file("/x/two", size: .max), file("/x/\(long)"), file("/x/\(long)\(long)", kind: .folder),
			file("/x/\(long)\(long)/three"), file("/x/four", size: .max),
		]

		try Data().write(to: folder.appending(path: "one"))
		try Data().write(to: folder.appending(path: "two"))

		let plan = try DownloadPlan(files, of: "/x", into: folder)

		XCTAssertEqual(plan.finishedCount, 2)
		XCTAssertEqual(plan.skippedCount, 3)
		XCTAssertEqual(plan.items.map(\.remotePath), ["/x/four"])

		// Sizes that no file has must not crash the application.
		let transfer = Transfer(download: try file("/x", kind: .folder))

		transfer.change(to: .requested)
		transfer.finishListing(TransferListing(items: plan.items + plan.items, finishedCount: plan.finishedCount, finishedSize: plan.finishedSize))
		transfer.begin(size: .max, offset: .max, progress: TransferProgress())
		transfer.measure()
		transfer.finishItem()
		XCTAssertFalse(transfer.statusDescription.isEmpty)

		let cancellation = Cancellation()

		cancellation.cancel()
		XCTAssertThrowsError(try DownloadPlan(files, of: "/x", into: folder, cancellation: cancellation)) { XCTAssertTrue($0 is CancellationError) }
		XCTAssertThrowsError(try UploadPlan(folder, to: "/x", cancellation: cancellation)) { XCTAssertTrue($0 is CancellationError) }
	}

	/// The time must not grow with the square of the number of files.
	func testThousandsOfFiles() async throws {
		let items = (0..<100_000).map { TransferItem(remotePath: "/folder/\($0)", url: URL(filePath: "/tmp/\($0)"), size: 1) }
		let transfer = Transfer(download: try file("/folder", kind: .folder))
		let clock = ContinuousClock()

		transfer.change(to: .requested)
		transfer.finishListing(TransferListing(items: items))

		XCTAssertLessThan(clock.measure {
			for _ in items {
				transfer.begin(size: 1, offset: 0, progress: TransferProgress())
				transfer.finishItem()
			}
		}, .seconds(5))
		XCTAssertNil(transfer.currentItem)
		XCTAssertEqual(transfer.transferred, 100_000)

		let fixture = try await start()
		let files = try (0..<5000).map { try file("/some/folder/\($0)") }

		fixture.session.settings.queuesTransfers = true
		XCTAssertLessThan(clock.measure { files.forEach(fixture.transfers.download) }, .seconds(2))
		XCTAssertEqual(fixture.transfers.transfers.count, 5000)
		fixture.transfers.download(try file("/some", kind: .folder))
		fixture.transfers.download(try file("/some/folder/7/below"))
		XCTAssertEqual(fixture.transfers.transfers.count, 5000)
	}

	// MARK: - Certificates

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
