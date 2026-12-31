import Foundation
import WiredServerModel

/// Puts new files in the place of those of the server, while it doesn't run. Nothing is deleted: what is replaced goes to a
/// folder with the date. Until everything is done, the name of this folder says so, and all of it can be undone, also at the
/// next start of the application.
struct FileExchange {
	/// A file or folder, where it goes to, and the new one that gets its place. Paths are relative to the data folder if they are
	/// in there, as it can be moved, and that of a saved file to the folder of the exchange.
	struct Move: Codable {
		let path: String
		let savedPath: String?
		let newPath: String?
	}

	/// How far an exchange is, which the name of its folder ends with. The application may be killed at any moment.
	enum Stage: String, CaseIterable {
		/// The old files are in their places, and only the server may have to be started again.
		case prepared = ".prepared"
		/// Some may be moved already. The server refuses to start.
		case unfinished = ".unfinished"
		/// All new files are in their places, and only the server may have to be started again.
		case replaced = ".replaced"
	}

	private struct List: Codable {
		var wasRunning: Bool
		/// The system starts the server at login, but only once.
		var bootSession = FileExchange.bootSession
		/// Of a backup. Without it, it is a reset.
		var isRestore: Bool?
		let moves: [Move]
	}

	struct Outcome: Sendable {
		var isRestore = false
		/// Where everything is that was replaced: the folder, and what is on other volumes. Empty if nothing has changed.
		var replaced: [URL] = []
		/// What a server has written meanwhile, and is not used after everything was put back.
		var unused: [URL] = []
		var errors: [any Error] = []
		/// The files could not even be put back.
		var isStuck = false
		var isRunning = false
	}

	/// Something that has to go, and what creates the new one, or where that is already.
	struct Item {
		let path: String
		var isFolder = false
		var create: ((String) throws -> Void)?
		var newPath: String?
	}

	static let folderName = "Replaced Files"
	private static let listName = "Moved Files.plist"

	// MARK: - The server

	private static func start(_ outcome: inout Outcome) {
		do {
			try WCServer.shared().start()
		} catch {
			outcome.errors.append(error)
		}
	}

	/// Also one that ends again and again, which the system would start in the middle of an exchange.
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
			throw WCErrorWithDescription(String(localized: "The files of the server are in use"),
				String(localized: "Another copy of Wired Classic Server resets, backs up or restores the server. Try again in a moment."))
		}

		return try body()
	}

	// MARK: - Replacing

	/// Stops a running server, and starts it again in any case, unless its files could not be put back. What takes long can be
	/// created before that. The moves are planned when it has stopped, as it may have changed its own files until then.
	static func perform(isRestore: Bool = false, creating create: (URL) throws -> [Item] = { _ in [] },
		_ plan: ([Item], URL) throws -> [Move]) -> Outcome {
		var outcome = Outcome(isRestore: isRestore)

		do {
			try withLock(waits: false) {
				// By another copy of the application, since this one was opened.
				guard !isUnfinished else {
					outcome.isStuck = true

					throw WCErrorWithDescription(String(localized: "The files of the server were not replaced completely"),
						String(localized: "Open the application again. It puts the files back."))
				}

				let wasRunning = WCServer.shared().isRunning()

				if wasRunning {
					// Otherwise it would stay off.
					try WCLaunchAgent.shared().canStart()
				}

				var folder = try createFolder(.prepared)

				do {
					try write(List(wasRunning: wasRunning, isRestore: isRestore, moves: []), to: folder)

					let items = try create(folder)

					outcome.replaced = try replace(&folder) { try plan(items, $0) }
				} catch {
					outcome.errors.append(error)

					do {
						try putBack(&folder, keepsNewFiles: false)
					} catch {
						outcome.errors = [error]
						outcome.isStuck = true

						return
					}
				}

				if wasRunning {
					start(&outcome)
				}

				finish(folder)
			}
		} catch {
			outcome.errors.append(error)
		}

		return outcome
	}

	private static func replace(_ folder: inout URL, _ plan: (URL) throws -> [Move]) throws -> [URL] {
		try stopServer()

		do {
			let moves = try plan(folder)

			folder = try setStage(.unfinished, of: folder)

			for move in moves {
				try carryOut(move, in: folder)
			}

			try synchronize(moves, in: folder)
			// From now on, it counts.
			folder = try setStage(.replaced, of: folder)

			return replacedPlaces(moves, folder)
		} catch {
			throw WCErrorWithDescription(error.localizedDescription, [(error as NSError).localizedRecoverySuggestion,
				String(localized: "Everything is as it was before.")].compactMap { $0 }.joined(separator: " "))
		}
	}

	private static func replacedPlaces(_ moves: [Move], _ folder: URL) -> [URL] {
		[folder.deletingPathExtension()] + moves.compactMap(\.savedPath).filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
	}

	/// The server runs again, so nothing has to be remembered any more.
	private static func finish(_ folder: URL) {
		if stage(of: folder) == .replaced {
			try? Files.rename(folder.path, to: folder.deletingPathExtension().path)
		} else {
			try? FileManager.default.removeItem(at: folder)
		}
	}

	private static func stage(of folder: URL) -> Stage? {
		Stage.allCases.first { folder.path.hasSuffix($0.rawValue) }
	}

	private static func setStage(_ stage: Stage, of folder: URL) throws -> URL {
		let newFolder = URL(filePath: folder.deletingPathExtension().path + stage.rawValue, directoryHint: .isDirectory)

		if newFolder != folder {
			try Files.rename(folder.path, to: newFolder.path)
			try Files.synchronize(parentFolder.path)
		}

		return newFolder
	}

	/// The current date in the names of files and folders.
	static func dateName() -> String {
		Date.now.formatted(Date.VerbatimFormatStyle(
			format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
			timeZone: .current, calendar: Calendar(identifier: .gregorian)))
	}

	static func createFolder(_ stage: Stage = .unfinished) throws -> URL {
		let parent = parentFolder
		let folder = URL(filePath: Files.freePath(parent.appending(path: dateName()).path) + stage.rawValue, directoryHint: .isDirectory)
		let attributes = [FileAttributeKey.posixPermissions: 0o700]

		try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: attributes)
		// Fails if it is there already.
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: attributes)

		return folder
	}

	private static func list(in folder: URL) -> List? {
		try? PropertyListDecoder().decode(List.self, from: Data(contentsOf: folder.appending(path: listName)))
	}

	private static func write(_ list: List, to folder: URL) throws {
		let url = folder.appending(path: listName), encoder = PropertyListEncoder()

		encoder.outputFormat = .xml
		try encoder.encode(list).write(to: url, options: .atomic)
		try Files.synchronize(url.path)
		try Files.synchronize(folder.path)
		try Files.synchronize(parentFolder.path)
	}

	/// Creates everything new next to the old, so that only names have to change afterwards. The list of the moves comes first.
	/// The copies only go to the folder.
	static func prepare(_ items: [Item], copies: [String] = [], in folder: URL, wasRunning: Bool = false) throws -> [Move] {
		let date = folder.deletingPathExtension().lastPathComponent
		var names = Set((copies.map { ($0 as NSString).lastPathComponent } + [listName]).map { $0.lowercased() })

		// Files with other paths can have the same name, and undoing takes whatever is there for what was moved.
		func unusedName(_ name: String) -> String {
			var unusedName = name
			var number = 2

			while !names.insert(unusedName.lowercased()).inserted || unusedName.hasPrefix("/") && Files.exists(unusedName) {
				unusedName = "\(name) \(number)"
				number += 1
			}

			return unusedName
		}

		let moves = items.map { item in
			var savedPath: String?

			if Files.exists(item.path) {
				let isOnVolume = Files.volume(of: (item.path as NSString).deletingLastPathComponent) == Files.volume(of: folder.path)

				savedPath = unusedName(isOnVolume ? (item.path as NSString).lastPathComponent : "\(item.path) \(date)")
			}

			let newPath = item.newPath ?? (item.create == nil ? nil : unusedName("\(item.path) \(date).new"))

			return Move(path: relativePath(item.path), savedPath: savedPath, newPath: newPath.map(relativePath))
		}

		let before = list(in: folder)

		try write(List(wasRunning: wasRunning || before?.wasRunning == true, isRestore: before?.isRestore, moves: moves), to: folder)

		for (item, move) in zip(items, moves) {
			if let newPath = move.newPath.map(absolutePath) {
				guard item.newPath == nil else { continue }

				try item.create?(newPath)
				try Files.synchronize(newPath)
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
		case let (savedPath?, nil): try Files.rename(path, to: savedPath)
		case let (nil, newPath?): try Files.rename(newPath, to: path)
		case (nil, nil): break
		}
	}

	/// A file is never missing in its place: older versions of the application would take a data folder without settings for a
	/// damaged one, and move it away. So it gets a second name, and then the other one replaces it at once. If the power fails,
	/// the second name must be there before the first is gone.
	private static func replace(_ path: String, with otherPath: String, savingAs savedPath: String) throws {
		if Files.isSame(path, savedPath) || link(path, savedPath) == 0 {
			try? Files.synchronize((savedPath as NSString).deletingLastPathComponent)

			guard Darwin.rename(otherPath, path) == 0 else { throw Files.moveError(path) }
		} else {
			// Folders have only one name, and so do files on some volumes.
			try Files.rename(path, to: savedPath)
			try? Files.synchronize((savedPath as NSString).deletingLastPathComponent)
			try Files.rename(otherPath, to: path)
		}
	}

	/// The new names must be on the disk before the name of the folder says so. Not every volume can do this for a folder.
	private static func synchronize(_ moves: [Move], in folder: URL) throws {
		let paths = moves.flatMap { move in
			[absolutePath(move.path), move.newPath.map(absolutePath), move.savedPath.map { absolutePath($0, in: folder) }].compactMap { $0 }
		}

		for parent in Set(paths.map { ($0 as NSString).deletingLastPathComponent }) where parent != folder.path {
			try? Files.synchronize(parent)
		}

		try Files.synchronize(folder.path)
	}

	// MARK: - Undoing

	private static var parentFolder: URL {
		URL(filePath: WCExpandWiredPath(folderName), directoryHint: .isDirectory)
	}

	/// Those of exchanges that were interrupted, because the application or the computer crashed.
	private static var unfinishedFolders: [URL] {
		let names = (try? FileManager.default.contentsOfDirectory(atPath: parentFolder.path)) ?? []

		return names.map { parentFolder.appending(path: $0, directoryHint: .isDirectory) }.filter { stage(of: $0) != nil }
	}

	static var isUnfinished: Bool {
		!unfinishedFolders.isEmpty
	}

	/// Whether nothing is left to do but to start the server.
	static var isReplaced: Bool {
		unfinishedFolders.allSatisfy { stage(of: $0) == .replaced }
	}

	private static var bootSession: String {
		var session = [UInt8](repeating: 0, count: 64)
		var size = session.count

		sysctlbyname("kern.bootsessionuuid", &session, &size, nil, 0)

		return String(decoding: session.prefix { $0 != 0 }, as: UTF8.self)
	}

	/// Puts the old files back, unless all new ones are in their places already. The server runs again if it was running before,
	/// or if it would have started at a login since: it doesn't start as long as some files may be old and others new. `nil` if
	/// there is nothing to do any more.
	static func recover() throws -> Outcome? {
		try withLock(waits: true) {
			var folders = unfinishedFolders

			if folders.isEmpty { return nil }

			var outcome = Outcome()
			var wasRunning = false

			if folders.contains(where: { stage(of: $0) == .unfinished }) {
				if WCServer.shared().isRunning() {
					try folders.forEach(noteServer)
				}

				try stopServer()
				// One from before 2.1 may be running. It would write to the files that are put back.
				try (try? ServerFiles())?.checkUse()
			}

			for index in folders.indices {
				let folder = folders[index], list = list(in: folder)

				outcome.isRestore = outcome.isRestore || list?.isRestore == true

				if stage(of: folder) == .replaced {
					outcome.replaced += replacedPlaces(list?.moves ?? [], folder)
					wasRunning = wasRunning || list?.wasRunning == true
				} else {
					let (hasServer, unused) = try putBack(&folders[index], keepsNewFiles: true)

					outcome.unused += unused
					wasRunning = wasRunning || hasServer
				}
			}

			if wasRunning {
				start(&outcome)
			}

			folders.forEach(finish)
			outcome.isRunning = WCServer.shared().isRunning()

			return outcome
		}
	}

	/// One that was started in the middle of it. It has to run again also if this is interrupted as well.
	private static func noteServer(in folder: URL) throws {
		if var list = list(in: folder), !list.wasRunning {
			list.wasRunning = true
			try write(list, to: folder)
		}
	}

	/// Can be repeated if it is interrupted as well. New files are kept beside the old if something may have written to them.
	@discardableResult
	static func undo(_ folder: URL, keepsNewFiles: Bool) throws -> (wasRunning: Bool, unused: [URL]) {
		var folder = folder
		let result = try putBack(&folder, keepsNewFiles: keepsNewFiles)

		finish(folder)

		return result
	}

	@discardableResult
	private static func putBack(_ folder: inout URL, keepsNewFiles: Bool) throws -> (wasRunning: Bool, unused: [URL]) {
		let path = folder.appending(path: listName).path

		guard Files.exists(path), stage(of: folder) == .unfinished || list(in: folder) != nil else {
			// Nothing has been moved without it. If it was lost, whatever is in the folder stays there.
			if rmdir(folder.path) != 0 {
				try Files.rename(folder.path, to: Files.freePath(folder.deletingPathExtension().path))
			}

			return (false, [])
		}

		let failure = String(localized: "The files of the server could not be put back")

		guard let list = list(in: folder) else {
			throw WCErrorWithDescription(failure, String(localized: "“\(path)”, the list of what was replaced, can’t be read. Quit the application and move the files from its folder back by hand: “wired.conf” to “etc”, the others to the data folder. Then remove “.unfinished” from the name of the folder."))
		}

		if stage(of: folder) == .unfinished, let missingFolder = list.moves.lazy.compactMap({ [folder] in missingFolder(of: $0, in: folder) }).first {
			throw WCErrorWithDescription(failure, String(localized: "The folder “\(missingFolder)” is missing. If it is on a volume that is not connected, connect it and try again. The old files are in “\(folder.path)”, or beside their places on other volumes."))
		}

		do {
			var unused: [String] = []

			for move in list.moves.reversed() {
				if stage(of: folder) == .unfinished, let path = try undo(move, of: list.moves, in: folder) {
					unused.append(path)
				} else if keepsNewFiles, Files.exists(unusedPath(of: move, in: folder)) {
					// From an attempt that was interrupted.
					unused.append(unusedPath(of: move, in: folder))
				}

				if let newPath = move.newPath.map(absolutePath) {
					// A database that was being prepared can have its log beside it.
					for path in ServerDatabase.suffixes.map({ newPath + $0 }) where Files.exists(path) {
						try Files.removeTree(path)
					}
				}
			}

			// No server has run with them.
			if !keepsNewFiles {
				try unused.forEach(Files.removeTree)
			}

			try synchronize(list.moves, in: folder)
			folder = try setStage(.prepared, of: folder)

			let wouldHaveStarted = list.bootSession != bootSession && WCLaunchAgent.shared().startsAtLogin()

			return (list.wasRunning || wouldHaveStarted, keepsNewFiles ? unused.map { URL(filePath: $0) } : [])
		} catch {
			throw WCErrorWithDescription(failure,
				String(localized: "They are in “\(folder.path)”. The application tries it again when you open it. \(error.localizedDescription)"))
		}
	}

	/// A volume may not be connected, or only leave the empty folder where it is mounted. Its files are not there then, as if they
	/// had never been moved.
	private static func missingFolder(of move: Move, in folder: URL) -> String? {
		let path = absolutePath(move.path), place = (path as NSString).deletingLastPathComponent

		if !Files.exists(place) { return place }

		guard let savedPath = move.savedPath, savedPath.hasPrefix("/"), !Files.exists(savedPath), !Files.exists(path) else { return nil }

		return Files.volume(of: place) == Files.volume(of: folder.path) ? place : nil
	}

	/// Where a new file goes that was in use already.
	private static func unusedPath(of move: Move, in folder: URL) -> String {
		"\(absolutePath(move.path)) \(folder.deletingPathExtension().lastPathComponent).unused"
	}

	/// Returns where the new file is now, if it was in use.
	private static func undo(_ move: Move, of moves: [Move], in folder: URL) throws -> String? {
		let path = absolutePath(move.path), savedPath = move.savedPath.map { absolutePath($0, in: folder) }

		if let savedPath, Files.isSame(savedPath, path) {
			// Only the second name.
			try Files.removeTree(savedPath)
		} else {
			// Without an old and a new file, this one belongs to another that was replaced, such as the log of the database, or
			// it has nothing to do with the exchange.
			let isReplaced = if let savedPath { Files.exists(savedPath) } else {
				move.newPath != nil || moves.contains {
					move.path.hasPrefix($0.path) && $0.savedPath.map { Files.exists(absolutePath($0, in: folder)) } ?? false
				}
			}

			if isReplaced, Files.exists(path) {
				// It has this name already if undoing was interrupted as well.
				let name = unusedPath(of: move, in: folder), newName = Files.isSame(path, name) ? name : Files.freePath(name)

				if let savedPath {
					try replace(path, with: savedPath, savingAs: newName)
				} else {
					try Files.rename(path, to: newName)
				}

				return newName
			} else if isReplaced, let savedPath {
				try Files.rename(savedPath, to: path)
			}
		}

		return nil
	}

	private static func absolutePath(_ path: String, in folder: URL) -> String {
		path.hasPrefix("/") ? path : folder.appending(path: path).path
	}

	static func absolutePath(_ path: String) -> String {
		absolutePath(path, in: URL(filePath: Files.resolved(WCDataPath())))
	}

	private static func relativePath(_ path: String) -> String {
		let folder = Files.resolved(WCDataPath()) + "/"

		return path.hasPrefix(folder) ? String(path.dropFirst(folder.count)) : path
	}
}
