import Foundation
import WiredServerModel

/// Puts the files of a new server in the place of those of this one, see `FileExchange`. The shared files are never touched.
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

	static let administrator = "admin"
	private static let guest = "guest"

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

	init(_ kind: Kind) throws {
		try self.init(kind, of: ServerFiles())
	}

	private init(_ kind: Kind, of files: ServerFiles) throws {
		let standard = try WCConfig(contentsOfFile: WCInstaller.path(ofDefault: ServerFiles.configFile))
		let config = files.config, paths = files.paths
		let keys = config.keys() as? [String] ?? []

		self.kind = kind
		settings = Dictionary(uniqueKeysWithValues: keys.map { ($0, config.array(forKey: $0) as? [String] ?? []) })

		var contents = Contents()

		if kind != .accounts {
			Self.apply(settings, to: standard, of: kind, filesPath: paths["files"]!)
			contents.settings = Self.countDifferences(config, standard)
		}

		if kind != .settings {
			let users = ServerFiles.accounts(at: paths["users"]!, type: WCAccountUser)

			contents.accounts = Files.exists(paths["users"]!) ? users?.accounts().count : 0
			contents.groups = ServerFiles.countAccounts(at: paths["groups"]!, type: WCAccountGroup)
			contents.guest = users?.account(withName: Self.guest).map { $0.hasPassword() ? .closed : .open } ?? .none
		}

		if kind == .server {
			let counts = ServerDatabase.counts(at: paths["database"]!)

			(contents.boards, contents.posts, contents.lines, contents.pictures) = (counts.boards, counts.posts, counts.lines, counts.pictures)
			contents.bans = counts.bans.map { $0 + ServerFiles.countBans(at: paths["banlist"]!) }

			let attachments: String = config.string(forKey: "attachments folder")

			if !attachments.isEmpty, Files.exists((paths["files"]! as NSString).appendingPathComponent(attachments)) {
				contents.attachments = attachments
			}
		}

		self.paths = paths
		self.contents = contents
		try checkItems()
	}

	// MARK: - The files that are there

	private static func countDifferences(_ config: WCConfig, _ other: WCConfig) -> Int {
		let keys = Set((config.keys() + other.keys()).compactMap { $0 as? String }).subtracting(["user", "group"])

		return keys.count { key in
			lists.contains(key) ? config.array(forKey: key) as? [String] != other.array(forKey: key) as? [String]
				: config.string(forKey: key) != other.string(forKey: key)
		}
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
			let path = Files.freePath((filesPath as NSString).appendingPathComponent(config.string(forKey: "attachments folder")))

			config.setString((path as NSString).lastPathComponent, forKey: "attachments folder")
		}
	}

	/// The settings come last, as the limits of new ones could make a server delete what is in the old database.
	private func items(password: String? = nil) -> [FileExchange.Item] {
		var items: [FileExchange.Item] = []

		if kind == .server {
			let (news, database, pictures) = (paths["news"]!, paths["database"]!, paths["picture folder"]!)

			items += (ServerDatabase.suffixes + [".old"]).map { FileExchange.Item(path: database + $0) }

			for item in [FileExchange.Item(path: pictures, isFolder: true, create: Self.createPictureFolder), FileExchange.Item(path: pictures + ".old", isFolder: true)]
				where Files.exists((item.path as NSString).appendingPathComponent(Self.picturesMark)) {
				items.append(item)
			}

			items.append(FileExchange.Item(path: news) { try Self.createDefault("news", at: $0) })
			items += [".original", ".authors"].map { FileExchange.Item(path: news + $0) }
			items.append(FileExchange.Item(path: paths["banlist"]!) { try Self.createDefault("banlist", at: $0) })
		}

		if kind != .settings {
			items.append(FileExchange.Item(path: paths["users"]!) { try createAccounts("users", type: WCAccountUser, password: password, at: $0) })
			items.append(FileExchange.Item(path: paths["groups"]!) { try createAccounts("groups", type: WCAccountGroup, at: $0) })
		}

		if kind != .accounts {
			let config = Files.resolved(WCExpandWiredPath(ServerFiles.configFile))

			// The application deletes its banners that the settings don't name.
			if let banner = settings["banner"]?.last, banner.hasPrefix(ConfigModel.bannerPrefix), !banner.contains("/") {
				items.append(FileExchange.Item(path: Files.resolved(WCExpandWiredPath(banner))))
			}

			// The server writes this one before it changes settings for a client.
			items.append(FileExchange.Item(path: config + ".previous"))
			items.append(FileExchange.Item(path: config, create: createConfig))
		}

		return items
	}

	/// A wrong path in the configuration must not lead to anything else.
	private func checkItems() throws {
		let places = items().map(\.path) + (kind == .server ? [paths["picture folder"]!] : [])

		// What isn't found there now would meet the new settings later.
		if let folder = places.lazy.compactMap({ WCInstaller.missingFolder(ofPath: $0, outside: WCDataPath()) }).first {
			throw WCErrorWithDescription(Files.exists(folder) ? String(localized: "The folder “\(folder)” is empty") : String(localized: "The folder “\(folder)” is missing"),
				String(localized: "Nothing was changed. If it is on a volume that is not connected, connect it. Otherwise correct the path in etc/wired.conf in the data folder first."))
		}

		let filesPath = paths["files"]!, dataPath: String = WCDataPath()
		// Somebody may share a folder that has the data folder in it.
		let sharesData = Files.isInside(dataPath, filesPath)

		for item in items() {
			var information = stat()

			if lstat(item.path, &information) == 0,
				information.st_mode & S_IFMT != (item.isFolder ? S_IFDIR : S_IFREG) || Files.isInside(dataPath, item.path) {
				throw WCErrorWithDescription(String(localized: "“\(item.path)” is not what the server needs there"),
					String(localized: "Nothing was changed. Correct the path in etc/wired.conf in the data folder first."))
			}

			if Files.isInside(filesPath, item.path) || (Files.isInside(item.path, filesPath) && !(sharesData && Files.isInside(item.path, dataPath))) {
				throw WCErrorWithDescription(String(localized: "“\(item.path)” is among the shared files"),
					String(localized: "A reset never changes these, so nothing was changed. Move it to another folder first, and correct its path in etc/wired.conf in the data folder."))
			}
		}
	}

	private static func createDefault(_ name: String, at path: String) throws {
		let data = try Data(contentsOf: URL(filePath: WCInstaller.path(ofDefault: name)))

		guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
			throw WCErrorWithDescription(String(localized: "Could not create “\(path)”"), String(cString: strerror(errno)))
		}
	}

	/// A link that leads there must not lead nowhere.
	private static func createPictureFolder(at path: String) throws {
		try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
	}

	private func createConfig(at path: String) throws {
		try Self.createDefault(ServerFiles.configFile, at: path)

		let config = try WCConfig(contentsOfFile: path)

		Self.apply(settings, to: config, of: kind, filesPath: paths["files"]!)
		try config.save()
	}

	/// Those of a new server. If there were accounts with the same names, what was written by them, and what was set for them on
	/// boards, stays theirs: a board that was closed for guests must not open. Their privileges and rights are new.
	private func createAccounts(_ name: String, type: WCAccountType, password: String? = nil, at path: String) throws {
		try Self.createDefault(name, at: path)

		let accounts = try WCAccounts(contentsOfFile: path, type: type)
		let oldAccounts = kind == .accounts ? ServerFiles.accounts(at: paths[name]!, type: type) : nil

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

	static func perform(_ kind: Kind, password: String? = nil) -> FileExchange.Outcome {
		FileExchange.perform {
			let files = try ServerFiles(), reset = try ServerReset(kind, of: files)

			try files.checkUse(replacesDatabase: kind != .settings)

			return { try reset.prepare(in: $0, password: password) }
		}
	}

	func prepare(in folder: URL, password: String? = nil, wasRunning: Bool = false) throws -> [FileExchange.Move] {
		// The server forgets accounts that are missing for a long time, with their profiles and their access to boards.
		let copies = kind == .accounts ? ServerDatabase.suffixes.map { paths["database"]! + $0 }.filter(Files.exists) : []

		return try FileExchange.prepare(items(password: password), copies: copies, in: folder, wasRunning: wasRunning)
	}
}
