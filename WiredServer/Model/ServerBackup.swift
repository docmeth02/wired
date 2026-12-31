import Foundation
import WiredServerModel

/// Writes a backup, while the server may be running. Until it is complete, it has another name.
struct ServerBackup: Sendable {
	struct Outcome: Equatable, Sendable {
		let url: URL
		/// How many of the shared files are not in it: links, aliases, what can't be read, and names that begin with "._".
		var leftOut = 0
	}

	let url: URL
	let includesFiles: Bool
	let progress: Progress

	private static let incompleteSuffix = ".incomplete"

	/// Those that the server has to have. It creates the others itself.
	static let necessaryRoles = [Backup.Role.settings, .users]

	/// The name of a backup of now, without what the name of a file can't have.
	static func name(ofServer name: String) -> String {
		let name = name.map { "/:".contains($0) || $0.isNewline ? "-" : String($0) }.joined().trimmingCharacters(in: CharacterSet(charactersIn: ". "))

		return String("\(name.prefix(50)) \(FileExchange.dateName())".drop { $0 == " " }) + "." + Backup.pathExtension
	}

	/// In bytes. It ends early if the task is cancelled.
	static func sizeOfFiles() throws -> UInt64 {
		try SharedFiles(in: Files.realPath(ServerFiles().paths["files"]!)) { Task.isCancelled }.size
	}

	func write() throws -> Outcome {
		try FileExchange.withLock(waits: false) { try writeFiles() }
	}

	private func writeFiles() throws -> Outcome {
		let server = try ServerFiles(), parent = try Files.realPath(url.deletingLastPathComponent().path)
		let path = parent + "/" + url.lastPathComponent, filesPath = server.paths["files"]!

		// Whoever can download would have the passwords and the key.
		if Files.isInside(parent, filesPath) {
			throw WCErrorWithDescription(String(localized: "“\(parent)” is among the shared files"),
				String(localized: "A backup has the passwords and the key of the server, and everybody could download it there. Choose another folder."))
		}

		// Whatever is in the old one goes.
		if Files.exists(path), !BackupReader.isBackup(path) || Files.isInside(filesPath, path) || Files.isInside(WCDataPath(), path) {
			throw WCErrorWithDescription(String(localized: "“\(path)” is not a backup"), String(localized: "It is not replaced. Choose another name."))
		}

		let sources = try sources(of: server)
		let shared = includesFiles ? try sharedFiles(in: filesPath) : nil
		let size = sources.reduce(0) { $0 + Self.size(of: $1.path) }

		try Files.checkSpace(for: size + (shared.map { Files.canClone(from: $0.path, to: parent) ? 0 : $0.files.size } ?? 0), at: parent)
		progress.totalUnitCount = Int64(clamping: size + (shared?.files.size ?? 0))

		let folder = Files.freePath(path + Self.incompleteSuffix)

		try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

		do {
			let leftOut = try write(to: folder, server, sources, shared)

			// From now on, it is quick.
			progress.isCancellable = false

			if progress.isCancelled { throw CancellationError() }

			try Self.replace(path, with: folder)

			return Outcome(url: url, leftOut: leftOut)
		} catch {
			try? Files.removeTree(folder)

			throw error
		}
	}

	/// A backup that has this name stays until the new one is there. On a volume that can't exchange both at once, there is a moment
	/// in which nothing has the name: if the computer stops then, the old one is still there as "….old", and the new one, which is
	/// complete, as "….incomplete".
	private static func replace(_ path: String, with folder: String) throws {
		if Files.exists(path) {
			guard renamex_np(folder, path, UInt32(RENAME_SWAP)) == 0 else {
				// Not every volume can do this.
				let oldPath = Files.freePath(path + ".old")

				try Files.rename(path, to: oldPath)

				do {
					try Files.rename(folder, to: path)
				} catch {
					try? Files.rename(oldPath, to: path)

					throw error
				}

				remove(oldPath)

				return
			}

			remove(folder)
		} else {
			try Files.rename(folder, to: path)
			try? Files.synchronize((path as NSString).deletingLastPathComponent)
		}
	}

	/// The new one counts already, but its name must be on the disk before the old one is gone.
	private static func remove(_ oldPath: String) {
		try? Files.synchronize((oldPath as NSString).deletingLastPathComponent)
		try? Files.removeTree(oldPath)
	}

	// MARK: - What is in it

	private struct Source {
		let role: Backup.Role
		/// Without links.
		let path: String
		/// In the backup.
		let name: String
	}

	private static func size(of path: String) -> UInt64 {
		var information = stat()

		return stat(path, &information) == 0 && information.st_mode & S_IFMT == S_IFREG ? UInt64(information.st_size) : 0
	}

	/// What there is, the database first: what is newer in the others gets into it when the server starts.
	private func sources(of server: ServerFiles) throws -> [Source] {
		try Backup.Role.allCases.filter { !$0.isFolder }.sorted { $0 == .database && $1 != .database }.compactMap { role in
			guard let path = server.path(of: role) else { return nil }

			guard FileManager.default.fileExists(atPath: path) else {
				var information = stat()

				if stat(path, &information) != 0, ![ENOENT, ENOTDIR].contains(errno) { throw FileError.unreadable(path, errno) }

				try Self.checkFolder(of: path)

				if Self.necessaryRoles.contains(role) { throw FileError.unreadable(path, ENOENT) }

				return nil
			}

			return Source(role: role, path: try Files.realPath(path), name: role == .banner ? Backup.nameOfBanner(at: path) : role.name)
		}
	}

	/// What is on a volume that is not connected must not be taken for something that the server doesn't have.
	private static func checkFolder(of path: String) throws {
		if let folder = WCInstaller.missingFolder(ofPath: path, outside: WCDataPath()) {
			throw missingFolder(folder)
		}
	}

	private static func missingFolder(_ folder: String) -> any Error {
		WCErrorWithDescription(Files.exists(folder) ? String(localized: "The folder “\(folder)” is empty") : String(localized: "The folder “\(folder)” is missing"),
			String(localized: "The backup would be incomplete. If the folder is on a volume that is not connected, connect it and try again. Otherwise correct the path in etc/wired.conf in the data folder first."))
	}

	private func sharedFiles(in path: String) throws -> (path: String, files: SharedFiles) {
		// An empty folder on a volume that is connected is just empty. On the disk of the system, it can be the place of one that isn't.
		if !Files.isOnOtherVolume(path), let folder = WCInstaller.missingFolder(ofPath: path + "/" + Backup.Role.files.name, outside: WCDataPath()) {
			guard Files.exists(folder) else { throw Self.missingFolder(folder) }

			throw WCErrorWithDescription(String(localized: "The folder “\(folder)” is empty"),
				String(localized: "If it is the place of a volume that is not connected, connect it and try again. If it has no files yet, put one into it, or make the backup without the shared files."))
		}

		let path = try Files.realPath(path)

		return (path, try SharedFiles(in: path) { progress.isCancelled })
	}

	private func write(to folder: String, _ server: ServerFiles, _ sources: [Source], _ shared: (path: String, files: SharedFiles)?) throws -> Int {
		let copier = FileCopier(progress: progress)
		var files: [Backup.File] = [], leftOut = shared?.files.leftOut ?? 0

		func add(_ role: Backup.Role, _ path: String, _ contents: FileCopier.Contents) {
			files.append(Backup.File(role: role, path: Backup.encoded(path), size: contents.size, sha256: contents.checksum))
		}

		for source in sources {
			let path = folder + "/" + source.name

			if source.role == .database {
				try waitForDatabase(at: source.path)
				try ServerDatabase.copy(source.path, to: path)
				add(source.role, source.name, try copier.contents(of: path))
			} else {
				add(source.role, source.name, try copier.copyPrivately(source.path, to: path))
			}

			if source.role == .settings, let number = BackupSettings.lineWithControlCharacter(in: try Data(contentsOf: URL(filePath: path))) {
				throw WCErrorWithDescription(String(localized: "Line \(number.formatted()) of “\(source.path)” has a control character"),
					String(localized: "A backup with it could not be restored. Remove the character with a text editor and try again."))
			}
		}

		if let mark = ServerDatabase.markOfPictures(at: folder + "/" + Backup.Role.database.name), let picturesPath = server.path(of: .pictures),
			try Self.hasPictures(of: mark, at: picturesPath, database: folder + "/" + Backup.Role.database.name) {
			for (name, contents) in try copyPictures(from: picturesPath, to: folder + "/" + Backup.Role.pictures.name, copier) {
				add(.pictures, Backup.Role.pictures.name + "/" + name, contents)
			}

			// Its volume may be gone since, as if the server had deleted all of them.
			guard try Self.hasPictures(of: mark, at: picturesPath, database: folder + "/" + Backup.Role.database.name) else {
				throw FileError.unreadable(picturesPath, ENOENT)
			}

			try? Files.synchronize(folder + "/" + Backup.Role.pictures.name)
		}

		if let shared {
			let name = Backup.Role.files.name

			try FileManager.default.createDirectory(atPath: folder + "/" + name, withIntermediateDirectories: false)
			files.append(Backup.File(role: .files, path: name))

			// The types of folders come first: if somebody moves a drop box meanwhile, nothing of it is in the backup without its type.
			let isFirst = { (entry: (path: String, size: UInt64?)) in entry.size == nil || SharedFiles.protects("/" + entry.path) }
			let entries = shared.files.entries

			for (path, size) in entries.filter(isFirst) + entries.filter({ !isFirst($0) }) {
				let copy = folder + "/" + name + "/" + path

				if size == nil {
					try FileManager.default.createDirectory(atPath: copy, withIntermediateDirectories: false)
					files.append(Backup.File(role: .files, path: Backup.encoded(name + "/" + path)))

					continue
				}

				do {
					add(.files, name + "/" + path, try copier.copyWithAttributes(shared.path + "/" + path, to: copy))
				} catch FileError.unreadable(shared.path + "/" + path, _) {
					// Somebody has moved or deleted it meanwhile.
					leftOut += try SharedFiles.countLeftOut(shared.path + "/" + path)
				}
			}

			for (path, size) in entries.reversed() where size == nil {
				do {
					try copier.copyAttributes(ofFolder: shared.path + "/" + path, to: folder + "/" + name + "/" + path)
				} catch FileError.unreadable(shared.path + "/" + path, _) {
					leftOut += 1
				}
			}

			try? Files.synchronize(folder + "/" + name)
		}

		try writeList(Backup(version: Backup.serverVersion(), name: server.config.string(forKey: "name"),
			databaseVersion: files.contains { $0.role == .database } ? ServerDatabase.version(at: folder + "/" + Backup.Role.database.name) : nil,
			counts: ServerFiles.counts(users: folder + "/" + Backup.Role.users.name, groups: folder + "/" + Backup.Role.groups.name,
				banlist: folder + "/" + Backup.Role.banlist.name, database: folder + "/" + Backup.Role.database.name),
			files: files), to: folder)

		guard (try? BackupReader(URL(filePath: folder))) != nil else {
			throw WCErrorWithDescription(String(localized: "The backup could not be completed"),
				String(localized: "Its list can’t be read again. The name of the server or of a shared file may have unusual characters."))
		}

		return leftOut
	}

	/// A new server that has just started takes a moment to complete it.
	private func waitForDatabase(at path: String) throws {
		let deadline = ContinuousClock.now + .seconds(10)

		while !ServerDatabase.isComplete(at: path), WCServer.shared().isRunning(), ContinuousClock.now < deadline {
			if progress.isCancelled { throw CancellationError() }

			usleep(50_000)
		}
	}

	/// Whether this folder is the one of the database. Without it, there must be no pictures: the backup would lack them. Pictures that
	/// are newer than the database do no harm, as the server puts them aside.
	private static func hasPictures(of mark: String, at path: String, database: String) throws -> Bool {
		let markPath = path + "/" + ServerFiles.markOfPictures
		let foundMark = ServerFiles.mark(at: markPath)

		if foundMark == mark { return true }

		if ServerDatabase.counts(at: database).pictures == 0 { return false }

		if foundMark != nil {
			throw WCErrorWithDescription(String(localized: "The pictures in “\(path)” belong to another server"),
				String(localized: "The backup would have none of the pictures of this one. Correct “picture folder” in etc/wired.conf in the data folder first."))
		}

		try checkFolder(of: path)
		try checkFolder(of: markPath)

		throw FileError.unreadable(path, access(markPath, R_OK) == 0 ? EIO : errno)
	}

	private func copyPictures(from path: String, to newPath: String, _ copier: FileCopier) throws -> [(String, FileCopier.Contents)] {
		let path = try Files.realPath(path)

		try FileManager.default.createDirectory(atPath: newPath, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

		return try FileManager.default.contentsOfDirectory(atPath: path).filter { !$0.hasPrefix(".") || $0 == ServerFiles.markOfPictures }.compactMap { name in
			do {
				return (name, try copier.copyPrivately(path + "/" + name, to: newPath + "/" + name))
			} catch FileError.unreadable(_, ENOENT) {
				// The server has deleted it meanwhile.
				return nil
			}
		}
	}

	/// The last file, after everything else is on the disk.
	private func writeList(_ backup: Backup, to folder: String) throws {
		let path = folder + "/" + Backup.listName, encoder = PropertyListEncoder()

		encoder.outputFormat = .xml

		guard FileManager.default.createFile(atPath: path, contents: try encoder.encode(backup), attributes: [.posixPermissions: 0o600]) else {
			throw FileError.unwritable(path, errno)
		}

		try Files.synchronize(path)
		try? Files.synchronize(folder)
	}
}
