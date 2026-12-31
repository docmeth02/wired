import Foundation
import WiredServerModel

/// Puts the server of a backup in the place of this one, see `FileExchange`. What this one has and the backup doesn't is taken
/// away as well, so that the files always belong together. The shared files are never touched.
struct ServerRestore: Sendable {
	/// What the user is asked about.
	struct Contents: Equatable, Sendable {
		let name: String
		let date: Date
		/// Of the server.
		let version: String
		let counts: Backup.Counts
		let includesFiles: Bool
		/// The folder that is shared afterwards.
		let filesPath: String
		/// Where the server announces itself afterwards, and doesn't do so now.
		var newTrackers: [String] = []
		var isNewInLocalNetwork = false
	}

	let contents: Contents
	private let reader: BackupReader
	private let settings: BackupSettings
	/// By which the database of the backup knows its folders for pictures again.
	private let mark: String?

	/// Checks everything, and changes nothing.
	init(_ url: URL, progress: Progress) throws {
		let reader = try BackupReader(url), copier = FileCopier(progress: progress)
		let folder = URL(filePath: try Files.realPath(FileManager.default.temporaryDirectory.path)).appending(path: UUID().uuidString)

		// The database is copied as well.
		progress.totalUnitCount = Int64(reader.size(ofFiles: false) + (reader.entry(of: .database)?.contents?.size ?? 0))
		try reader.check(copier)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

		defer { try? FileManager.default.removeItem(at: folder) }

		let database = folder.appending(path: "database").path

		if let entry = reader.entry(of: .database) {
			let copy = folder.appending(path: "copy").path

			// SQLite could create files beside the one in the backup.
			try Files.checkSpace(for: 2 * (entry.contents?.size ?? 0), at: folder.path)
			try reader.copy(entry, to: copy, copier)
			try ServerDatabase.copy(copy, to: database)
		}

		// What is not in the list doesn't count.
		for role in [Backup.Role.users, .groups, .banlist] {
			if let entry = reader.entry(of: role) {
				try reader.copy(entry, to: folder.appending(path: role.name).path, FileCopier(progress: Progress()))
			}
		}

		func path(of role: Backup.Role) -> String { folder.appending(path: role.name).path }

		mark = ServerDatabase.markOfPictures(at: database)

		if reader.entries.contains(where: { $0.role == .pictures }) {
			guard let mark, try reader.mark(at: Backup.Role.pictures.name + "/" + ServerFiles.markOfPictures) == mark else {
				throw BackupReader.damage(Backup.Role.pictures.name)
			}
		}

		let settings = try BackupSettings(reader.data(of: reader.entry(of: .settings)!))
		let server = try ServerFiles(), plan = try RestorePlan(reader, settings: settings, mark: mark, server: server, filesPath: nil)

		self.reader = reader
		self.settings = settings
		contents = Contents(name: plan.config.string(forKey: "name"), date: reader.date, version: reader.version,
			counts: ServerFiles.counts(users: path(of: .users), groups: path(of: .groups), banlist: path(of: .banlist), database: database),
			includesFiles: reader.includesFiles, filesPath: plan.filesPath,
			newTrackers: plan.newTrackers(server: server), isNewInLocalNetwork: plan.isNewInLocalNetwork(server: server))

		try plan.checkConfig(in: folder)
		try plan.checkSpace()
	}

	/// The copies are made while the server goes on running, and can be cancelled.
	func perform(progress: Progress) -> FileExchange.Outcome {
		progress.totalUnitCount = Int64(reader.size(ofFiles: false) + reader.size(ofFiles: true))

		return FileExchange.perform(isRestore: true) { folder in
			let items = try prepare(in: folder, FileCopier(progress: progress))

			// From now on, it is quick.
			progress.isCancellable = false

			if progress.isCancelled { throw CancellationError() }

			return items
		} _: { items, folder in
			let server = try ServerFiles()

			try server.checkUse()

			return try move(items, of: server, in: folder)
		}
	}

	/// Creates the new files, and returns where they are.
	func prepare(in folder: URL, _ copier: FileCopier) throws -> [FileExchange.Item] {
		let plan = try RestorePlan(reader, settings: settings, mark: mark, server: ServerFiles(), filesPath: contents.filesPath)

		try plan.checkSpace()

		let items = plan.items(copier)
		let moves = try FileExchange.prepare(items, in: folder)

		return zip(items, moves).compactMap { item, move in
			move.newPath.map { FileExchange.Item(path: item.path, isFolder: item.isFolder, newPath: FileExchange.absolutePath($0)) }
		}
	}

	/// The server may have created files since, or have been given other places for them.
	func move(_ items: [FileExchange.Item], of server: ServerFiles, in folder: URL, wasRunning: Bool = false) throws -> [FileExchange.Move] {
		let plan = try RestorePlan(reader, settings: settings, mark: mark, server: server, filesPath: contents.filesPath)

		// The places of the new files are the same unless something was put there. Then they would replace it.
		guard Set(plan.newPlaces) == Set(items.map(\.path)) else {
			throw WCErrorWithDescription(String(localized: "The settings of the server were changed meanwhile"), String(localized: "Try again."))
		}

		return try FileExchange.prepare(plan.oldPlaces.map { FileExchange.Item(path: $0) } + items, in: folder, wasRunning: wasRunning)
	}
}
