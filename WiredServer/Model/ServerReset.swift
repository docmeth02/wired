import Foundation
import SQLite3
import WiredServerModel

/// Puts the files of a new server in the place of those of this one, while it doesn't run. Nothing is deleted: what is
/// replaced goes to a folder with the date. Until everything is done, the name of this folder says so, and all of it can be
/// undone, also at the next start of the application. The shared files are never touched.
struct ServerReset {
	enum Kind: CaseIterable, Sendable {
		case settings, accounts, server
	}

	/// How much of what is replaced there is, or `nil` for what can't be counted.
	struct Contents: Equatable, Sendable {
		var settings: Int?
		var accounts: Int? = 0
		var groups: Int? = 0
		var boards: Int? = 0
		var posts: Int? = 0
		var lines: Int? = 0
		var pictures: Int? = 0
		var bans: Int? = 0
	}

	/// A file or folder, where it goes to, which is relative to the folder of the reset if it is in there, and the new one that
	/// gets its place.
	struct Move: Codable {
		let path: String
		let savedPath: String?
		let newPath: String?
	}

	/// Something that has to go, and what creates the new one.
	private struct Item {
		let path: String
		var isFolder = false
		var create: ((String) throws -> Void)?
	}

	static let administrator = "admin"

	private static let folderName = "Replaced Files", unfinishedSuffix = ".unfinished", listName = "Moved Files.plist"
	private static let configFile = "etc/wired.conf", databaseSuffixes = ["", "-wal", "-shm", "-journal"]
	private static let picturesMark = ".wired-pictures"

	/// Where clients find the server, and where it finds its files.
	private static let settingsOfPlaces = ["port", "address", "files", "certificate", "users", "groups", "news", "banlist", "database",
		"picture folder", "pid", "status"]
	/// With another value, the server could delete what it has stored, or show files that were hidden.
	private static let settingsOfContents = ["history time", "history size", "picture space", "connects time", "events time", "attachments",
		"attachments folder", "ignore expression"]
	/// Those that can be there more than once.
	private static let lists = ["address", "tracker"]

	let kind: Kind
	let contents: Contents
	/// The settings in the file, and the paths that result from them.
	private let settings: [String: [String]]
	private let paths: [String: String]

	init(_ kind: Kind) throws {
		let standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: Self.configFile))
		let config = try Self.read(WCExpandWiredPath(Self.configFile)) { try WCConfig(contentsOfFile: $0) } ?? standard
		let keys = config.keys() as? [String] ?? []

		self.kind = kind
		settings = Dictionary(uniqueKeysWithValues: keys.map { ($0, config.array(forKey: $0) as? [String] ?? []) })

		let paths = Dictionary(uniqueKeysWithValues: Self.settingsOfPlaces.map { ($0, Self.resolved(config.path(forKey: $0))) })
		var contents = Contents()

		if kind != .accounts {
			Self.apply(settings, to: standard, of: kind, filesPath: paths["files"]!)
			contents.settings = Self.countDifferences(config, standard)
		}

		if kind != .settings {
			contents.accounts = try Self.accounts(at: paths["users"]!, type: WCAccountUser)?.accounts().count ?? 0
			contents.groups = try Self.accounts(at: paths["groups"]!, type: WCAccountGroup)?.accounts().count ?? 0
		}

		if kind == .server {
			Self.countDatabase(at: paths["database"]!, into: &contents)
			contents.bans = contents.bans.map { $0 + Self.countBans(at: paths["banlist"]!) }
		}

		self.paths = paths
		self.contents = contents
		try checkItems()
	}

	// MARK: - The files that are there

	/// The server takes them in any encoding, the model only in UTF-8. `nil` if there is no file.
	private static func read<File>(_ path: String, _ open: (String) throws -> File) throws -> File? {
		guard FileManager.default.fileExists(atPath: path) else { return nil }

		let data = try Data(contentsOf: URL(filePath: path))

		if String(data: data, encoding: .utf8) != nil { return try open(path) }

		let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

		defer { try? FileManager.default.removeItem(at: copy) }

		FileManager.default.createFile(atPath: copy.path, contents: Data((String(data: data, encoding: .isoLatin1) ?? "").utf8),
			attributes: [.posixPermissions: 0o600])

		return try open(copy.path)
	}

	private static func accounts(at path: String, type: WCAccountType) throws -> WCAccounts? {
		try read(path) { try WCAccounts(contentsOfFile: $0, type: type) }
	}

	private static func countDifferences(_ config: WCConfig, _ other: WCConfig) -> Int {
		let keys = Set((config.keys() + other.keys()).compactMap { $0 as? String }).subtracting(["user", "group"])

		return keys.count { key in
			lists.contains(key) ? config.array(forKey: key) as? [String] != other.array(forKey: key) as? [String]
				: config.string(forKey: key) != other.string(forKey: key)
		}
	}

	private static func countBans(at path: String) -> Int {
		let lines = (try? read(path) { try WCTextFile(contentsOfFile: $0) })??.lines() as? [String] ?? []

		return lines.count { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
	}

	/// The server may be running, or have crashed. Without its log, the database can be read without creating files beside it.
	private static func countDatabase(at path: String, into contents: inout Contents) {
		guard exists(path) else { return }

		let url = URL(filePath: path).absoluteString + (exists(path + "-wal") ? "?mode=ro" : "?immutable=1")
		var database: OpaquePointer?

		defer { sqlite3_close_v2(database) }

		let isOpen = sqlite3_open_v2(url, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK

		sqlite3_busy_timeout(database, 1000)

		func count(_ rows: String) -> Int? {
			var statement: OpaquePointer?

			defer { sqlite3_finalize(statement) }

			guard isOpen, sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM \(rows)", -1, &statement, nil) == SQLITE_OK,
				sqlite3_step(statement) == SQLITE_ROW else { return nil }

			return Int(sqlite3_column_int64(statement, 0))
		}

		contents.boards = count("boards WHERE NOT deleted")
		contents.posts = count("posts WHERE NOT deleted")
		// The topic is an entry as well.
		contents.lines = count("entries WHERE type != 3 AND NOT deleted")
		contents.pictures = count("pictures WHERE stored AND NOT deleted")
		contents.bans = count("bans WHERE expires > strftime('%s', 'now')")
	}

	// MARK: - What is replaced

	private static func apply(_ settings: [String: [String]], to config: WCConfig, of kind: Kind, filesPath: String) {
		WCInstaller.setUserOf(config)

		for key in settingsOfPlaces + (kind == .settings ? settingsOfContents : []) {
			// Without a path, these two are not written. Everything else needs one, or takes the default.
			guard let values = settings[key], let value = values.last, !value.isEmpty || ["pid", "status"].contains(key) else { continue }

			if key == "port", (try? WCServer.shared().checkPort(Int32(value) ?? 0)) == nil { continue }

			config.setArray(lists.contains(key) ? values : [value], forKey: key)
		}

		// The server only uses a folder that belongs to its database, and leaves the one of the old database alone.
		if kind == .server {
			let path = freePath((filesPath as NSString).appendingPathComponent(config.string(forKey: "attachments folder")))

			config.setString((path as NSString).lastPathComponent, forKey: "attachments folder")
		}
	}

	private func items(password: String? = nil) -> [Item] {
		var items: [Item] = []

		if kind != .accounts {
			let config = Self.resolved(WCExpandWiredPath(Self.configFile))

			items.append(Item(path: config, create: createConfig))
			// The server writes this one before it changes settings for a client.
			items.append(Item(path: config + ".previous"))

			// The application deletes its banners that the settings don't name.
			if let banner = settings["banner"]?.last, banner.hasPrefix(ConfigModel.bannerPrefix), !banner.contains("/") {
				items.append(Item(path: Self.resolved(WCExpandWiredPath(banner))))
			}
		}

		if kind != .settings {
			items.append(Item(path: paths["users"]!) { try createAccounts("users", type: WCAccountUser, password: password, at: $0) })
			items.append(Item(path: paths["groups"]!) { try createAccounts("groups", type: WCAccountGroup, at: $0) })
		}

		if kind == .server {
			let (news, database, pictures) = (paths["news"]!, paths["database"]!, paths["picture folder"]!)

			items.append(Item(path: news) { try Self.createDefault("news", at: $0) })
			items.append(Item(path: news + ".original"))
			items.append(Item(path: paths["banlist"]!) { try Self.createDefault("banlist", at: $0) })
			items += (Self.databaseSuffixes + [".old"]).map { Item(path: database + $0) }

			for item in [Item(path: pictures, isFolder: true, create: Self.createPictureFolder), Item(path: pictures + ".old", isFolder: true)]
				where Self.exists((item.path as NSString).appendingPathComponent(Self.picturesMark)) {
				items.append(item)
			}
		}

		return items
	}

	/// A wrong path in the configuration must not lead to anything else.
	private func checkItems() throws {
		let filesPath = paths["files"]!, dataPath: String = WCDataPath()
		// Somebody may share a folder that has the data folder in it.
		let sharesData = Self.isInside(dataPath, filesPath)

		for item in items() {
			var information = stat()

			if lstat(item.path, &information) == 0,
				information.st_mode & S_IFMT != (item.isFolder ? S_IFDIR : S_IFREG) || Self.isInside(dataPath, item.path) {
				throw Self.error(String(localized: "“\(item.path)” is not what the server needs there"),
					String(localized: "Nothing was changed. Correct the path in etc/wired.conf in the data folder first."))
			}

			if Self.isInside(filesPath, item.path) || (Self.isInside(item.path, filesPath) && !(sharesData && Self.isInside(item.path, dataPath))) {
				throw Self.error(String(localized: "“\(item.path)” is among the shared files"),
					String(localized: "A reset never changes these, so nothing was changed. Move it to another folder first, and correct its path in etc/wired.conf in the data folder."))
			}
		}
	}

	private static func createDefault(_ name: String, at path: String) throws {
		let data = try Data(contentsOf: URL(filePath: WCInstaller.path(ofDefault: name)))

		guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
			throw error(String(localized: "Could not create “\(path)”"), String(cString: strerror(errno)))
		}
	}

	/// A link that leads there must not lead nowhere.
	private static func createPictureFolder(at path: String) throws {
		try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
	}

	private func createConfig(at path: String) throws {
		try Self.createDefault(Self.configFile, at: path)

		let config = try WCConfig(contentsOfFile: path)

		Self.apply(settings, to: config, of: kind, filesPath: paths["files"]!)
		try config.save()
	}

	/// Those of a new server. If there were accounts with the same names, what was written by them, and what was set for them on
	/// boards, stays theirs: a board that was closed for guests must not open. Their privileges and rights are new.
	private func createAccounts(_ name: String, type: WCAccountType, password: String? = nil, at path: String) throws {
		try Self.createDefault(name, at: path)

		let accounts = try WCAccounts(contentsOfFile: path, type: type)
		let oldAccounts = try kind == .accounts ? Self.accounts(at: paths[name]!, type: type) : nil

		for account in accounts.accounts() as? [WCAccount] ?? [] {
			if type == WCAccountUser, account.name() == Self.administrator {
				account.setPassword(password)
			}

			let record: String = oldAccounts?.account(withName: account.name()).map { account.record(withIdentityOf: $0) } ?? account.record()

			accounts.deleteAccount(account)
			accounts.addAccount(WCAccount(record: record, type: type))
		}

		try accounts.save()
	}

	// MARK: - Replacing

	/// Returns where everything is that was replaced: the folder, and what is on other volumes.
	func perform(password: String? = nil) throws -> [URL] {
		let folder = try createFolder()

		do {
			let moves = try prepare(in: folder, password: password)

			for move in moves {
				try Self.carryOut(move, in: folder)
			}

			let finalFolder = folder.deletingPathExtension()

			// From now on, it counts.
			try Self.rename(folder.path, to: finalFolder.path)

			return [finalFolder] + moves.compactMap(\.savedPath).filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
		} catch {
			try Self.undo(folder, keepsNewFiles: false)

			throw error
		}
	}

	func createFolder() throws -> URL {
		let parent = Self.parentFolder
		let name = Date.now.formatted(Date.VerbatimFormatStyle(
			format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
			timeZone: .current, calendar: Calendar(identifier: .gregorian)))
		let folder = URL(filePath: Self.freePath(parent.appending(path: name).path) + Self.unfinishedSuffix, directoryHint: .isDirectory)
		let attributes = [FileAttributeKey.posixPermissions: 0o700]

		try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: attributes)
		// Fails if it is there already.
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: attributes)

		return folder
	}

	/// Creates everything new next to the old, so that only names have to change afterwards. The list of the moves comes first.
	func prepare(in folder: URL, password: String? = nil) throws -> [Move] {
		let date = folder.deletingPathExtension().lastPathComponent
		let items = items(password: password)
		// The server forgets accounts that are missing for a long time, with their profiles and their access to boards.
		let copies = kind == .accounts ? Self.databaseSuffixes.map { paths["database"]! + $0 }.filter(Self.exists) : []
		var names = Set((copies.map { ($0 as NSString).lastPathComponent } + [Self.listName]).map { $0.lowercased() })

		// Files with other paths can have the same name, and undoing takes whatever is there for what was moved.
		func unusedName(_ name: String) -> String {
			var unusedName = name
			var number = 2

			while !names.insert(unusedName.lowercased()).inserted || unusedName.hasPrefix("/") && Self.exists(unusedName) {
				unusedName = "\(name) \(number)"
				number += 1
			}

			return unusedName
		}

		let moves = items.map { item in
			var savedPath: String?

			if Self.exists(item.path) {
				let isOnVolume = Self.volume(of: (item.path as NSString).deletingLastPathComponent) == Self.volume(of: folder.path)

				savedPath = unusedName(isOnVolume ? (item.path as NSString).lastPathComponent : "\(item.path) \(date)")
			}

			return Move(path: item.path, savedPath: savedPath, newPath: item.create == nil ? nil : unusedName("\(item.path) \(date).new"))
		}

		let encoder = PropertyListEncoder()

		encoder.outputFormat = .xml
		try encoder.encode(moves).write(to: folder.appending(path: Self.listName), options: .atomic)
		try Self.synchronize(folder.appending(path: Self.listName).path)
		try Self.synchronize(folder.path)
		try Self.synchronize(Self.parentFolder.path)

		for (item, move) in zip(items, moves) {
			if let newPath = move.newPath {
				try item.create?(newPath)
				try Self.synchronize(newPath)
			}
		}

		for path in copies {
			try FileManager.default.copyItem(atPath: path, toPath: folder.appending(path: (path as NSString).lastPathComponent).path)
		}

		return moves
	}

	static func carryOut(_ move: Move, in folder: URL) throws {
		if let savedPath = move.savedPath {
			try rename(move.path, to: absolutePath(savedPath, in: folder))
		}

		if let newPath = move.newPath {
			try rename(newPath, to: move.path)
		}
	}

	// MARK: - Undoing

	private static var parentFolder: URL {
		URL(filePath: WCExpandWiredPath(folderName), directoryHint: .isDirectory)
	}

	/// Those of resets that were interrupted, because the application or the computer crashed.
	private static var unfinishedFolders: [URL] {
		let names = (try? FileManager.default.contentsOfDirectory(atPath: parentFolder.path)) ?? []

		return names.filter { $0.hasSuffix(unfinishedSuffix) }.map { parentFolder.appending(path: $0, directoryHint: .isDirectory) }
	}

	static var isUnfinished: Bool {
		!unfinishedFolders.isEmpty
	}

	/// Also one that ends again and again, which the system would start in the middle of a reset.
	static func stopServer() throws {
		if WCServer.shared().isRunning() {
			try WCServer.shared().stop()
		} else {
			try WCLaunchAgent.shared().remove()
		}
	}

	/// The server may have been started by the system meanwhile.
	static func undoUnfinished() throws {
		try stopServer()

		for folder in unfinishedFolders {
			try undo(folder, keepsNewFiles: true)
		}
	}

	/// Can be repeated if it is interrupted as well. New files are kept beside the old if something may have written to them.
	static func undo(_ folder: URL, keepsNewFiles: Bool) throws {
		let list = folder.appending(path: listName)

		// Nothing has been moved without it. If it was lost, whatever is in the folder stays there.
		guard exists(list.path) else {
			return try rename(folder.path, to: freePath(folder.deletingPathExtension().path))
		}

		do {
			let moves = try PropertyListDecoder().decode([Move].self, from: Data(contentsOf: list))

			for move in moves.reversed() {
				let savedPath = move.savedPath.map { absolutePath($0, in: folder) }
				// Without an old and a new file, this one belongs to another that was replaced, such as the log of the database, or
				// it has nothing to do with the reset.
				let isReplaced = if let savedPath { exists(savedPath) } else {
					move.newPath != nil || moves.contains {
						move.path.hasPrefix($0.path) && $0.savedPath.map { exists(absolutePath($0, in: folder)) } ?? false
					}
				}

				if isReplaced, exists(move.path) {
					let newPath = freePath("\(move.path) \(folder.deletingPathExtension().lastPathComponent).unused")

					try rename(move.path, to: newPath)

					if !keepsNewFiles {
						try remove(newPath)
					}
				}

				if isReplaced, let savedPath {
					try rename(savedPath, to: move.path)
				}

				if let newPath = move.newPath, exists(newPath) {
					try remove(newPath)
				}
			}
		} catch {
			throw Self.error(String(localized: "The files of the server could not be put back"),
				String(localized: "They are in “\(folder.path)”. The application tries it again when you open it. \(error.localizedDescription)"))
		}

		try FileManager.default.removeItem(at: folder)
	}

	/// A folder in which the server has already put something stays.
	private static func remove(_ path: String) throws {
		if Darwin.remove(path) != 0, errno != ENOTEMPTY {
			throw error(String(localized: "Could not delete “\(path)”"), String(cString: strerror(errno)))
		}
	}

	// MARK: - Paths

	private static func absolutePath(_ path: String, in folder: URL) -> String {
		path.hasPrefix("/") ? path : folder.appending(path: path).path
	}

	/// A link stays one: what it leads to is replaced.
	private static func resolved(_ path: String) -> String {
		(path as NSString).resolvingSymlinksInPath
	}

	private static func exists(_ path: String) -> Bool {
		var information = stat()

		return lstat(path, &information) == 0
	}

	/// This path, with a number if there is something already.
	private static func freePath(_ path: String) -> String {
		var freePath = path
		var number = 2

		while exists(freePath) {
			freePath = "\(path) \(number)"
			number += 1
		}

		return freePath
	}

	/// Files that are moved must be on the disk before, in case that the power fails.
	private static func synchronize(_ path: String) throws {
		let descriptor = open(path, O_RDONLY | O_CLOEXEC)

		defer { close(descriptor) }

		guard descriptor >= 0, fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
			throw error(String(localized: "Could not create “\(path)”"), String(cString: strerror(errno)))
		}
	}

	private static func volume(of path: String) -> dev_t? {
		var information = stat()

		return stat(path, &information) == 0 ? information.st_dev : nil
	}

	/// Whether it is this folder, or somewhere in it, whatever the name of the folder is. The path itself may not exist.
	private static func isInside(_ path: String, _ folder: String) -> Bool {
		var information = stat(), folderInformation = stat()
		var path = resolved(path)

		guard stat(folder, &folderInformation) == 0 else { return path == folder || path.hasPrefix(folder + "/") }

		while true {
			if stat(path, &information) == 0, information.st_dev == folderInformation.st_dev, information.st_ino == folderInformation.st_ino {
				return true
			}

			let parent = (path as NSString).deletingLastPathComponent

			if parent == path || parent.isEmpty { return false }

			path = parent
		}
	}

	/// Never replaces anything.
	static func rename(_ path: String, to newPath: String) throws {
		if renamex_np(path, newPath, UInt32(RENAME_EXCL)) == 0 { return }

		var code = errno

		// Not every volume knows this.
		if code == ENOTSUP, !exists(newPath) {
			if Darwin.rename(path, newPath) == 0 { return }

			code = errno
		}

		throw error(String(localized: "Could not move “\(path)”"), String(cString: strerror(code)))
	}

	private static func error(_ description: String, _ reason: String) -> any Error {
		WCErrorWithDescription(description, reason)
	}
}
