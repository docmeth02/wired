import Foundation
import WiredServerModel

/// Where the server has its files, as its settings say. Links are resolved: what they lead to counts.
struct ServerFiles {
	static let configFile = "etc/wired.conf"

	/// A file in the folder for pictures by which the server knows it again.
	static let markOfPictures = ".wired-pictures"
	/// The same in the folder for public pictures among the shared files.
	static let markOfAttachments = ".wired/attachments"

	/// The settings that are the path of a file or folder.
	static let settingsOfPaths = ["files", "certificate", "users", "groups", "news", "banlist", "database", "picture folder", "pid",
		"status"]

	/// Those in the file, or without one those of a new server.
	let config: WCConfig
	/// The paths that result from them.
	let paths: [String: String]

	init() throws {
		config = try Self.read(WCExpandWiredPath(Self.configFile)) { try WCConfig(contentsOfFile: $0) }
			?? WCConfig(contentsOfFile: WCInstaller.path(ofDefault: Self.configFile))
		paths = Dictionary(uniqueKeysWithValues: Self.settingsOfPaths.map { [config] in ($0, Files.resolved(config.path(forKey: $0))) })
	}

	/// What lies in the data folder, or wherever the user has chosen, and is not named in the settings of the server. Nothing of a
	/// backup may take its place.
	static var otherPaths: [String] {
		[WCExpandWiredPath(FileExchange.folderName), WCSettings.shared().logFile(), WCSettings.path()].map { Files.resolved($0) }
	}

	/// What such a file says, or `nil` if there is none.
	static func mark(at path: String) -> String? {
		(try? Data(contentsOf: URL(filePath: path))).map(mark)
	}

	static func mark(in data: Data) -> String {
		text(of: data).trimmingCharacters(in: .whitespacesAndNewlines)
	}

	/// `nil` if the setting is empty.
	func path(ofSetting key: String) -> String? {
		config.string(forKey: key).isEmpty ? nil : Files.resolved(config.path(forKey: key))
	}

	/// Where the server has its file for this, or `nil` if the settings name none.
	func path(of role: Backup.Role) -> String? {
		switch role {
		case .settings: Files.resolved(WCExpandWiredPath(Self.configFile))
		case .banner: path(ofSetting: "banner")
		case .originalNews: paths["news"].map { $0 + ".original" }
		case .newsAuthors: paths["news"].map { $0 + ".authors" }
		case .pictures: paths["picture folder"]
		default: paths[role.rawValue]
		}
	}

	/// Of a file in any encoding.
	static func text(of data: Data) -> String {
		String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
	}

	/// The server takes them in any encoding, the model only in UTF-8. `nil` if there is no file.
	static func read<File>(_ path: String, _ open: (String) throws -> File) throws -> File? {
		guard FileManager.default.fileExists(atPath: path) else { return nil }

		let data = try Data(contentsOf: URL(filePath: path))

		if String(data: data, encoding: .utf8) != nil { return try open(path) }

		let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

		defer { try? FileManager.default.removeItem(at: copy) }

		FileManager.default.createFile(atPath: copy.path, contents: Data(text(of: data).utf8),
			attributes: [.posixPermissions: 0o600])

		return try open(copy.path)
	}

	/// `nil` if they can't be read.
	static func accounts(at path: String, type: WCAccountType) -> WCAccounts? {
		(try? read(path) { try WCAccounts(contentsOfFile: $0, type: type) }) ?? nil
	}

	/// `nil` if they can't be read, and 0 without a file.
	static func countAccounts(at path: String, type: WCAccountType) -> Int? {
		Files.exists(path) ? accounts(at: path, type: type)?.accounts().count : 0
	}

	static func countBans(at path: String) -> Int {
		let lines = (try? read(path) { try WCTextFile(contentsOfFile: $0) })??.lines() as? [String] ?? []

		return lines.count { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
	}

	/// Those of a backup, whose files have other places.
	static func counts(users: String, groups: String, banlist: String, database: String) -> Backup.Counts {
		let counts = ServerDatabase.counts(at: database), hasDatabase = Files.exists(database)

		return Backup.Counts(accounts: countAccounts(at: users, type: WCAccountUser), groups: countAccounts(at: groups, type: WCAccountGroup),
			bans: counts.bans.map { $0 + countBans(at: banlist) }, boards: hasDatabase ? counts.boards : nil, posts: hasDatabase ? counts.posts : nil,
			pictures: hasDatabase ? counts.pictures : nil)
	}

	/// A server that somebody has started in Terminal would go on with the old files.
	func checkUse(replacesDatabase: Bool = true) throws {
		let port = config.int(forKey: "port"), database = paths["database"]!

		if (try? WCServer.shared().checkPort(port)) != nil {
			do {
				try WCServer.shared().checkUse(ofPort: port)
			} catch {
				throw WCErrorWithDescription(error.localizedDescription, Self.useByOthers)
			}
		}

		// Not even what a crash has left is completed if it is among the shared files.
		if replacesDatabase, Files.exists(database), !Files.isInside(database, paths["files"]!), ServerDatabase.isInUse(at: database) {
			throw WCErrorWithDescription(String(localized: "The database of the server is in use"), Self.useByOthers)
		}
	}

	private static var useByOthers: String {
		String(localized: "Another program uses it, perhaps a server that was started in Terminal. Quit that program and try again. Nothing was changed.")
	}
}
