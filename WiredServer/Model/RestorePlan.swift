import Foundation
import WiredServerModel

/// Where the files of a backup go, and which ones have to go for them. The settings of the backup may be from another Mac, or
/// made to do harm: they only choose between the usual place of a file and the one where this server has it.
struct RestorePlan {
	/// The settings in the backup, without the changes.
	let config: WCConfig
	/// The folder that is shared afterwards.
	let filesPath: String
	/// What there is now and doesn't belong to the server of the backup.
	private(set) var oldPlaces: [String] = []

	private let reader: BackupReader
	private let settings: BackupSettings
	private var places: [Backup.Role: String] = [:]
	private var changes: [String: String] = [:]

	/// The settings of the files, in the order in which they get their places. Those without a role are not in a backup.
	private static let files: [(key: String, role: Backup.Role?)] = [("users", .users), ("groups", .groups), ("news", .news),
		("banlist", .banlist), ("certificate", .certificate), ("database", .database), ("picture folder", .pictures), ("banner", .banner),
		("index", nil), ("pid", nil), ("status", nil)]
	private static let settingsOfFiles = "files"
	private static let settingsOfAttachments = "attachments folder"

	/// A folder that was chosen before is only checked again.
	init(_ reader: BackupReader, settings: BackupSettings, mark: String?, server: ServerFiles, filesPath: String?) throws {
		let standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: ServerFiles.configFile))
		let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

		defer { try? FileManager.default.removeItem(at: copy) }

		self.reader = reader
		self.settings = settings
		config = try settings.createConfig(at: copy.path)

		let folders = SharedFolders(server: server, standard: standard)

		if let filesPath {
			if reader.includesFiles, !SharedFolders.isFree(filesPath) {
				throw WCErrorWithDescription(String(localized: "The folder “\(filesPath)” is not empty any more"), String(localized: "Try again."))
			}

			self.filesPath = filesPath
		} else {
			self.filesPath = folders.path(for: config, includesFiles: reader.includesFiles)
		}

		let setting: String = config.string(forKey: Self.settingsOfFiles)

		if self.filesPath != Files.resolved(WCExpandWiredPath(setting)) || !Self.isPlain(setting) {
			changes[Self.settingsOfFiles] = Self.setting(for: self.filesPath)
		}

		try findPlaces(server: server, standard: standard)
		oldPlaces = findOldPlaces(server: server)
		try nameAttachments(mark: mark, standard: standard.string(forKey: Self.settingsOfAttachments))
	}

	private static var dataPath: String { Files.resolved(WCDataPath()) }

	/// Relative to the data folder if it is in there, as that can be moved.
	private static func setting(for path: String) -> String {
		path.hasPrefix(dataPath + "/") ? String(path.dropFirst(dataPath.count + 1)) : path
	}

	/// Whether the server finds the same there as the application: it doesn't know "~", and follows a link before "..".
	private static func isPlain(_ setting: String) -> Bool {
		!setting.hasPrefix("~") && !setting.split(separator: "/").contains("..")
	}

	// MARK: - The places

	/// The files that belong to this one.
	private static func companions(of role: Backup.Role?) -> [String] {
		switch role {
		case .database: ServerDatabase.suffixes.filter { !$0.isEmpty } + [".old"]
		case .news: [".original", ".authors"]
		case .pictures: [".old"]
		default: []
		}
	}

	/// Outside the data folder, these may be for others as well.
	private static func isShared(_ role: Backup.Role?) -> Bool {
		role == .banner || role == .certificate
	}

	private mutating func findPlaces(server: ServerFiles, standard: WCConfig) throws {
		let configPath = server.path(of: .settings)!
		var taken = [configPath, configPath + ".previous"] + ServerFiles.otherPaths

		// Somebody may share a folder that has the data folder in it.
		taken += [filesPath, server.paths["files"]!].filter { !Files.isInside(Self.dataPath, $0) }
		places[.settings] = configPath

		for (key, role) in Self.files {
			let setting: String = config.string(forKey: key)
			let usual: String

			if role != .banner {
				usual = standard.string(forKey: key)
			} else if let banner = reader.entry(of: .banner) {
				let suffix = (banner.path as NSString).pathExtension

				usual = String(format: "%@%.0f", ConfigModel.bannerPrefix, reader.date.timeIntervalSinceReferenceDate * 1000) + (suffix.isEmpty ? "" : "." + suffix)
			} else {
				// The server didn't have the banner that the settings name.
				if !setting.isEmpty { changes[key] = "" }

				continue
			}

			// Without a path, these are not written.
			if setting.isEmpty, role == nil { continue }

			// The application gives its banners such names.
			let currentPath = server.path(ofSetting: key)
			let isKnown = Self.isPlain(setting) && [currentPath, Files.resolved(WCExpandWiredPath(usual))].contains(Files.resolved(WCExpandWiredPath(setting)))
				|| role == .banner && setting.wholeMatch(of: /banner-\d+(\.[A-Za-z0-9]+)?/) != nil
			let path = ((isKnown ? [setting] : []) + [usual] + (2...100).map { "\(usual) \($0)" }).first { [taken] in
				Self.isUsable($0, isFolder: role?.isFolder == true, companions: Self.companions(of: role), taken: taken,
					currentPath: Self.isShared(role) ? nil : currentPath)
			}

			guard let path else {
				throw WCErrorWithDescription(String(localized: "There is no place for “\(usual)” in the data folder"), String(localized: "Nothing was changed."))
			}

			if path != setting { changes[key] = path }

			let place = Files.resolved(WCExpandWiredPath(path))

			taken += [place] + Self.companions(of: role).map { place + $0 }

			if let role { places[role] = place }
		}

		places[.originalNews] = places[.news]! + ".original"
		places[.newsAuthors] = places[.news]! + ".authors"
	}

	/// Links in the data folder only count if this server uses them already.
	private static func isUsable(_ setting: String, isFolder: Bool, companions: [String], taken: [String], currentPath: String?) -> Bool {
		let unresolved = (WCExpandWiredPath(setting) as NSString).standardizingPath, place = Files.resolved(unresolved)
		let folder = (WCExpandWiredPath("") as NSString).standardizingPath

		guard let name = [folder, dataPath].first(where: { unresolved.hasPrefix($0 + "/") }).map({ unresolved.dropFirst($0.count + 1) }),
			!name.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
			place.hasPrefix(dataPath + "/") || place == currentPath,
			WCInstaller.missingFolder(ofPath: place, outside: WCDataPath()) == nil else { return false }

		var information = stat()

		guard stat((place as NSString).deletingLastPathComponent, &information) == 0, information.st_mode & S_IFMT == S_IFDIR,
			!Files.exists(place) || isOwn(place, isFolder: isFolder) else { return false }

		return !([place] + companions.map { place + $0 }).contains { path in
			let path = path.lowercased()

			return taken.contains { other in
				let other = other.lowercased()

				return path == other || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")
			}
		}
	}

	/// Whether the server may have made it. A folder only counts with its mark.
	private static func isOwn(_ path: String, isFolder: Bool) -> Bool {
		var information = stat()

		guard lstat(path, &information) == 0 else { return false }

		return isFolder ? information.st_mode & S_IFMT == S_IFDIR && Files.exists(path + "/" + ServerFiles.markOfPictures)
			: information.st_mode & S_IFMT == S_IFREG
	}

	/// Also what lies at the places of the backup, but isn't in it. What can't be found stays, as the settings don't lead there
	/// any more.
	private func findOldPlaces(server: ServerFiles) -> [String] {
		var candidates: [(path: String, isFolder: Bool)] = [(server.path(of: .settings)! + ".previous", false)]
		let sharedPaths = [server.paths["files"]!, filesPath], sharesData = Files.isInside(Self.dataPath, sharedPaths[0])

		for (key, role) in Self.files where role != nil || key == "index" {
			for path in [server.path(ofSetting: key), role.flatMap { places[$0] }].compactMap({ $0 }) {
				if Self.isShared(role), !Files.isInside(path, Self.dataPath) { continue }

				candidates += ([""] + Self.companions(of: role)).map { (path + $0, role?.isFolder == true) }
			}
		}

		var paths: [String] = []

		for (path, isFolder) in candidates where Self.isOwn(path, isFolder: isFolder) {
			let isShared = sharedPaths.contains { Files.isInside(path, $0) } && !(sharesData && Files.isInside(path, Self.dataPath))

			if !isShared, !(newPlaces + paths).contains(where: { Files.isSame($0, path) || Files.isInside($0, path) }) {
				paths.append(path)
			}
		}

		return paths
	}

	/// The server doesn't use the folder of another one.
	private mutating func nameAttachments(mark: String?, standard: String) throws {
		let setting: String = config.string(forKey: Self.settingsOfAttachments)
		// The server takes the usual one as well if this is no name.
		let name = setting.isEmpty || setting.hasPrefix(".") || setting.contains("/") ? standard : setting
		let names: Set<String>, path = name + "/" + ServerFiles.markOfAttachments
		let otherMark: String?

		if reader.includesFiles {
			let prefix = Backup.Role.files.name + "/", paths = reader.entries.lazy.map(\.path)

			names = Set(paths.filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }.map { $0.dropFirst(prefix.count).lowercased() })
			otherMark = try reader.mark(at: prefix + path)
		} else {
			names = Set(((try? FileManager.default.contentsOfDirectory(atPath: filesPath)) ?? []).map { $0.lowercased() })
			otherMark = ServerFiles.mark(at: filesPath + "/" + path)
		}

		if names.contains(name.lowercased()), mark == nil || otherMark != mark {
			changes[Self.settingsOfAttachments] = (2...).lazy.map { "\(name) \($0)" }.first { !names.contains($0.lowercased()) }
		} else if name != setting {
			changes[Self.settingsOfAttachments] = name
		}
	}

	// MARK: - The new files

	/// The settings come last, as those of the backup could make the server delete what is in the old database.
	private var newRoles: [Backup.Role] {
		[.files, .database, .pictures, .originalNews, .newsAuthors, .news, .banlist, .users, .groups, .certificate, .banner, .settings].filter { role in
			reader.entries.contains { $0.role == role }
		}
	}

	private func place(of role: Backup.Role) -> String {
		role == .files ? filesPath : places[role]!
	}

	var newPlaces: [String] { newRoles.map(place) }

	func items(_ copier: FileCopier) -> [FileExchange.Item] {
		newRoles.map { role in
			FileExchange.Item(path: place(of: role), isFolder: role.isFolder) { path in
				if role.isFolder {
					try reader.copyFolder(role, to: path, copier)
				} else if role == .settings {
					try createConfig(at: path)
					copier.progress.completedUnitCount += Int64(settings.size)
				} else {
					try reader.copy(reader.entry(of: role)!, to: path, copier)
				}

				if role == .users || role == .groups {
					try BackupAccounts.confine(at: path, isGroup: role == .groups)
				}

				if role == .database {
					try ServerDatabase.prepareForUse(at: path)
				}
			}
		}
	}

	private func createConfig(at path: String) throws {
		let config = try settings.createConfig(at: path)

		WCInstaller.setUserOf(config)
		changes.forEach { config.setString($1, forKey: $0) }
		try config.save()
	}

	// MARK: - What others see

	/// Those that this server doesn't tell about itself yet.
	func newTrackers(server: ServerFiles) -> [String] {
		func trackers(of config: WCConfig) -> [String] {
			(config.array(forKey: "tracker") as? [String] ?? []).map { ConfigModel.Tracker(url: $0).host }.filter { !$0.isEmpty }
		}

		guard Self.isOn("register", in: config) else { return [] }

		let known = server.config.bool(forKey: "register") ? trackers(of: server.config) : []

		return trackers(of: config).reduce(into: []) { if !(known + $0).contains($1) { $0.append($1) } }
	}

	func isNewInLocalNetwork(server: ServerFiles) -> Bool {
		Self.isOn("zeroconf", in: config) && !server.config.bool(forKey: "zeroconf")
	}

	/// The server reads more numbers than the application, so what is not clearly off counts as on.
	private static func isOn(_ key: String, in config: WCConfig) -> Bool {
		config.string(forKey: key).lowercased().wholeMatch(of: /no|false|0*/) == nil
	}

	// MARK: - Checking

	/// Whether the server would start with them. The folder is for a copy.
	func checkConfig(in folder: URL) throws {
		let path = folder.appending(path: "wired.conf").path, failure = String(localized: "The settings in the backup can’t be used")
		var status: Int32 = -1

		try createConfig(at: path)

		do {
			try WCServer.shared().checkPort(config.int(forKey: "port"))
		} catch {
			throw WCErrorWithDescription(failure, error.localizedDescription)
		}

		guard let output = WCServer.shared().output(withArguments: ["-t", "-D", "-d", Self.dataPath, "-f", path], status: &status) else {
			throw WCLaunchAgent.shared().programError()
		}

		if status != 0 {
			throw WCErrorWithDescription(failure, WCServer.shared().problems(inLog: output))
		}
	}

	func checkSpace() throws {
		let folder = (filesPath as NSString).deletingLastPathComponent, isSameVolume = Files.volume(of: folder) == Files.volume(of: Self.dataPath)
		let filesSize = reader.includesFiles && !Files.canClone(from: reader.folder, to: folder) ? reader.size(ofFiles: true) : 0

		try Files.checkSpace(for: reader.size(ofFiles: false) + (isSameVolume ? filesSize : 0), at: Self.dataPath)

		if !isSameVolume, filesSize > 0 {
			try Files.checkSpace(for: filesSize, at: folder)
		}
	}
}
