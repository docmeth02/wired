import AppKit
import WiredServerModel
import XCTest

@testable import WiredServerKit

private final class Spy: NSObject {
	var wasAsked = false

	@objc func quit() {
		wasAsked = true
	}
}

private final class ButtonSpy: NSObject {
	private(set) var title: String?

	@objc func press(_ button: NSButton) {
		title = button.title
	}
}

final class ModelTests: ServerAppTestCase {
	func testFirstStart() async throws {
		let model = makeModel()

		XCTAssertTrue(model.save(), "nothing to save before there is a folder")
		model.open()
		XCTAssertEqual(model.progress, "Creating the server folder…")
		XCTAssertEqual(model.mayQuit(), .later, "not half way")

		var hasFinished = false

		model.finishQuitting = { hasFinished = true }
		try await wait { model.isLoaded && hasFinished }
		XCTAssertNil(model.progress)
		XCTAssertTrue(read("etc/wired.conf").contains("port = 2000"), "first start creates the folder")
		XCTAssertEqual(prompter.passwordRequests, ["admin"])
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
		XCTAssertTrue(model.config.isRead)
		XCTAssertFalse(model.status.version.isEmpty)
		XCTAssertTrue(model.status.isAvailable)
		XCTAssertEqual(model.config.certificate, .missing)
		XCTAssertEqual(model.config.transferPort, "2001")
	}

	func testImport() async throws {
		let old = folder.appending(path: "Old")

		try FileManager.default.createDirectory(at: old.appending(path: "etc"), withIntermediateDirectories: true)
		try "name = Old Server\nport = 4000\n".write(to: old.appending(path: "etc/wired.conf"), atomically: true, encoding: .utf8)
		prompter.agreements = [.importInstallation(path: old.path)]

		let model = makeModel(oldInstallationPath: old.path)

		model.open()
		XCTAssertEqual(model.progress, "Copying the existing server…")
		try await wait { model.isLoaded }
		XCTAssertEqual(model.config.name, "Old Server")
		XCTAssertEqual(model.config.port, "4000")
		XCTAssertEqual(prompter.questions, [.importInstallation(path: old.path)])
	}

	/// The application ends if the folder cannot be created.
	func testFailedInstallation() async throws {
		let model = makeModel()
		var hasQuit = false

		model.quit = { hasQuit = true }
		chmod(folder.path, 0o500)
		model.open()
		try await wait { hasQuit }
		chmod(folder.path, 0o700)
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertFalse(model.isLoaded)
	}

	func testSettingsAreOnlyWrittenWhenTheyChange() async throws {
		try WCInstaller.installDefaults()
		// Values that the pages cannot show exactly.
		try write(read("etc/wired.conf") + "bandwidth = 1234\ntotal download speed = 1500\nnews limit = 0\nindex time = 7\nhistory time = 5400\n"
			+ "tracker = wiredtracker://a.example.com:3000/Music\ntracker = nonsense\n", to: "etc/wired.conf")

		let model = try await openModel()
		let config = model.config
		let file = read("etc/wired.conf")

		XCTAssertEqual([config.chatDays, config.chatSize], ["1", "50"])
		XCTAssertNil(config.bandwidth)
		XCTAssertEqual(config.downloadSpeed, "1")
		XCTAssertEqual(config.trackers.map(\.host).suffix(2), ["a.example.com:3000", "nonsense"])
		XCTAssertTrue(model.save())
		XCTAssertEqual(read("etc/wired.conf"), file)

		// Only the line of the setting changes.
		for (name, setting) in [("legacy tls", \ConfigModel.allowsLegacyTLS), ("show addresses", \.showsAddresses)] {
			for value in [true, false] {
				let before = read("etc/wired.conf")

				config[keyPath: setting] = value
				XCTAssertTrue(model.save())

				let changed = Set(read("etc/wired.conf").split(separator: "\n")).symmetricDifference(before.split(separator: "\n"))

				XCTAssertEqual(changed.filter { !$0.contains(name) }, [])
				XCTAssertTrue(changed.contains("\(name) = \(value ? "yes" : "no")"))
			}
		}

		XCTAssertTrue(read("etc/wired.conf").contains("\nbandwidth = 1234\n"))
		XCTAssertTrue(read("etc/wired.conf").contains("\ntotal download speed = 1500\n"))
	}

	func testStoredChat() async throws {
		let model = try await openModel()
		let config = model.config

		func check(_ time: String?, _ size: String?, line: UInt = #line) {
			XCTAssertTrue(model.save(), line: line)

			let lines = read("etc/wired.conf").split(separator: "\n").filter { $0.hasPrefix("history ") }

			XCTAssertEqual(Set(lines.map(String.init)), Set([time.map { "history time = \($0)" }, size.map { "history size = \($0)" }].compactMap(\.self)),
				line: line)
		}

		XCTAssertTrue(config.storesChat)
		XCTAssertEqual([config.chatDays, config.chatSize], ["7", "50"])
		config.chatDays = "30"
		config.chatSize = "200"
		check("2592000", "200000000")
		config.storesChat = false
		check("0", "200000000")
		XCTAssertEqual(config.chatDays, "7")
		config.storesChat = true
		check("604800", "200000000")
		// The defaults of the server.
		config.chatDays = ""
		config.chatSize = "none"
		check(nil, nil)
		XCTAssertEqual([config.chatDays, config.chatSize], ["7", "50"])
	}

	func testPictures() async throws {
		let model = try await openModel()
		let config = model.config
		let keys = ["pictures", "picture size", "message pictures", "picture space", "attachments"]

		func check(_ values: String?..., line: UInt = #line) {
			XCTAssertTrue(model.save(), line: line)

			let lines = read("etc/wired.conf").split(separator: "\n").map(String.init)

			XCTAssertEqual(keys.map { key in lines.first { $0.hasPrefix(key + " = ") }?.dropFirst(key.count + 3) }.map { $0.map(String.init) },
				values, line: line)
		}

		// An older file has none of them, and gets none if nothing changes.
		try write(read("etc/wired.conf").split(separator: "\n").filter { line in !keys.contains { line.hasPrefix($0 + " = ") } }
			.joined(separator: "\n") + "\n", to: "etc/wired.conf")
		model.reload()
		XCTAssertTrue(config.allowsPictures && config.limitsPictures && config.addsPicturesToFiles)
		XCTAssertEqual([config.pictureSize, config.messagePictures, config.pictureSpace], ["10", "4", "1000"])
		check(nil, nil, nil, nil, nil)
		config.pictureSize = "20"
		config.messagePictures = "8"
		config.pictureSpace = "5000"
		check(nil, "20000000", "8", "5000000000", nil)
		config.limitsPictures = false
		config.allowsPictures = false
		config.addsPicturesToFiles = false
		check("no", "20000000", "8", "0", "no")
		XCTAssertFalse(config.limitsPictures)
		XCTAssertEqual(config.pictureSpace, "1000")
		config.limitsPictures = true
		config.allowsPictures = true
		config.messagePictures = "many"
		check("yes", "20000000", nil, "1000000000", "no")
		XCTAssertEqual(config.messagePictures, "4")
		config.pictureSize = "500"
		config.messagePictures = "99"
		check("yes", "100000000", "16", "1000000000", "no")
		XCTAssertEqual([config.pictureSize, config.messagePictures], ["100", "16"])
		// The same once more changes nothing, but the page must not say something else.
		config.pictureSize = "600"
		config.messagePictures = "99"
		check("yes", "100000000", "16", "1000000000", "no")
		XCTAssertEqual([config.pictureSize, config.messagePictures], ["100", "16"])
		// A picture that is larger than the space is refused.
		config.pictureSpace = "50"
		check("yes", "50000000", "16", "50000000", "no")
		XCTAssertEqual(config.pictureSize, "50")
	}

	/// The pages show what the server does, also with values that they would not write.
	func testUnusualValues() async throws {
		let model = try await openModel()
		let config = model.config
		let file = read("etc/wired.conf").split(separator: "\n").filter { !$0.contains("picture") && !$0.hasPrefix("attachments") && !$0.hasPrefix("history") }
			.joined(separator: "\n") + "\n"

		func use(_ lines: String...) throws {
			try write(file + lines.map { $0 + "\n" }.joined(), to: "etc/wired.conf")
			model.reload()
		}

		try use("pictures =", "attachments =", "picture space =", "picture size =", "message pictures =", "history time =")
		XCTAssertEqual([config.allowsPictures, config.addsPicturesToFiles, config.limitsPictures, config.storesChat], [false, false, false, false])
		XCTAssertEqual([config.pictureSize, config.messagePictures], ["10", "4"])
		try use("pictures = no", "picture size = 900000000", "message pictures = 20", "picture space = 20000000", "history time = 9999999999")
		XCTAssertEqual([config.pictureSize, config.messagePictures, config.pictureSpace, config.chatDays], ["20", "16", "20", "49710"])

		let saved = read("etc/wired.conf")

		XCTAssertTrue(model.save())
		XCTAssertEqual(read("etc/wired.conf"), saved, "nothing was changed")
	}

	/// The server would not start with a number that it can't read.
	func testNumbersOfTheServer() async throws {
		let model = try await openModel()
		let config = model.config
		let huge = "99999999999999999999"

		for value in [huge, "3000000", "5000000", "5000000000", "-5", "many", "0"] {
			(config.totalDownloads, config.clientDownloads, config.downloadSpeed) = (value, value, value)
			(config.totalUploads, config.clientUploads, config.uploadSpeed) = (value, value, value)
			(config.limitsNews, config.newsLimit, config.storesChat, config.chatDays, config.chatSize) = (true, value, true, value, value)
			(config.limitsPictures, config.pictureSpace, config.pictureSize, config.messagePictures) = (true, value, value, value)
			XCTAssertTrue(model.save())
			XCTAssertEqual(try check(), "", value)
		}

		// The same as before changes nothing, but the page must not say something else.
		config.totalDownloads = "-5"
		XCTAssertTrue(model.save())
		XCTAssertEqual(config.totalDownloads, "0")

		// What an earlier version has saved.
		try write(read("etc/wired.conf").split(separator: "\n").filter { !$0.hasPrefix("total ") }.joined(separator: "\n")
			+ "\ntotal downloads = 5000000000\ntotal uploads = many\ntotal upload speed = -2147483648\n", to: "etc/wired.conf")
		model.reload()
		XCTAssertNotEqual(try check(), "")
		XCTAssertTrue(model.save())
		XCTAssertEqual(try check(), "")
		XCTAssertEqual([config.totalDownloads, config.totalUploads, config.uploadSpeed], ["4294967295", "10", ""])
		config.uploadSpeed = "3000000"
		XCTAssertTrue(model.save())
		XCTAssertEqual(config.uploadSpeed, "2097151")

		// One that only looks unusual stays.
		try write(read("etc/wired.conf").replacingOccurrences(of: "total downloads = 4294967295", with: "total downloads = 0x10"), to: "etc/wired.conf")
		model.reload()
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("etc/wired.conf").contains("\ntotal downloads = 0x10\n"))

		// Unlimited, or more than fits into 32 bits.
		(config.pictureSpace, config.chatSize) = ("5000000", "8000")
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("etc/wired.conf").contains("\npicture space = 5000000000000\n"))
		XCTAssertEqual(try check(), "")
		XCTAssertEqual(config.pictureSpace, "5000000")
		XCTAssertTrue(prompter.errors.isEmpty)

		// One for which there is no better one.
		let port = config.port

		for value in ["70000", "65535", "", "ten"] {
			config.port = value
			XCTAssertFalse(model.save())
			XCTAssertEqual(config.port, port)
		}

		XCTAssertEqual(prompter.errors.count, 4)
		XCTAssertTrue(model.save())
		XCTAssertEqual(try check(), "")
	}

	/// What the server says about the configuration.
	private func check() throws -> String {
		let process = Process(), pipe = Pipe()

		process.executableURL = URL(filePath: WCServer.shared().executablePath())
		process.arguments = ["-t", "-D", "-d", path(""), "-f", path("etc/wired.conf")]
		process.standardError = pipe
		process.standardOutput = pipe
		try process.run()

		let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

		process.waitUntilExit()

		return process.terminationStatus == 0 ? "" : output
	}

	/// A setting that is changed and changed back is not added to a file without it.
	func testChangeThatIsTakenBack() async throws {
		let model = try await openModel()
		let file = read("etc/wired.conf").split(separator: "\n").filter { !$0.hasPrefix("connects time") && !$0.hasPrefix("pictures") }
			.joined(separator: "\n") + "\n"

		try write(file, to: "etc/wired.conf")
		model.reload()
		model.config.connectsTime = .off
		model.config.allowsPictures = false
		try write(file + "# theirs\n", to: "etc/wired.conf")
		model.reload()
		model.config.connectsTime = .hours(720)
		model.config.allowsPictures = true
		XCTAssertTrue(model.save())
		XCTAssertEqual(read("etc/wired.conf"), file + "# theirs\n")
	}

	func testKeptLogins() async throws {
		try WCInstaller.installDefaults()

		let model = try await openModel()
		let config = model.config

		func check(_ value: String?, line: UInt = #line) {
			XCTAssertTrue(model.save(), line: line)
			XCTAssertEqual(read("etc/wired.conf").split(separator: "\n").filter { $0.hasPrefix("connects time =") }.map(String.init),
				[value.map { "connects time = \($0)" }].compactMap(\.self), line: line)
		}

		XCTAssertEqual(config.connectsTime, .hours(720))
		XCTAssertTrue(ConfigModel.KeptTime.choices.contains(config.connectsTime))

		for (time, value) in [(ConfigModel.KeptTime.unlimited, "unlimited"), (.off, "0"), (.hours(48), "48")] {
			config.connectsTime = time
			check(value)
			XCTAssertEqual(config.connectsTime, time)
		}

		// What another program has written stays until the user changes it.
		for (value, time) in [("5", ConfigModel.KeptTime.hours(5)), ("soon", .off), ("-1", .off), ("+5", .off), ("", .off),
			("3000000000000000", .hours(1_000_000)), ("99999999999999999999", .hours(1_000_000)), ("unlimited", .unlimited)] {
			try write(read("etc/wired.conf").replacing(/connects time = .*/, with: "connects time = \(value)"), to: "etc/wired.conf")
			model.reload()
			XCTAssertEqual(config.connectsTime, time)
			check(value)
		}

		try write(read("etc/wired.conf").replacing(/connects time = .*/, with: ""), to: "etc/wired.conf")
		model.reload()
		XCTAssertEqual(config.connectsTime, .hours(720))
		check(nil)
	}

	func testKeptEvents() async throws {
		try WCInstaller.installDefaults()

		let model = try await openModel()

		XCTAssertEqual(model.config.eventsTime, .hours(720))
		model.config.eventsTime = .off
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("etc/wired.conf").contains("\nevents time = 0\n"))
		XCTAssertTrue(read("etc/wired.conf").contains("\nconnects time = 720\n"))
		try write(read("etc/wired.conf").replacing("\nevents time = 0\n", with: "\n"), to: "etc/wired.conf")
		model.reload()
		XCTAssertEqual(model.config.eventsTime, .hours(720))
	}

	func testNewAccounts() async throws {
		try WCInstaller.installDefaults()

		let model = try await openModel()
		let config = model.config

		func check(_ value: String?, line: UInt = #line) {
			XCTAssertTrue(model.save(), line: line)
			XCTAssertEqual(read("etc/wired.conf").split(separator: "\n").filter { $0.hasPrefix("new accounts =") }.map(String.init),
				[value.map { "new accounts = \($0)" }].compactMap(\.self), line: line)
		}

		XCTAssertEqual(config.newAccountsGroup, "Members")
		XCTAssertEqual(config.registration, .invite)
		config.registration = .open
		check("open")
		config.registration = .approval
		check("approval")
		config.registration = .off
		check("off")
		config.registration = .invite
		check("invite")

		// An older file has none, and the server turns it off for what it doesn't know.
		try write(read("etc/wired.conf").replacingOccurrences(of: "\nnew accounts = invite", with: ""), to: "etc/wired.conf")
		model.reload()
		XCTAssertEqual(config.registration, .invite)
		check(nil)
		try write(read("etc/wired.conf") + "new accounts = everybody\n", to: "etc/wired.conf")
		model.reload()
		XCTAssertEqual(config.registration, .off)
		check("everybody")
		try write(read("etc/wired.conf").replacingOccurrences(of: "new accounts = everybody", with: "new accounts ="), to: "etc/wired.conf")
		model.reload()
		XCTAssertEqual(config.registration, .off)
	}

	/// Also when saving failed in between.
	func testChangesTakenBack() async throws {
		try WCInstaller.installDefaults()
		try write(read("etc/wired.conf") + "total download speed = 1500\n", to: "etc/wired.conf")

		let model = try await openModel()
		let config = model.config
		let name = config.name, file = read("etc/wired.conf")

		config.name = "Other"
		config.downloadSpeed = "9"
		chmod(path("etc"), 0o500)
		XCTAssertFalse(model.save())
		chmod(path("etc"), 0o700)
		XCTAssertEqual(prompter.errors.count, 1)
		config.name = name
		config.downloadSpeed = "1"
		config.usesBonjour.toggle()
		XCTAssertTrue(model.save())

		let changed = Set(read("etc/wired.conf").split(separator: "\n")).symmetricDifference(file.split(separator: "\n"))

		XCTAssertEqual(changed.filter { !$0.contains("zeroconf") }, [])
	}

	func testSettings() async throws {
		let model = try await openModel()
		let config = model.config

		config.name = "Tëst Server"
		config.serverDescription = "Field recordings"
		config.usesBonjour = true
		config.totalDownloads = "5"
		config.clientDownloads = "2"
		config.downloadSpeed = "100"
		config.totalUploads = "6"
		config.clientUploads = "3"
		config.uploadSpeed = "0"
		config.registersWithTrackers = true
		config.url = "wired://harbor.example.com/"
		config.bandwidth = 32000
		config.trackers = [ConfigModel.Tracker(url: "wiredtracker:///"), ConfigModel.Tracker(url: "wiredtracker:///")]
		config.trackers[1].host = "tracker.example.com"
		config.trackers[1].category = "Regional/Europe"
		config.searchesIndex = true
		config.index = .hourly
		config.showsInvisibleFiles = true
		config.showsDotFiles = true
		config.limitsNews = true
		config.newsLimit = "50"
		config.files = folder.path
		XCTAssertTrue(model.save())

		let file = read("etc/wired.conf")

		for line in ["name = Tëst Server", "description = Field recordings", "zeroconf = yes", "total downloads = 5", "client downloads = 2",
			"total download speed = 102400", "total uploads = 6", "client uploads = 3", "register = yes", "url = wired://harbor.example.com/",
			"bandwidth = 32000", "tracker = wiredtracker:///", "tracker = wiredtracker://tracker.example.com/Regional/Europe",
			"search method = index", "index = files.index", "index time = 3600", "show invisible files = yes", "show dot files = yes",
			"news limit = 50", "files = \(folder.path)"] {
			XCTAssertTrue(file.contains("\n\(line)\n"), "no \(line)")
		}

		XCTAssertEqual(config.trackers.map(\.category), ["", "Regional/Europe"])

		config.index = .disabled
		config.limitsNews = false
		config.trackers = []
		XCTAssertTrue(model.save())
		XCTAssertFalse(read("etc/wired.conf").contains("\nindex = "))
		XCTAssertFalse(read("etc/wired.conf").contains("\nnews limit = "))
		XCTAssertFalse(read("etc/wired.conf").contains("\ntracker = "))
		XCTAssertTrue(prompter.questions.isEmpty)
	}

	/// Another program changes the file, the user changes another setting.
	func testChangesByOtherPrograms() async throws {
		let model = try await openModel()
		let other = try WCConfig(contentsOfFile: path("etc/wired.conf"))

		other.setString("::1", forKey: "address")
		try other.save()
		model.config.name = "Tëst Server"
		model.reload()
		XCTAssertEqual(model.config.name, "Tëst Server", "kept while not saved")
		prompter.agreements = [.changedByOthers(file: "wired.conf")]
		XCTAssertTrue(model.save())
		XCTAssertTrue(read("etc/wired.conf").contains("name = Tëst Server"))
		XCTAssertTrue(read("etc/wired.conf").contains("address = ::1"), "changes of both are kept")

		// Without own changes, those of others are read.
		try write(read("etc/wired.conf") + "description = Theirs\n", to: "etc/wired.conf")
		model.reload()
		XCTAssertEqual(model.config.serverDescription, "Theirs")

		// Discarded changes.
		prompter.agreements = []
		model.config.name = "Mine"
		try write(read("etc/wired.conf") + "description = Theirs again\n", to: "etc/wired.conf")
		XCTAssertTrue(model.save())
		XCTAssertFalse(read("etc/wired.conf").contains("name = Mine"))
		XCTAssertEqual(model.config.name, "Tëst Server")
	}

	func testSavingOnLeavingAPageAndQuitting() async throws {
		let model = try await openModel()

		model.show(.general)
		model.config.name = "Left"
		model.show(.advanced)
		XCTAssertTrue(read("etc/wired.conf").contains("name = Left"))

		model.config.url = "wired://a/"
		XCTAssertEqual(model.mayQuit(), .now)
		XCTAssertTrue(read("etc/wired.conf").contains("url = wired://a/"))

		model.config.name = "Unsaved"
		chmod(path("etc"), 0o500)
		XCTAssertEqual(model.mayQuit(), .cancel)
		XCTAssertEqual(prompter.questions.last, .quitWithoutSaving)
		XCTAssertEqual(prompter.errors.count, 1)
		prompter.agreements = [.quitWithoutSaving]
		XCTAssertEqual(model.mayQuit(), .now)
		chmod(path("etc"), 0o700)
	}

	/// The old banner survives until the configuration names the new one.
	/// With a kind of key that macOS doesn't know, and without a name.
	func testUnusualCertificate() async throws {
		try WCInstaller.installDefaults()
		try write("""
			-----BEGIN CERTIFICATE-----
			MIIBFjCByaADAgECAhQbhNG/MtSX8NZXnGuut6DYXwshRTAFBgMrZXAwADAgFw0y
			NjEyMjYxMjExMTBaGA8yMTI2MTIwMjEyMTExMFowADAqMAUGAytlcAMhAFVJE2N+
			RRrDPPT7Vae+nyWD6ENiVa0coLkKGyH6yE4po1MwUTAdBgNVHQ4EFgQUhF1/h/9L
			p0dRy8thTidorxjUHHwwHwYDVR0jBBgwFoAUhF1/h/9Lp0dRy8thTidorxjUHHww
			DwYDVR0TAQH/BAUwAwEB/zAFBgMrZXADQQByYmQz+AdqB2N0i+dhrZFVC/ojoEEj
			QGhwKA2Be4Sx57E+TuBGeYDxNRKJ2++5StphCzvA7yij/I7bAt7zgOYJ
			-----END CERTIFICATE-----
			""", to: "etc/certificate.pem")

		let model = try await openModel()

		guard case .valid(_, let fingerprint) = model.config.certificate else { return XCTFail("no certificate") }

		XCTAssertTrue(fingerprint.hasPrefix("SHA-256: "))
	}

	func testBanner() async throws {
		let model = try await openModel()
		let image = NSImage(size: NSSize(width: 400, height: 100), flipped: false) { bounds in
			NSColor.systemTeal.setFill()
			bounds.fill()

			return true
		}
		func banners() -> [String] {
			((try? FileManager.default.contentsOfDirectory(atPath: path(""))) ?? []).filter { $0.hasPrefix("banner-") }
		}

		model.config.setBanner(image)
		XCTAssertEqual(banners().count, 1)
		XCTAssertEqual(model.config.banner?.size, NSSize(width: 200, height: 32))
		XCTAssertTrue(read("etc/wired.conf").contains("banner = \(banners()[0])"))

		let first = banners()[0]

		try await Task.sleep(for: .milliseconds(10))
		chmod(path("etc"), 0o500)
		model.config.setBanner(image)
		chmod(path("etc"), 0o700)
		XCTAssertEqual(prompter.errors.count, 1)
		XCTAssertTrue(banners().contains(first), "the old banner is kept")
		XCTAssertTrue(model.save())
		XCTAssertEqual(banners().count, 1)
		XCTAssertNotEqual(banners(), [first], "saving again works")
		XCTAssertTrue(read("etc/wired.conf").contains(banners()[0]))

		model.config.clearBanner()
		XCTAssertEqual(banners(), [])
		XCTAssertNil(model.config.banner)
		XCTAssertFalse(read("etc/wired.conf").contains("\nbanner = banner-"))
	}

	func testServer() async throws {
		let model = try await openModel()

		try await start(model)
		XCTAssertTrue(model.canControl)
		try await wait { model.status.text.contains("on port \(model.config.port)") }
		XCTAssertNotEqual(model.config.certificate, .missing)
		model.reloadConfiguration()
		model.indexFiles()
		model.registerWithTrackers()
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")

		model.log.read()
		XCTAssertTrue(model.log.text.string.hasPrefix("===== Displaying \(path("wired.log")) =====\n"))
		XCTAssertTrue(model.log.text.string.contains("wired["), model.log.text.string)

		// The port is only read at the start, so a change offers a restart.
		model.config.port = String(try freePort())
		XCTAssertTrue(model.save())
		XCTAssertEqual(prompter.questions, [.restartAfterChange])
		XCTAssertNil(model.progress)
		prompter.agreements = [.restartAfterChange]
		model.config.port = String(try freePort())
		XCTAssertTrue(model.save())
		XCTAssertEqual(model.progress, "Restarting the server…")
		try await wait { model.progress == nil && model.status.text.contains("on port \(model.config.port)") }

		// A restart that the user asks for does not ask again.
		model.config.port = String(try freePort())
		model.restart()
		XCTAssertEqual(prompter.questions.count, 2)
		try await wait { model.progress == nil && model.status.text.contains("on port \(model.config.port)") }

		guard case .valid(_, let fingerprint) = model.config.certificate else { return XCTFail("no certificate") }

		model.config.replaceCertificate()
		XCTAssertNil(model.progress, "not without asking")
		prompter.agreements = [.replaceCertificate]
		model.config.replaceCertificate()
		XCTAssertTrue(FileManager.default.fileExists(atPath: path("etc/certificate.pem.old")))
		try await wait { model.progress == nil && model.status.isRunning && ![.missing, .unreadable].contains(model.config.certificate) }

		if case .valid(_, let newFingerprint) = model.config.certificate {
			XCTAssertNotEqual(newFingerprint, fingerprint)
		}

		model.startOrStop()
		XCTAssertEqual(model.progress, "Stopping the server…")
		try await wait { model.progress == nil && !model.status.isRunning }
		XCTAssertEqual(model.status.text, "Wired Classic is not running")
		try await start(model)

		// The server outlives the application.
		XCTAssertEqual(model.mayQuit(), .now)
		XCTAssertTrue(WCServer.shared().isRunning())
	}

	func testPortInUse() async throws {
		let model = try await openModel()

		model.config.port = "0"
		prompter.passwords = ["secret"]
		model.startOrStop()
		try await wait { model.progress == nil }
		XCTAssertEqual(prompter.errors.last?.localizedDescription, "The port number is not valid")
		XCTAssertFalse(model.status.isRunning)
	}

	func testSystem() async throws {
		let model = try await openModel()
		let config = model.config

		config.setStartsAtLogin(true)
		XCTAssertFalse(config.startsAtLogin)
		prompter.passwords = ["secret"]
		config.setStartsAtLogin(true)
		XCTAssertTrue(config.startsAtLogin)
		XCTAssertTrue(FileManager.default.fileExists(atPath: WCLaunchAgent.shared().loginPath()))
		XCTAssertTrue(WCLaunchAgent.shared().loginPath().hasPrefix(folder.path))

		config.logFile = "other.log"
		config.limitsLog = true
		config.logLines = "100"
		XCTAssertTrue(model.save())
		XCTAssertEqual(WCSettings.shared().logFile(), path("other.log"))
		XCTAssertEqual(WCSettings.shared().logFileLines(), 100)
		XCTAssertTrue(model.log.text.string.contains("other.log"))
		XCTAssertFalse(WCLaunchAgent.shared().isOutdated(), "the job has the new log")

		config.setStartsAtLogin(false)
		XCTAssertFalse(config.startsAtLogin)
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
	}

	/// The application was called "Wired Server", and its server may start at login.
	func testTakeoverFromTheOldApplication() async throws {
		let agent = WCLaunchAgent.shared()!
		let first = try await openModel()

		prompter.passwords = ["secret"]
		first.config.setStartsAtLogin(true)
		XCTAssertNil(agent.oldApplicationName())

		let job = try String(contentsOfFile: agent.loginPath(), encoding: .utf8)
		let program = try XCTUnwrap(WCServer.shared().executablePath())

		try job.replacing(program, with: "/Applications/Wired Server.app/Contents/MacOS/wired")
			.write(toFile: agent.loginPath(), atomically: true, encoding: .utf8)
		XCTAssertEqual(agent.oldApplicationName(), "Wired Server")
		_ = try await openModel()
		XCTAssertEqual(prompter.takeovers, ["Wired Server"])
		XCTAssertFalse(agent.isOutdated())
		_ = try await openModel()
		XCTAssertEqual(prompter.takeovers, ["Wired Server"], "it is only said once")

		try job.replacing(program, with: "/Applications/Wired Classic Server 2.app/Contents/MacOS/wired")
			.write(toFile: agent.loginPath(), atomically: true, encoding: .utf8)
		_ = try await openModel()
		XCTAssertEqual(prompter.takeovers.count, 1, "the application has only been moved or renamed by the user")
		XCTAssertFalse(agent.isOutdated())

		first.config.setStartsAtLogin(false)
		XCTAssertNil(agent.oldApplicationName())
		XCTAssertTrue(prompter.errors.isEmpty, "\(prompter.errors)")
	}

	/// Opened from the folder with the downloads or a disk image, the application has nothing to offer to a server that runs.
	func testOpenedFromATemporaryPlace() async throws {
		let first = try await openModel()

		prompter.agreements = [.restartAfterUpdate]
		prompter.passwords = ["secret"]
		first.startOrStop()
		try await wait { first.progress == nil && WCServer.shared().isRunning() }

		let process = WCServer.shared().processIdentifier()

		// The process runs from a file that is not there any more, as after an update.
		let program = try XCTUnwrap(WCServer.shared().executablePath()), old = program + ".old"

		try FileManager.default.moveItem(atPath: program, toPath: old)
		defer {
			try? FileManager.default.removeItem(atPath: program)
			try? FileManager.default.moveItem(atPath: old, toPath: program)
		}
		try FileManager.default.copyItem(atPath: old, toPath: program)
		XCTAssertTrue(WCServer.shared().needsRestartAfterUpdate())

		for place in ["/private/var/folders/x/AppTranslocation/1/d/Wired Classic Server.app", "/System/Library/CoreServices/Finder.app"] {
			let model = makeModel(applicationPath: place), count = prompter.errors.count

			model.open()
			XCTAssertTrue(model.isLoaded)
			XCTAssertEqual(prompter.errors.count, count + 1)
			XCTAssertEqual(prompter.errors.last?.localizedDescription, "Move Wired Classic Server to the Applications folder")
			XCTAssertEqual(prompter.questions, [])
			XCTAssertEqual(WCServer.shared().processIdentifier(), process)
		}

		XCTAssertNotEqual(prompter.errors[0].localizedRecoverySuggestion, prompter.errors[1].localizedRecoverySuggestion)

		let model = makeModel()

		model.open()
		try await wait { model.progress == nil }
		XCTAssertEqual(prompter.questions, [.restartAfterUpdate])
		XCTAssertNotEqual(WCServer.shared().processIdentifier(), process)
	}

	func testLogOfALongFile() async throws {
		let model = try await openModel()

		try write(String(repeating: "a line of the log\n", count: 10_000) + "unfinished", to: "wired.log")
		model.log.open()

		XCTAssertLessThan(model.log.text.length, 70_000)
		XCTAssertTrue(model.log.text.string.contains("=====\na line of the log\n"), "begins with a whole line")
		XCTAssertFalse(model.log.text.string.contains("unfinished"))
		try write(read("wired.log") + " no more\n", to: "wired.log")
		model.log.read()
		XCTAssertTrue(model.log.text.string.hasSuffix("unfinished no more\n"))
	}

	/// The Return key must not quit without saving.
	func testDialogs() {
		let quit = AlertPrompter.alert(for: .quitWithoutSaving)

		XCTAssertEqual(quit.buttons.map(\.title), ["Cancel", "Quit"])
		XCTAssertNotEqual(quit.buttons[1].keyEquivalent, "\r")

		for question in [Question.replaceCertificate, .deleteAccount(name: "mira")] {
			XCTAssertEqual(AlertPrompter.alert(for: question).buttons.last?.keyEquivalent, "\u{1B}")
		}

		for kind in ServerReset.Kind.allCases {
			let reset = AlertPrompter.alert(for: .reset(kind, ServerReset.Contents(settings: 1234, bans: nil)))

			XCTAssertEqual(reset.buttons.map(\.title), ["Cancel", kind == .settings ? "Restore" : "Reset"])
			XCTAssertEqual(try pressed("\r", in: reset), "Cancel")
			XCTAssertEqual(try pressed("\u{1B}", in: reset), "Cancel")
			XCTAssertEqual(reset.buttons[1].keyEquivalent, "")
			XCTAssertEqual(reset.informativeText.contains(1234.formatted()), kind != .accounts)
			XCTAssertEqual(reset.informativeText.contains("Bans: can’t be counted"), kind == .server)
			XCTAssertFalse(reset.informativeText.contains("“guest”"))

			let withGuest = AlertPrompter.alert(for: .reset(kind, ServerReset.Contents(guest: .open, attachments: "Images"))).informativeText

			XCTAssertEqual(withGuest.contains("“guest” can log in without a password and download files."), kind != .settings)
			XCTAssertEqual(withGuest.contains("“Images”"), kind == .server)

			let withPassword = AlertPrompter.alert(for: .reset(kind, ServerReset.Contents(guest: .closed))).informativeText

			XCTAssertEqual(withPassword.contains("“guest” had a password and is not created again."), kind != .settings)
		}

		for dialog in [PasswordDialog(name: "admin"), PasswordDialog(nameForReset: "admin")] {
			XCTAssertEqual(try pressed("\u{1B}", in: dialog.alert), "Cancel")
			XCTAssertEqual(try pressed("\u{1B}", in: dialog.alert, field: dialog.first), "Cancel")
		}

		let dialog = PasswordDialog(name: "admin")

		XCTAssertNil(dialog.password())
		XCTAssertEqual(dialog.alert.informativeText, "The password must not be empty.")
		dialog.first.stringValue = "a"
		XCTAssertNil(dialog.password())
		XCTAssertEqual(dialog.alert.informativeText, "The two passwords are not the same.")
		dialog.second.stringValue = "a"
		XCTAssertEqual(dialog.password(), "a")
	}

	/// The button that a key presses, without ending the dialog, also while somebody types in a field.
	private func pressed(_ key: String, in alert: NSAlert, field: NSView? = nil) throws -> String? {
		let window = alert.window
		let spy = ButtonSpy()

		alert.layout()

		for button in alert.buttons {
			button.target = spy
			button.action = #selector(ButtonSpy.press)
		}

		// A field only passes the key on in a window that is open, which nobody sees here.
		if let field {
			window.alphaValue = 0
			window.ignoresMouseEvents = true
			window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
			window.orderBack(nil)
			XCTAssertTrue(window.makeFirstResponder(field))
		}

		defer { window.orderOut(nil) }

		window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
			windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
			keyCode: key == "\r" ? 36 : 53)))

		return spy.title
	}

	/// The close button asks the application to quit, which may be cancelled.
	func testCloseButton() {
		let window = openWindow(QuittingCloseButton.View(), width: 100, height: 100, styleMask: [.titled, .closable])
		let button = window.standardWindowButton(.closeButton)

		XCTAssertEqual(button?.action, #selector(NSApplication.terminate(_:)))
		XCTAssertTrue(button?.target === NSApplication.shared)

		// So does Close in the menu.
		let spy = Spy()

		button?.target = spy
		button?.action = #selector(Spy.quit)
		window.performClose(nil)
		XCTAssertTrue(spy.wasAsked)
	}
}
