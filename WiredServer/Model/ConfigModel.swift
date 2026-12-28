import AppKit
import Observation
import WiredFoundation
import WiredServerModel

/// The settings in wired.conf and those of the log, as the pages show them.
@MainActor @Observable
final class ConfigModel {
	private static let bannerPrefix = "banner-"
	private static let indexFile = "files.index"
	/// The settings that are a number, and the highest one that the server can read.
	private static let numbers = ["total downloads", "client downloads", "total download speed", "total uploads", "client uploads",
		"total upload speed", "news limit"]
	private static let highestNumber = Int(UInt32.max)

	/// What the server takes a second.
	static let bandwidths: [(name: LocalizedStringResource, value: Int)] = [
		("28.8k Modem", 3600), ("33.6k Modem", 4200), ("56k Modem", 7000), ("64k ISDN", 8000), ("128k ISDN/DSL", 16000),
		("256k DSL/Cable", 32000), ("384k DSL/Cable", 48000), ("512k DSL/Cable", 64000), ("768k DSL/Cable", 96000),
		("1M DSL/Cable", 128_000), ("2M DSL/Cable", 256_000), ("10M LAN", 1_280_000), ("100M LAN", 12_800_000),
	]

	static let categories = ["Chat", "Movies", "Music", "Regional/Asia", "Regional/Europe", "Regional/Oceania", "Regional/North America",
		"Regional/South America", "Software"]

	enum IndexSchedule: CaseIterable {
		case disabled, manually, hourly, daily
	}

	/// A tracker as its address and category, which the file has as one URL.
	struct Tracker: Hashable, Identifiable {
		let id = UUID()
		let url: String
		var host: String
		var category: String

		init(url: String) {
			self.url = url
			(host, category) = Self.parts(of: url)
		}

		private static func parts(of url: String) -> (String, String) {
			guard let parsed = WIURL.url(with: url) as? WIURL else { return (url, "") }

			return (parsed.hostpair() ?? "", String((parsed.path() ?? "").dropFirst()))
		}

		/// The URL of a tracker that was not edited stays as it is.
		var value: String {
			(host, category) == Self.parts(of: url) ? url : "wiredtracker://\(host)/\(category)"
		}
	}

	enum Certificate: Equatable {
		case valid(description: String, fingerprint: String)
		case unreadable
		case missing
	}

	var name = ""
	var port = ""
	var serverDescription = ""
	var usesBonjour = false
	var totalDownloads = ""
	var clientDownloads = ""
	var downloadSpeed = ""
	var totalUploads = ""
	var clientUploads = ""
	var uploadSpeed = ""
	var files = ""
	var registersWithTrackers = false
	var url = ""
	var bandwidth: Int?
	var trackers: [Tracker] = []
	var searchesIndex = false
	var index = IndexSchedule.disabled
	var showsInvisibleFiles = false
	var showsDotFiles = false
	var limitsNews = false
	var newsLimit = ""
	var allowsLegacyTLS = false
	var logFile = ""
	var limitsLog = false
	var logLines = ""

	private(set) var startsAtLogin = false
	private(set) var certificate = Certificate.missing
	private(set) var banner: NSImage?
	private(set) var isRead = false

	@ObservationIgnored weak var model: ServerModel!
	@ObservationIgnored private var config: WCConfig?
	/// The values as they were read, to tell what the user has changed.
	@ObservationIgnored private var shownValues: [String: String] = [:]
	/// What the settings were that are changed but not saved, in case the user changes them back.
	@ObservationIgnored private var originalValues: [String: String] = [:]

	var transferPort: String {
		String((port as NSString).intValue &+ 1)
	}

	var filesPath: String? {
		config?.path(forKey: "files")
	}

	func read() {
		model.attempt {
			config = try WCConfig(contentsOfFile: WCExpandWiredPath("etc/wired.conf"))
			showValues()
		}
	}

	private func showValues() {
		guard let config else { return }

		let settings = WCSettings.shared()!

		name = config.string(forKey: "name")
		port = config.string(forKey: "port")
		serverDescription = config.string(forKey: "description")
		usesBonjour = config.bool(forKey: "zeroconf")
		banner = config.string(forKey: "banner").isEmpty ? nil : NSImage(contentsOfFile: config.path(forKey: "banner"))
		files = config.path(forKey: "files")
		registersWithTrackers = config.bool(forKey: "register")
		url = config.string(forKey: "url")

		let shownBandwidth = Int(config.int(forKey: "bandwidth"))

		bandwidth = Self.bandwidths.contains { $0.value == shownBandwidth } ? shownBandwidth : nil
		trackers = (config.array(forKey: "tracker") as? [String] ?? []).map(Tracker.init)
		searchesIndex = config.string(forKey: "search method") == "index"
		index = schedule(of: config)
		showsInvisibleFiles = config.bool(forKey: "show invisible files")
		showsDotFiles = config.bool(forKey: "show dot files")
		limitsNews = config.int(forKey: "news limit") > 0
		showNumbers(config)
		allowsLegacyTLS = config.bool(forKey: "legacy tls")

		startsAtLogin = WCServer.shared().startsAtLogin()
		logFile = settings.logFile()
		limitsLog = settings.logFileLines() > 0

		if settings.logFileLines() > 0 {
			logLines = String(settings.logFileLines())
		}

		shownValues = values
		originalValues = [:]

		// One that the server can't read counts as changed, so it is replaced.
		for key in Self.numbers {
			let number: String = config.string(forKey: key)

			if !Self.canServerRead(number) {
				shownValues[key] = number
			}
		}

		isRead = true
		updateCertificate()
	}

	/// An empty one is 0, and hexadecimal ones are possible.
	private static func canServerRead(_ number: String) -> Bool {
		number.withCString { string in
			var end: UnsafeMutablePointer<CChar>?
			let value = strtoul(string, &end, 0)

			return !number.hasPrefix("-") && end?.pointee == 0 && value <= highestNumber
		}
	}

	/// As they are in the file, which can be others than those that were typed.
	private func showNumbers(_ config: WCConfig) {
		totalDownloads = config.string(forKey: "total downloads")
		clientDownloads = config.string(forKey: "client downloads")
		downloadSpeed = speed(config, "total download speed")
		totalUploads = config.string(forKey: "total uploads")
		clientUploads = config.string(forKey: "client uploads")
		uploadSpeed = speed(config, "total upload speed")
		newsLimit = config.string(forKey: "news limit")
	}

	/// What the pages show for each setting that is a single value. The server would not start with a number that it can't read.
	private var values: [String: String] {
		func flag(_ value: Bool) -> String { value ? "yes" : "no" }

		func bytes(_ kilobytes: String) -> String {
			// More could not be shown.
			let kilobytes = min((kilobytes as NSString).integerValue, Int(Int32.max) / 1024)

			return kilobytes > 0 ? String(kilobytes * 1024) : ""
		}

		/// 0 has a meaning here. Without a number, the server takes its default.
		func number(_ count: String) -> String {
			Int(count.trimmingCharacters(in: .whitespaces)).map { String(min(max($0, 0), Self.highestNumber)) } ?? ""
		}

		return [
			"name": name,
			"port": port,
			"description": serverDescription,
			"zeroconf": flag(usesBonjour),
			"total downloads": number(totalDownloads),
			"client downloads": number(clientDownloads),
			"total download speed": bytes(downloadSpeed),
			"total uploads": number(totalUploads),
			"client uploads": number(clientUploads),
			"total upload speed": bytes(uploadSpeed),
			"files": files,
			"register": flag(registersWithTrackers),
			"url": url,
			"bandwidth": bandwidth.map(String.init) ?? "",
			"search method": searchesIndex ? "index" : "live",
			"show invisible files": flag(showsInvisibleFiles),
			"show dot files": flag(showsDotFiles),
			"news limit": limitsNews ? number(newsLimit) : "",
			"legacy tls": flag(allowsLegacyTLS),
		]
	}

	private func speed(_ config: WCConfig, _ key: String) -> String {
		let speed = config.int(forKey: key)

		return speed > 0 ? String(max(speed / 1024, 1)) : ""
	}

	private func schedule(of config: WCConfig) -> IndexSchedule {
		if config.string(forKey: "index").isEmpty { return .disabled }

		return switch config.int(forKey: "index time") {
		case 3600: .hourly
		case 86400: .daily
		default: .manually
		}
	}

	private func setSchedule(_ schedule: IndexSchedule, in config: WCConfig) {
		if schedule == .disabled {
			config.setString("", forKey: "index")
		} else if config.string(forKey: "index").isEmpty {
			config.setString(Self.indexFile, forKey: "index")
		}

		config.setString(schedule == .hourly ? "3600" : schedule == .daily ? "86400" : "", forKey: "index time")
	}

	/// Only what the user changed, because the pages cannot show every valid setting exactly.
	private func applyValues() {
		guard let config else { return }

		for (key, value) in values {
			if value != shownValues[key] {
				originalValues[key] = originalValues[key] ?? config.string(forKey: key)
				config.setString(value, forKey: key)
			} else if let original = originalValues.removeValue(forKey: key) {
				config.setString(original, forKey: key)
			}
		}

		if index != schedule(of: config) {
			setSchedule(index, in: config)
		}

		config.setArray(trackers.map(\.value), forKey: "tracker")
	}

	/// Whether the settings of the log, which the server gets when it is started, have changed.
	private func saveLogSettings() -> Bool {
		let settings = WCSettings.shared()!
		let path = WCExpandWiredPath(logFile)!
		let lines = limitsLog ? max((logLines as NSString).intValue, 0) : 0

		if path == settings.logFile(), lines == settings.logFileLines() { return false }

		guard model.attempt({ try settings.setLogFile(path, lines: lines) }) else { return false }

		model.attempt { try WCServer.shared().updateLaunchAgent() }
		model.log.open()

		return true
	}

	/// Keeps the changes of the user, which are merged with those of others when they are saved.
	func reload() {
		updateCertificate()

		guard let config, config.isChangedOnDisk() else { return }

		applyValues()

		if !config.isChanged() {
			read()
		}
	}

	func save() -> Bool {
		guard let config else { return true }

		// The server reads these only when it starts.
		let (shownPort, shownBonjour) = (shownValues["port"], shownValues["zeroconf"])
		var needsRestart = saveLogSettings()

		applyValues()

		if config.isChanged() {
			guard model.save([config]) else { return false }

			read()

			if let config = self.config, !config.isChanged(), !config.isChangedOnDisk() {
				deleteOldBanners()
			}

			if shownPort != shownValues["port"] || shownBonjour != shownValues["zeroconf"] {
				needsRestart = true
			}

			model.didSaveFiles()
		} else {
			showNumbers(config)
		}

		if needsRestart, WCServer.shared().isRunning() {
			model.restartAfterChange()
		}

		return true
	}

	// MARK: - Banner

	/// The size in which clients show a banner; smaller images stay as they are.
	private static func scaled(_ image: NSImage) -> NSImage {
		let size = NSSize(width: 200, height: 32)
		let scale = min(size.width / image.size.width, size.height / image.size.height)

		guard scale < 1, let representation = image.representations.first else { return image }

		let scaled = NSSize(width: image.size.width * scale, height: image.size.height * scale)

		return NSImage(size: size, flipped: false) { _ in
			representation.draw(in: NSRect(x: (size.width - scaled.width) / 2, y: (size.height - scaled.height) / 2,
				width: scaled.width, height: scaled.height))
		}
	}

	func setBanner(_ image: NSImage) {
		let image = Self.scaled(image)
		let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:])
		// The server loads the banner again only when its name changes.
		let name = String(format: "%@%.0f.png", Self.bannerPrefix, Date.timeIntervalSinceReferenceDate * 1000)

		guard let config, let data,
			model.attempt({ try data.write(to: URL(filePath: WCExpandWiredPath(name)), options: .atomic) }) else { return }

		config.setString(name, forKey: "banner")
		banner = image
		_ = save()
	}

	func clearBanner() {
		guard let config else { return }

		config.setString("", forKey: "banner")
		banner = nil
		_ = save()
	}

	/// Only after the configuration with the new name was saved.
	private func deleteOldBanners() {
		let current = URL(filePath: config?.string(forKey: "banner") ?? "").lastPathComponent

		for name in (try? FileManager.default.contentsOfDirectory(atPath: WCDataPath())) ?? []
			where name.hasPrefix(Self.bannerPrefix) && name != current {
			try? FileManager.default.removeItem(atPath: WCExpandWiredPath(name))
		}
	}

	// MARK: - Certificate

	func updateCertificate() {
		guard let config else { return }

		let path = config.path(forKey: "certificate")!

		if let certificate = WCCertificate(contentsOfFile: path) {
			// macOS doesn't know every kind of key, and a certificate needs no name.
			let key = certificate.keyType().map { ($0, String(certificate.keyBits())) }
			let name = certificate.name() ?? ""
			let description = key.map { String(localized: "\($0), \($1) bits, \(name)") } ?? name
			let fingerprint = certificate.fingerprint()!

			// 32 bytes, half of them in each line.
			self.certificate = .valid(description: description,
				fingerprint: "SHA-256: \(fingerprint.prefix(48))\n\(fingerprint.dropFirst(48))")
		} else if FileManager.default.fileExists(atPath: path) {
			certificate = .unreadable
		} else {
			certificate = .missing
		}
	}

	func replaceCertificate() {
		guard let config, model.prompter.confirms(.replaceCertificate) else { return }

		let path = config.path(forKey: "certificate")!

		if FileManager.default.fileExists(atPath: path) {
			let old = path + ".old"

			try? FileManager.default.removeItem(atPath: old)

			guard model.attempt({ try FileManager.default.moveItem(atPath: path, toPath: old) }) else { return }
		}

		updateCertificate()

		if WCServer.shared().isRunning() {
			model.restart()
		}
	}

	// MARK: - System

	func setStartsAtLogin(_ value: Bool) {
		if !value || model.accounts.ensureAdministratorPassword() {
			model.attempt { try WCServer.shared().setStartsAtLogin(value) }
		}

		startsAtLogin = WCServer.shared().startsAtLogin()
	}
}
