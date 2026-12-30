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

	private struct List: Codable {
		let wasRunning: Bool
		/// The system starts the server at login, but only once.
		var bootSession = FileExchange.bootSession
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
	struct Item {
		let path: String
		var isFolder = false
		var create: ((String) throws -> Void)?
	}

	static let folderName = "Replaced Files"
	private static let unfinishedSuffix = ".unfinished", listName = "Moved Files.plist"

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
			throw WCErrorWithDescription(String(localized: "The server is being reset already"),
				String(localized: "Another copy of Wired Classic Server does this. Try again in a moment."))
		}

		return try body()
	}

	// MARK: - Replacing

	/// Stops a running server, and starts it again in any case, unless its files could not be put back. The new files are planned
	/// when it has stopped, as it may have changed its own ones until then.
	static func perform(_ plan: () throws -> (URL, _ wasRunning: Bool) throws -> [Move]) -> Outcome {
		var outcome = Outcome()

		do {
			try withLock(waits: false) {
				// By another copy of the application, since this one was opened.
				guard !isUnfinished else {
					outcome.isStuck = true

					throw WCErrorWithDescription(String(localized: "A reset of the server was interrupted"),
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

				let prepare = try plan()

				outcome.replaced = try replace { try prepare($0, wasRunning) }
			}
		} catch {
			outcome.errors.insert(error, at: 0)
		}

		return outcome
	}

	private static func replace(_ prepare: (URL) throws -> [Move]) throws -> [URL] {
		let folder = try createFolder()

		do {
			let moves = try prepare(folder)

			for move in moves {
				try carryOut(move, in: folder)
			}

			let finalFolder = folder.deletingPathExtension()

			try Files.synchronize(folder.path)
			// From now on, it counts.
			try Files.rename(folder.path, to: finalFolder.path)
			try? Files.synchronize(parentFolder.path)

			return [finalFolder] + moves.compactMap(\.savedPath).filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
		} catch {
			try undo(folder, keepsNewFiles: false)

			throw WCErrorWithDescription(error.localizedDescription, [(error as NSError).localizedRecoverySuggestion,
				String(localized: "Everything is as it was before.")].compactMap { $0 }.joined(separator: " "))
		}
	}

	static func createFolder() throws -> URL {
		let parent = parentFolder
		let name = Date.now.formatted(Date.VerbatimFormatStyle(
			format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
			timeZone: .current, calendar: Calendar(identifier: .gregorian)))
		let folder = URL(filePath: Files.freePath(parent.appending(path: name).path) + unfinishedSuffix, directoryHint: .isDirectory)
		let attributes = [FileAttributeKey.posixPermissions: 0o700]

		try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: attributes)
		// Fails if it is there already.
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: attributes)

		return folder
	}

	/// Creates everything new next to the old, so that only names have to change afterwards. The list of the moves comes first.
	/// The copies only go to the folder.
	static func prepare(_ items: [Item], copies: [String] = [], in folder: URL, wasRunning: Bool) throws -> [Move] {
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

			let newPath = item.create == nil ? nil : unusedName("\(item.path) \(date).new")

			return Move(path: relativePath(item.path), savedPath: savedPath, newPath: newPath.map(relativePath))
		}

		let encoder = PropertyListEncoder()

		encoder.outputFormat = .xml
		try encoder.encode(List(wasRunning: wasRunning, moves: moves)).write(to: folder.appending(path: listName), options: .atomic)
		try Files.synchronize(folder.appending(path: listName).path)
		try Files.synchronize(folder.path)
		try Files.synchronize(parentFolder.path)

		for (item, move) in zip(items, moves) {
			if let newPath = move.newPath.map(absolutePath) {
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
	/// damaged one, and move it away. So it gets a second name, and then the other one replaces it at once.
	private static func replace(_ path: String, with otherPath: String, savingAs savedPath: String) throws {
		if Files.isSame(path, savedPath) || link(path, savedPath) == 0 {
			guard Darwin.rename(otherPath, path) == 0 else { throw Files.moveError(path) }
		} else {
			// Folders have only one name, and so do files on some volumes.
			try Files.rename(path, to: savedPath)
			try Files.rename(otherPath, to: path)
		}
	}

	// MARK: - Undoing

	private static var parentFolder: URL {
		URL(filePath: WCExpandWiredPath(folderName), directoryHint: .isDirectory)
	}

	/// Those of exchanges that were interrupted, because the application or the computer crashed.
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
			// One from before 2.1 may be running. It would write to the files that are put back.
			try (try? ServerFiles())?.checkUse()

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

		guard Files.exists(path) else {
			// Nothing has been moved without it. If it was lost, whatever is in the folder stays there.
			if rmdir(folder.path) != 0 {
				try Files.rename(folder.path, to: Files.freePath(folder.deletingPathExtension().path))
			}

			return (false, [])
		}

		let failure = String(localized: "The files of the server could not be put back")

		guard let list = try? PropertyListDecoder().decode(List.self, from: Data(contentsOf: URL(filePath: path))) else {
			throw WCErrorWithDescription(failure, String(localized: "“\(path)”, the list of what was replaced, can’t be read. Quit the application and move the files from its folder back by hand: “wired.conf” to “etc”, the others to the data folder. Then remove “.unfinished” from the name of the folder."))
		}

		if let missingFolder = list.moves.lazy.compactMap({ missingFolder(of: $0, in: folder) }).first {
			throw WCErrorWithDescription(failure, String(localized: "The folder “\(missingFolder)” is missing. If it is on a volume that is not connected, connect it and try again. The old files are in “\(folder.path)”, or beside their places on other volumes."))
		}

		do {
			let unused = try list.moves.reversed().compactMap { try undo($0, of: list.moves, in: folder) }

			if !keepsNewFiles {
				try unused.forEach(remove)
			}

			try Files.synchronize(folder.path)
			try FileManager.default.removeItem(at: folder)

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

	/// Returns where the new file is now, if it was in use.
	private static func undo(_ move: Move, of moves: [Move], in folder: URL) throws -> String? {
		let path = absolutePath(move.path), savedPath = move.savedPath.map { absolutePath($0, in: folder) }
		var unusedPath: String?

		if let savedPath, Files.isSame(savedPath, path) {
			// Only the second name.
			try remove(savedPath)
		} else {
			// Without an old and a new file, this one belongs to another that was replaced, such as the log of the database, or
			// it has nothing to do with the exchange.
			let isReplaced = if let savedPath { Files.exists(savedPath) } else {
				move.newPath != nil || moves.contains {
					move.path.hasPrefix($0.path) && $0.savedPath.map { Files.exists(absolutePath($0, in: folder)) } ?? false
				}
			}

			if isReplaced, Files.exists(path) {
				let name = "\(path) \(folder.deletingPathExtension().lastPathComponent).unused"
				// It has this name already if undoing was interrupted as well.
				let newName = Files.isSame(path, name) ? name : Files.freePath(name)

				if let savedPath {
					try replace(path, with: savedPath, savingAs: newName)
				} else {
					try Files.rename(path, to: newName)
				}

				unusedPath = newName
			} else if isReplaced, let savedPath {
				try Files.rename(savedPath, to: path)
			}
		}

		if let newPath = move.newPath.map(absolutePath), Files.exists(newPath) {
			try remove(newPath)
		}

		return unusedPath
	}

	/// A folder in which the server has already put something stays.
	private static func remove(_ path: String) throws {
		if Darwin.remove(path) != 0, errno != ENOTEMPTY {
			throw WCErrorWithDescription(String(localized: "Could not delete “\(path)”"), String(cString: strerror(errno)))
		}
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
