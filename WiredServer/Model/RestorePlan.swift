import Foundation
import WiredServerModel

/// Where the files of a backup go, and which ones have to go for them. The settings of the backup may be from another Mac, or
/// made to do harm: only places in the data folder are taken from them, and everything else gets the usual one.
struct RestorePlan {
	/// The settings in the backup, without the changes.
	let config: WCConfig
	/// The folder that is shared afterwards.
	let filesPath: String
	/// What there is now and doesn't belong to the server of the backup.
	private(set) var oldPlaces: [String] = []

	private let reader: BackupReader
	private var places: [Backup.Role: String] = [:]
	private var changes: [String: String] = [:]

	/// The settings of the files, in the order in which they get their places. Those without a role are not in a backup.
	private static let files: [(key: String, role: Backup.Role?)] = [("users", .users), ("groups", .groups), ("news", .news),
		("banlist", .banlist), ("certificate", .certificate), ("database", .database), ("picture folder", .pictures), ("banner", .banner),
		("index", nil), ("pid", nil), ("status", nil)]
	private static let settingsOfFiles = "files"
	private static let settingsOfAttachments = "attachments folder"

	/// A folder that was chosen before is only checked again.
	init(_ reader: BackupReader, mark: String?, server: ServerFiles, filesPath: String?) throws {
		let standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: ServerFiles.configFile))
		let settings = reader.path(of: reader.entry(of: .settings)!)

		guard let config = (try? ServerFiles.read(settings) { try WCConfig(contentsOfFile: $0) }) ?? nil else {
			throw BackupReader.damage(Backup.Role.settings.name)
		}

		self.reader = reader
		self.config = config

		let folders = SharedFolders(server: server, standard: standard)

		if let filesPath {
			if reader.includesFiles, !SharedFolders.isFree(filesPath) {
				throw WCErrorWithDescription(String(localized: "The folder “\(filesPath)” is not empty any more"), String(localized: "Try again."))
			}

			self.filesPath = filesPath
		} else {
			self.filesPath = folders.path(for: config, includesFiles: reader.includesFiles)
		}

		if self.filesPath != Files.resolved(config.path(forKey: Self.settingsOfFiles)) {
			changes[Self.settingsOfFiles] = Self.setting(for: self.filesPath)
		}

		try findPlaces(server: server, standard: standard)
		oldPlaces = findOldPlaces(server: server)
		nameAttachments(mark: mark)
	}

	private static var dataPath: String { Files.resolved(WCDataPath()) }

	/// Relative to the data folder if it is in there, as that can be moved.
	private static func setting(for path: String) -> String {
		path.hasPrefix(dataPath + "/") ? String(path.dropFirst(dataPath.count + 1)) : path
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
		var taken = [configPath, configPath + ".previous", Self.dataPath + "/" + FileExchange.folderName]

		// Somebody may share a folder that has the data folder in it.
		taken += [filesPath, server.paths["files"]!].filter { !Files.isInside(Self.dataPath, $0) }
		places[.settings] = configPath

		for (key, role) in Self.files {
			let suffix = role == .banner ? reader.entry(of: .banner).map { ($0.path as NSString).pathExtension } : ""
			var setting: String = config.string(forKey: key)

			guard let suffix else {
				// The server didn't have the banner that the settings name.
				if !setting.isEmpty { changes[key] = "" }

				continue
			}

			if setting.isEmpty {
				// Without a path, these are not written.
				guard role != nil else { continue }

				setting = "."
			}

			let usual = role == .banner
				? String(format: "%@%.0f", ConfigModel.bannerPrefix, reader.date.timeIntervalSinceReferenceDate * 1000) + (suffix.isEmpty ? "" : "." + suffix)
				: standard.string(forKey: key) as String
			let currentPath = Self.isShared(role) ? nil : server.path(ofSetting: key)
			let path = ([setting, usual] + (2...100).map { "\(usual) \($0)" }).first { [taken] in
				Self.isUsable($0, isFolder: role?.isFolder == true, companions: Self.companions(of: role), taken: taken, currentPath: currentPath)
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
	private mutating func nameAttachments(mark: String?) {
		let name: String = config.string(forKey: Self.settingsOfAttachments)
		let names: Set<String>, path = name + "/" + ServerFiles.markOfAttachments
		let otherMark: String?

		if reader.includesFiles {
			let prefix = Backup.Role.files.name + "/", paths = reader.entries.lazy.map(\.path)

			names = Set(paths.filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }.map { $0.dropFirst(prefix.count).lowercased() })
			otherMark = paths.contains(prefix + path) ? ServerFiles.mark(at: reader.folder + "/" + prefix + path) : nil
		} else {
			names = Set(((try? FileManager.default.contentsOfDirectory(atPath: filesPath)) ?? []).map { $0.lowercased() })
			otherMark = ServerFiles.mark(at: filesPath + "/" + path)
		}

		if names.contains(name.lowercased()), mark == nil || otherMark != mark {
			changes[Self.settingsOfAttachments] = (2...).lazy.map { "\(name) \($0)" }.first { !names.contains($0.lowercased()) }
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
					try createConfig(at: path, copier)
				} else {
					try reader.copy(reader.entry(of: role)!, to: path, copier)
				}

				if role == .database {
					try ServerDatabase.prepareForUse(at: path)
				}
			}
		}
	}

	private func createConfig(at path: String, _ copier: FileCopier) throws {
		try reader.copy(reader.entry(of: .settings)!, to: path, copier)

		let data = try Data(contentsOf: URL(filePath: path))

		if String(data: data, encoding: .utf8) == nil {
			try Data((String(data: data, encoding: .isoLatin1) ?? "").utf8).write(to: URL(filePath: path))
		}

		let config = try WCConfig(contentsOfFile: path)

		WCInstaller.setUserOf(config)
		changes.forEach { config.setString($1, forKey: $0) }
		try config.save()
	}

	// MARK: - Checking

	/// Whether the server would start with them. The folder is for a copy.
	func checkConfig(in folder: URL) throws {
		let path = folder.appending(path: "wired.conf").path, failure = String(localized: "The settings in the backup can’t be used")
		var status: Int32 = -1

		try createConfig(at: path, FileCopier(progress: Progress()))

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
