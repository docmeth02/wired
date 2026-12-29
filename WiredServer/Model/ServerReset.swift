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

	/// The account that needs no password. A server that had none, or one with a password, gets none.
	enum Guest: Sendable {
		case none, open, closed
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
		var guest = Guest.none
		/// The folder for pictures among the shared files, which stays, if there is one.
		var attachments: String?
	}

	/// A file or folder, where it goes to, and the new one that gets its place. Paths are relative to the data folder if they are
	/// in there, as it can be moved, and that of a saved file to the folder of the reset.
	struct Move: Codable {
		let path: String
		let savedPath: String?
		let newPath: String?
	}

	private struct List: Codable {
		let wasRunning: Bool
		/// The system starts the server at login, but only once.
		var bootSession = ServerReset.bootSession
		let moves: [Move]
	}

	struct Outcome: Sendable {
		/// Where everything is that was replaced: the folder, and what is on other volumes. Empty if nothing has changed.
		var replaced: [URL] = []
		/// What a server has written meanwhile, and is not used after everything was put back.
		var unused: [URL] = []
		var errors: [any Error] = []
		/// The files could not even be put back.
		var isStuck = false
		var isRunning = false
	}

	/// Something that has to go, and what creates the new one.
	private struct Item {
		let path: String
		var isFolder = false
		var create: ((String) throws -> Void)?
	}

	static let administrator = "admin"
	private static let guest = "guest"

	private static let folderName = "Replaced Files", unfinishedSuffix = ".unfinished", listName = "Moved Files.plist"
	private static let configFile = "etc/wired.conf", databaseSuffixes = ["", "-wal", "-shm", "-journal"]
	private static let picturesMark = ".wired-pictures"

	/// Where clients find the server, and where it finds its files.
	private static let settingsOfPlaces = ["port", "address", "files", "certificate", "users", "groups", "news", "banlist", "database",
		"picture folder", "pid", "status"]
	/// With another value, the server could delete what it has stored, or show files that were hidden.
	private static let settingsOfContents = ["history time", "history size", "picture space", "connects time", "events time", "attachments",
		"attachments folder", "ignore expression"]
	/// Of these, those that are 0 for the server if nothing is there.
	private static let numbersOfContents = ["history time", "history size", "picture space", "connects time", "events time", "attachments"]
	/// Those that can be there more than once.
	private static let lists = ["address", "tracker"]

	let kind: Kind
	let contents: Contents
	/// The settings in the file, and the paths that result from them.
	private let settings: [String: [String]]
	private let paths: [String: String]
	private let port: Int32

	init(_ kind: Kind) throws {
		let standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: Self.configFile))
		let config = try Self.read(WCExpandWiredPath(Self.configFile)) { try WCConfig(contentsOfFile: $0) } ?? standard
		let keys = config.keys() as? [String] ?? []

		self.kind = kind
		port = config.int(forKey: "port")
		settings = Dictionary(uniqueKeysWithValues: keys.map { ($0, config.array(forKey: $0) as? [String] ?? []) })

		let paths = Dictionary(uniqueKeysWithValues: Self.settingsOfPlaces.map { ($0, Self.resolved(config.path(forKey: $0))) })
		var contents = Contents()

		if kind != .accounts {
			Self.apply(settings, to: standard, of: kind, filesPath: paths["files"]!)
			contents.settings = Self.countDifferences(config, standard)
		}

		if kind != .settings {
			let users = Self.accounts(at: paths["users"]!, type: WCAccountUser)

			contents.accounts = Self.exists(paths["users"]!) ? users?.accounts().count : 0
			contents.groups = Self.exists(paths["groups"]!) ? Self.accounts(at: paths["groups"]!, type: WCAccountGroup)?.accounts().count : 0
			contents.guest = users?.account(withName: Self.guest).map { $0.hasPassword() ? .closed : .open } ?? .none
		}

		if kind == .server {
			Self.countDatabase(at: paths["database"]!, into: &contents)
			contents.bans = contents.bans.map { $0 + Self.countBans(at: paths["banlist"]!) }

			let attachments: String = config.string(forKey: "attachments folder")

			if !attachments.isEmpty, Self.exists((paths["files"]! as NSString).appendingPathComponent(attachments)) {
				contents.attachments = attachments
			}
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

	/// `nil` also if they can't be read, which must not prevent a reset.
	private static func accounts(at path: String, type: WCAccountType) -> WCAccounts? {
		(try? read(path) { try WCAccounts(contentsOfFile: $0, type: type) }) ?? nil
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
			guard let values = settings[key], var value = values.last else { continue }

			if value.isEmpty && numbersOfContents.contains(key) { value = "0" }

			// Without a path, these two are not written. Everything else needs one, or takes the default.
			guard !value.isEmpty || ["pid", "status"].contains(key) else { continue }

			if key == "port", (try? WCServer.shared().checkPort(Int32(value) ?? 0)) == nil { continue }

			config.setArray(lists.contains(key) ? values : [value], forKey: key)
		}

		// The server only uses a folder that belongs to its database, and leaves the one of the old database alone.
		if kind == .server {
			let path = freePath((filesPath as NSString).appendingPathComponent(config.string(forKey: "attachments folder")))

			config.setString((path as NSString).lastPathComponent, forKey: "attachments folder")
		}
	}

	/// The settings come last, as the limits of new ones could make a server delete what is in the old database.
	private func items(password: String? = nil) -> [Item] {
		var items: [Item] = []

		if kind == .server {
			let (news, database, pictures) = (paths["news"]!, paths["database"]!, paths["picture folder"]!)

			items += (Self.databaseSuffixes + [".old"]).map { Item(path: database + $0) }

			for item in [Item(path: pictures, isFolder: true, create: Self.createPictureFolder), Item(path: pictures + ".old", isFolder: true)]
				where Self.exists((item.path as NSString).appendingPathComponent(Self.picturesMark)) {
				items.append(item)
			}

			items.append(Item(path: news) { try Self.createDefault("news", at: $0) })
			items += [".original", ".authors"].map { Item(path: news + $0) }
			items.append(Item(path: paths["banlist"]!) { try Self.createDefault("banlist", at: $0) })
		}

		if kind != .settings {
			items.append(Item(path: paths["users"]!) { try createAccounts("users", type: WCAccountUser, password: password, at: $0) })
			items.append(Item(path: paths["groups"]!) { try createAccounts("groups", type: WCAccountGroup, at: $0) })
		}

		if kind != .accounts {
			let config = Self.resolved(WCExpandWiredPath(Self.configFile))

			// The application deletes its banners that the settings don't name.
			if let banner = settings["banner"]?.last, banner.hasPrefix(ConfigModel.bannerPrefix), !banner.contains("/") {
				items.append(Item(path: Self.resolved(WCExpandWiredPath(banner))))
			}

			// The server writes this one before it changes settings for a client.
			items.append(Item(path: config + ".previous"))
			items.append(Item(path: config, create: createConfig))
		}

		return items
	}

	/// A wrong path in the configuration must not lead to anything else.
	private func checkItems() throws {
		let places = items().map(\.path) + (kind == .server ? [paths["picture folder"]!] : [])

		// What isn't found there now would meet the new settings later.
		if let folder = places.map({ ($0 as NSString).deletingLastPathComponent }).first(where: { !Self.exists($0) }) {
			throw Self.error(String(localized: "The folder “\(folder)” is missing"),
				String(localized: "Nothing was changed. If it is on a volume that is not connected, connect it. Otherwise correct the path in etc/wired.conf in the data folder first."))
		}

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
		let oldAccounts = kind == .accounts ? Self.accounts(at: paths[name]!, type: type) : nil

		for account in accounts.accounts() as? [WCAccount] ?? [] {
			if type == WCAccountUser, account.name() == Self.administrator {
				account.setPassword(password)
			}

			let record: String = oldAccounts?.account(withName: account.name()).map { account.record(withIdentityOf: $0) } ?? account.record()

			accounts.deleteAccount(account)

			if type != WCAccountUser || account.name() != Self.guest || contents.guest == .open {
				accounts.addAccount(WCAccount(record: record, type: type))
			}
		}

		try accounts.save()
	}

	// MARK: - Replacing

	/// Stops a running server, and starts it again in any case, unless its files could not be put back.
	static func perform(_ kind: Kind, password: String? = nil) -> Outcome {
		var outcome = Outcome()

		do {
			try withLock(waits: false) {
				// By another copy of the application, since this one was opened.
				guard !isUnfinished else {
					outcome.isStuck = true

					throw error(String(localized: "A reset of the server was interrupted"),
						String(localized: "Open the application again. It puts the files back."))
				}

				let wasRunning = WCServer.shared().isRunning()

				if wasRunning {
					// Otherwise it would stay off.
					try WCLaunchAgent.shared().canStart()
				}

				defer {
					outcome.isStuck = isUnfinished

					if wasRunning, !outcome.isStuck {
						start(&outcome)
					}
				}

				try stopServer()

				// The server may have changed its files since the question.
				let reset = try ServerReset(kind)

				try reset.checkUse()
				outcome.replaced = try reset.replace(password: password, wasRunning: wasRunning)
			}
		} catch {
			outcome.errors.insert(error, at: 0)
		}

		return outcome
	}

	private static func start(_ outcome: inout Outcome) {
		do {
			try WCServer.shared().start()
		} catch {
			outcome.errors.append(error)
		}
	}

	/// Also one that ends again and again, which the system would start in the middle of a reset.
	private static func stopServer() throws {
		if WCServer.shared().isRunning() {
			try WCServer.shared().stop()
		} else {
			try WCLaunchAgent.shared().remove()
		}
	}

	/// Of several copies of the application, only one can move files.
	static func withLock<Value>(waits: Bool, _ body: () throws -> Value) throws -> Value {
		try FileManager.default.createDirectory(at: parentFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

		let descriptor = open(parentFolder.path, O_RDONLY | O_CLOEXEC)

		defer { close(descriptor) }

		guard descriptor >= 0, flock(descriptor, waits ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
			throw error(String(localized: "The server is being reset already"),
				String(localized: "Another copy of Wired Classic Server does this. Try again in a moment."))
		}

		return try body()
	}

	/// A server that somebody has started in Terminal would go on with the old files. If one has crashed, this also completes the
	/// database with what is still in its log. It only reads otherwise, as SQLite would write into a file that is no database.
	private func checkUse() throws {
		if (try? WCServer.shared().checkPort(port)) != nil {
			do {
				try WCServer.shared().checkUse(ofPort: port)
			} catch {
				throw Self.error(error.localizedDescription, Self.useByOthers)
			}
		}

		// Not even that is written if it is among the shared files.
		guard kind != .settings, Self.exists(paths["database"]!), !Self.isInside(paths["database"]!, paths["files"]!) else { return }

		var database: OpaquePointer?

		defer { sqlite3_close_v2(database) }

		guard sqlite3_open_v2(paths["database"]!, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return }

		// Whatever else is wrong with it, it can be moved.
		if [SQLITE_BUSY, SQLITE_LOCKED].contains(sqlite3_exec(database,
			"PRAGMA locking_mode = EXCLUSIVE; SELECT COUNT(*) FROM sqlite_master; PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)) {
			throw Self.error(String(localized: "The database of the server is in use"), Self.useByOthers)
		}
	}

	private static var useByOthers: String {
		String(localized: "Another program uses it, perhaps a server that was started in Terminal. Quit that program and try again. Nothing was changed.")
	}

	private func replace(password: String?, wasRunning: Bool) throws -> [URL] {
		let folder = try createFolder()

		do {
			let moves = try prepare(in: folder, password: password, wasRunning: wasRunning)

			for move in moves {
				try Self.carryOut(move, in: folder)
			}

			let finalFolder = folder.deletingPathExtension()

			try Self.synchronize(folder.path)
			// From now on, it counts.
			try Self.rename(folder.path, to: finalFolder.path)
			try? Self.synchronize(Self.parentFolder.path)

			return [finalFolder] + moves.compactMap(\.savedPath).filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
		} catch {
			try Self.undo(folder, keepsNewFiles: false)

			throw Self.error(error.localizedDescription, [(error as NSError).localizedRecoverySuggestion,
				String(localized: "Everything is as it was before.")].compactMap { $0 }.joined(separator: " "))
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
	func prepare(in folder: URL, password: String? = nil, wasRunning: Bool = false) throws -> [Move] {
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

			let newPath = item.create == nil ? nil : unusedName("\(item.path) \(date).new")

			return Move(path: Self.relativePath(item.path), savedPath: savedPath, newPath: newPath.map(Self.relativePath))
		}

		let encoder = PropertyListEncoder()

		encoder.outputFormat = .xml
		try encoder.encode(List(wasRunning: wasRunning, moves: moves)).write(to: folder.appending(path: Self.listName), options: .atomic)
		try Self.synchronize(folder.appending(path: Self.listName).path)
		try Self.synchronize(folder.path)
		try Self.synchronize(Self.parentFolder.path)

		for (item, move) in zip(items, moves) {
			if let newPath = move.newPath.map(Self.absolutePath) {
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
		let path = absolutePath(move.path)

		switch (move.savedPath.map { absolutePath($0, in: folder) }, move.newPath.map(absolutePath)) {
		case let (savedPath?, newPath?): try replace(path, with: newPath, savingAs: savedPath)
		case let (savedPath?, nil): try rename(path, to: savedPath)
		case let (nil, newPath?): try rename(newPath, to: path)
		case (nil, nil): break
		}
	}

	/// A file is never missing in its place: older versions of the application would take a data folder without settings for a
	/// damaged one, and move it away. So it gets a second name, and then the other one replaces it at once.
	private static func replace(_ path: String, with otherPath: String, savingAs savedPath: String) throws {
		if isSame(path, savedPath) || link(path, savedPath) == 0 {
			guard Darwin.rename(otherPath, path) == 0 else { throw moveError(path) }
		} else {
			// Folders have only one name, and so do files on some volumes.
			try rename(path, to: savedPath)
			try rename(otherPath, to: path)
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

	private static var bootSession: String {
		var session = [UInt8](repeating: 0, count: 64)
		var size = session.count

		sysctlbyname("kern.bootsessionuuid", &session, &size, nil, 0)

		return String(decoding: session.prefix { $0 != 0 }, as: UTF8.self)
	}

	/// The server runs again if it was running before, or if it would have started at a login since: it doesn't start as long as
	/// there is a folder that is not finished. `nil` if there is none any more.
	static func recover() throws -> Outcome? {
		try withLock(waits: true) {
			let folders = unfinishedFolders

			if folders.isEmpty { return nil }

			var outcome = Outcome()
			var wasRunning = WCServer.shared().isRunning()

			try stopServer()
			// One from before resets were known may be running. It would write to the files that are put back.
			try (try? ServerReset(.server))?.checkUse()

			for folder in folders {
				let (hasServer, unused) = try undo(folder, keepsNewFiles: true)

				wasRunning = wasRunning || hasServer
				outcome.unused += unused
			}

			if wasRunning {
				start(&outcome)
			}

			outcome.isRunning = WCServer.shared().isRunning()

			return outcome
		}
	}

	/// Can be repeated if it is interrupted as well. New files are kept beside the old if something may have written to them.
	@discardableResult
	static func undo(_ folder: URL, keepsNewFiles: Bool) throws -> (wasRunning: Bool, unused: [URL]) {
		let path = folder.appending(path: listName).path

		guard exists(path) else {
			// Nothing has been moved without it. If it was lost, whatever is in the folder stays there.
			if rmdir(folder.path) != 0 {
				try rename(folder.path, to: freePath(folder.deletingPathExtension().path))
			}

			return (false, [])
		}

		let failure = String(localized: "The files of the server could not be put back")

		guard let list = try? PropertyListDecoder().decode(List.self, from: Data(contentsOf: URL(filePath: path))) else {
			throw error(failure, String(localized: "“\(path)”, the list of what was replaced, can’t be read. Quit the application and move the files from its folder back by hand: “wired.conf” to “etc”, the others to the data folder. Then remove “.unfinished” from the name of the folder."))
		}

		if let missingFolder = list.moves.lazy.compactMap({ missingFolder(of: $0, in: folder) }).first {
			throw error(failure, String(localized: "The folder “\(missingFolder)” is missing. If it is on a volume that is not connected, connect it and try again. The old files are in “\(folder.path)”, or beside their places on other volumes."))
		}

		do {
			let unused = try list.moves.reversed().compactMap { try undo($0, of: list.moves, in: folder) }

			if !keepsNewFiles {
				try unused.forEach(remove)
			}

			try synchronize(folder.path)
			try FileManager.default.removeItem(at: folder)

			let wouldHaveStarted = list.bootSession != bootSession && WCLaunchAgent.shared().startsAtLogin()

			return (list.wasRunning || wouldHaveStarted, keepsNewFiles ? unused.map { URL(filePath: $0) } : [])
		} catch {
			throw Self.error(failure,
				String(localized: "They are in “\(folder.path)”. The application tries it again when you open it. \(error.localizedDescription)"))
		}
	}

	/// A volume may not be connected, or only leave the empty folder where it is mounted. Its files are not there then, as if they
	/// had never been moved.
	private static func missingFolder(of move: Move, in folder: URL) -> String? {
		let path = absolutePath(move.path), place = (path as NSString).deletingLastPathComponent

		if !exists(place) { return place }

		guard let savedPath = move.savedPath, savedPath.hasPrefix("/"), !exists(savedPath), !exists(path) else { return nil }

		return volume(of: place) == volume(of: folder.path) ? place : nil
	}

	/// Returns where the new file is now, if it was in use.
	private static func undo(_ move: Move, of moves: [Move], in folder: URL) throws -> String? {
		let path = absolutePath(move.path), savedPath = move.savedPath.map { absolutePath($0, in: folder) }
		var unusedPath: String?

		if let savedPath, isSame(savedPath, path) {
			// Only the second name.
			try remove(savedPath)
		} else {
			// Without an old and a new file, this one belongs to another that was replaced, such as the log of the database, or
			// it has nothing to do with the reset.
			let isReplaced = if let savedPath { exists(savedPath) } else {
				move.newPath != nil || moves.contains {
					move.path.hasPrefix($0.path) && $0.savedPath.map { exists(absolutePath($0, in: folder)) } ?? false
				}
			}

			if isReplaced, exists(path) {
				let name = "\(path) \(folder.deletingPathExtension().lastPathComponent).unused"
				// It has this name already if undoing was interrupted as well.
				let newName = isSame(path, name) ? name : freePath(name)

				if let savedPath {
					try replace(path, with: savedPath, savingAs: newName)
				} else {
					try rename(path, to: newName)
				}

				unusedPath = newName
			} else if isReplaced, let savedPath {
				try rename(savedPath, to: path)
			}
		}

		if let newPath = move.newPath.map(absolutePath), exists(newPath) {
			try remove(newPath)
		}

		return unusedPath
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

	static func absolutePath(_ path: String) -> String {
		absolutePath(path, in: URL(filePath: resolved(WCDataPath())))
	}

	private static func relativePath(_ path: String) -> String {
		let folder = resolved(WCDataPath()) + "/"

		return path.hasPrefix(folder) ? String(path.dropFirst(folder.count)) : path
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

	/// Whether both are names of the same file.
	private static func isSame(_ path: String, _ otherPath: String) -> Bool {
		var information = stat(), otherInformation = stat()

		return lstat(path, &information) == 0 && lstat(otherPath, &otherInformation) == 0
			&& information.st_dev == otherInformation.st_dev && information.st_ino == otherInformation.st_ino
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
	private static func rename(_ path: String, to newPath: String) throws {
		if renamex_np(path, newPath, UInt32(RENAME_EXCL)) == 0 { return }

		// Not every volume knows this.
		if errno == ENOTSUP, !exists(newPath), Darwin.rename(path, newPath) == 0 { return }

		throw moveError(path)
	}

	private static func moveError(_ path: String) -> any Error {
		let reason = String(cString: strerror(errno))

		return error(String(localized: "Could not move “\(path)”"), reason)
	}

	private static func error(_ description: String, _ reason: String) -> any Error {
		WCErrorWithDescription(description, reason)
	}
}
